# Rules for working with AshAgentTools

AshAgentTools is a read-only introspection layer over Ash. It answers an
agent's questions about a project's domains, resources, and actions as plain
JSON-encodable maps, validates action inputs without running anything, lists
the policies that can forbid an action and — with an actor — evaluates them
into a verdict, searches symbol names across
resources, describes the Ash context at any source file position, diffs
semantic-manifest documents, judges code against the codified 26 iron laws,
and tells you how to use all of that in-VM
without a mix boot. Concept-specific capabilities (compliance rules, state
machines) ride behind optional dependencies: hosts add the dep, the tools
activate; absent deps get structured install hints, never crashes. It ships
as **regular library code plus this file**, usable from `project_eval`,
Livebook, `iex` and the bundled Mix tasks. The same functions are also
served as MCP tools by an optional loopback daemon, `mix ash_agent.serve`
(see "The MCP daemon" below). Read these rules before using it; do not
assume prior knowledge of the API.

## The read-only contract

- **Nothing executes.** `validate_input/3` builds a changeset/query/action
  input with `error?: false` and inspects it; the subject is never run, no
  action fires, no data layer is touched. You still execute actions yourself
  through the project's own code interfaces or `Ash.*` calls.
- **Nothing is loaded for you.** Discovery (`list_domains/0`,
  `list_resources/0`) sees *loaded* modules only. Compiled-but-unloaded
  modules are invisible. Prefer the introspection Mix tasks (`describe`,
  `validate`, `can`, `search`, `context`, `rules`, `transitions`, `graph`,
  `decisions`, `serve` and the others that declare `app.config`): they
  compile and load the domains configured under
  `config :my_app, ash_domains: [...]`, plus their resources, without
  starting the application. `mix ash_agent.runtime` is the exception and
  runs `app.start` (see below); `laws`, `diff` and `gaps` boot nothing.
  Otherwise, ensure the modules are loaded before introspecting.
- **Functions raise `ArgumentError`** when pointed at a non-resource or an
  unknown action; discovery functions never raise.

## Core workflow

1. **Discover**: `AshAgentTools.list_domains/0`, `list_resources/0`.
2. **Describe**: `describe_resource/1` for fields, relationships, actions
   (with argument types and source locations); `describe_action/2` for the
   exact input contract (`required` / `optional` / `private` keys with
   normalized types), return shape, and code interfaces. Both reports carry
   a top-level `"~legend"` map explaining their non-obvious keys. `accepts`
   is an alias of `accept` on every action entry. `describe_action/2` also
   lists every accepted attribute in full under `input.attributes` (type,
   constraints, `allow_nil?`, default). Fields carry a `"~extension"` marker
   (`true` when the field has no source annotation or was declared outside
   the resource's own file, i.e. injected by an extension or transformer;
   `belongs_to` foreign keys are not marked), and `describe_resource/1`
   lists the resource's `extensions` as the candidates.
3. **Validate before you act**: `validate_input/3` casts each param with
   `Ash.Type.cast_input/3` — the same machinery Ash uses at runtime — and
   returns `%{valid?, errors, normalized_inputs, expected}`. Check
   `report.valid?` (the report itself is always returned, never raised).
4. **If forbidden**: `explain_forbidden/2` lists the resource's policies in
   human-readable form plus general guidance — the static, actor-free view
   of *what could deny you*. For an actual verdict with a concrete actor,
   use `can/4` next (see the authorization section below).
5. **Lost the full name?** `semantic_search/2` finds attributes, actions,
   calculations, and relationships across loaded resources by name substring
   (case-insensitive; optional `kinds:` filter), each hit with its declaring
   resource, normalized type, and source location. Useful between steps 1
   and 2, when you know a fragment like `"tag"` but not where it lives.
6. **Standing at a file position?** `context/3` takes a file path and a
   1-based line and returns which loaded Ash resource/domain declares there,
   which symbol's declaration covers the line, the nearest symbols, what
   references the matched symbol (actions that accept an attribute, code
   interfaces that call an action, relationships wired through it), and —
   when `priv/semantic/**/*.json` manifests exist — manifest-derived
   relations. Point it at a compiler error, a diff hunk, or wherever your
   cursor landed: one call replaces the grep → read → re-grep loop, and a
   miss is graceful (`{:ok, %{match: nil, nearest: [...]}}`), never an
   error.
7. **Track DSL changes across revisions**: `diff_manifest/2` diffs two
   semantic-manifest JSON documents (see the Semantic Manifest v0 RFC for
   the id grammar, `ash:v0:<Module>#<dsl_path>/<name>`) by stable symbol id
   into `added`/`removed`/`changed` sets. "Changed" compares content only —
   `hashes`, `span`, and `property_spans` are ignored — so a moved
   declaration is unchanged. Works on hand-authored manifest documents
   today; exported manifests (the RFC's `--semantic` emitter) diff the same
   way once the exporter exists.
8. **Debugging a trace?** `explain_trace/2` reduces a list of OpenTelemetry
   spans into a budget-bounded report: errors innermost first, queries with
   N+1 detection (identical sources under one parent collapse into one
   flagged entry), policies, notifications, async branches, and the
   `ash.symbol_id`s seen in the trace. Pure function — bring spans from any
   source. See `AshAgentTools.Trace` for the accepted span shapes.
9. **Debugging the VM itself?** `AshAgentTools.Runtime` is the *state* plane
   that pairs with the trace's *time* plane (join on `trace_id`):
   `Runtime.snapshot()`, `Runtime.top(20)`, `Runtime.tree("MyApp")` —
   read-only, JSON-safe, and capped in size. Pass `trace_id:`/
   `correlation_id:` to have them echoed into the report.
10. **Missed? Tell the loop.** When a tool fails to answer — unknown input,
    search with no hits, context on a non-Ash file — it emits a
    `[:ash_agent, :tool_gap]` telemetry event and folds `did_you_mean`
    candidates into its output so you can self-correct in one round-trip.
    Hosts aggregate the events with `AshAgentTools.Kaizen` (see the kaizen
    section below).

Compose these freely: the typical loop is describe → validate → execute →
on `Forbidden`, explain_forbidden → adjust inputs or actor.

## Authorization: listing, then verdict

The two authorization tools answer different questions, in order:

1. **"What could deny me?"** — `explain_forbidden/2` lists every policy and
   field policy (bypass flags, conditions, checks, human-readable via
   `Ash.Policy.Check.describe/2`) plus general hints on Ash's policy
   semantics. No actor needed; nothing evaluated.
2. **"Would THIS actor be denied?"** — `can/4` resolves the actor, builds
   the very changeset/query an action run would build (params optional),
   and evaluates the policies with `Ash.can/3`. **Nothing executes**: no
   action runs, nothing is written, and the evaluation itself runs with
   `run_queries?: false` — policy checks that would need a data-layer
   round-trip come back as `verdict: :maybe` instead of a guess.

The actor is one of: `:none`/`nil` (anonymous), `%{resource: MyApp.User,
id: id}` (string keys accepted; the record is resolved with
`Ash.get!/2` and `authorize?: false` — the one deliberate, unauthorized
data-layer read), `:record` (the action's own target record acts), or an
already-resolved actor struct. Update/destroy targets: pass `record:` (an
id or record) or the resolved actor record is used.

Read the report in this order: `allowed` (the boolean to gate on), then
`verdict` (`:allowed` / `:forbidden` / the honest `:maybe`), then — on a
denial — `responsible` (the non-bypass policy
`Ash.Policy.Policy.responsible_for_forbidden/2` holds accountable) and
`per_policy` (each policy's condition applicability, per-check facts, and
computed decision, read from the fact set Ash attaches to its forbidden
errors). `input_valid?` tells you whether the subject itself was well
formed; `policies`/`field_policies`/`guidance` mirror
`explain_forbidden/2` so one call has the whole picture.

```elixir
report = AshAgentTools.can(MyApp.Post, :approve, %{resource: MyApp.User, id: actor_id})
report.allowed         #=> false
report.verdict         #=> :forbidden
report.responsible.reason   #=> :unknown (nothing authorized — deny-by-default)
report.responsible.checks   #=> [%{description: "actor.admin == true", fact: false, ...}]
```

## Prefer in-VM calls over mix boots

A per-query `mix` boot costs seconds to minutes (cold compile, dependency
resolution) — measured between ~10s warm and ~2min cold — which is exactly
why agents fall back to grepping. If your session is attached to a node
that already runs the application (`iex --server`, `iex -S mix phx.server`,
a Tidewave-style `project_eval` tool, Livebook), **prefer evaluating the
API directly; do not shell out to `mix ash_agent.*` at all**. Every
function is a pure, instant call over already-loaded modules.

`AshAgentTools.eval_docs/0` returns the exact snippet to evaluate: the
facade module, every public function with an example, and a worked
describe → validate loop. When in doubt, evaluate `AshAgentTools.eval_docs()`
first and follow it.

```elixir
# the whole contract in one string — evaluate and follow it
AshAgentTools.eval_docs()

# then call directly, no mix boot:
AshAgentTools.describe_action(MyApp.Post, :create)
AshAgentTools.validate_input(MyApp.Post, :create, %{"title" => "Hi"})
AshAgentTools.context("lib/my_app/accounts/post.ex", 42)
```

The Mix tasks remain for shell-only agents; they wrap the same functions.

## Mix tasks

For agents without code execution:

- `mix ash_agent.describe` — Describes Ash resources and actions as JSON. No arguments → discovery summary; `MyApp.Post` → resource description; `MyApp.Post create` → action description
- `mix ash_agent.validate MyApp.Post create '{"title": "Hi"}'` — Validates params for an Ash action without running it
- `mix ash_agent.can MyApp.Order approve --actor MyApp.User:8e1c-...` — Answers can <actor> perform <action>? as JSON, without executing (also `--actor none`, `--actor record`, `--record ID`, optional JSON params)
- `mix ash_agent.search TERM [--kind KIND]...` — Searches symbols across loaded Ash resources as JSON; prints `{"query","kinds","count","results"}`
- `mix ash_agent.context lib/my_app/accounts/post.ex:42` — Describes the Ash context at a file position as JSON (also accepts the two-argument `PATH LINE` form)
- `mix ash_agent.references MyApp.Post title [--kind KIND]` — Prints what refers to a resource's field or action, as JSON: the accepting actions, relationships and code interfaces, and the references loaded extensions declare (A2UI columns, tables and row actions, JSON:API routes and options, GraphQL operations and options, ash_ai tools, strangler mappings and keys), each with its kind, referring module and source location. A declaration that could not be read is listed under `unreadable`, never dropped. An unknown name, or a name that is both a field and an action without `--kind`, is an error
- `mix ash_agent.manifest [--out FILE]` — Writes the semantic manifest of the compiled application as JSON: its resources, actions, policies, A2UI surfaces and row actions, and journeys, as RFC v0 symbols with their digests, in canonical JSON (two runs over the same code write the same bytes)
- `mix ash_agent.diff OLD NEW` — Diffs two semantic-manifest JSON files as JSON. Does not boot your application; pure file processing. A manifest of an unknown version, or one that is not JSON, is an error
- `mix ash_agent.journeys [--surface S] [--id ID] | --touched OLD [--new NEW]` — Lists the declared journeys and their proof, or the journeys a change touches, as JSON. Per locale, `proven: {commit, run_id, locale, browser}` or `not_proven: [reasons]`; with `--touched`, the journeys a change since the manifest OLD touches, each with the changed symbols that tie it (the optional `ash_journeys` tooling for the list)
- `mix ash_agent.runtime snapshot|top|tree [N|APP]` — BEAM runtime snapshot, top processes, or supervision tree as JSON (`--trace-id`/`--correlation-id` echoed; `top` takes `--sort`; `tree` takes `--depth`); runs `app.start` first so you observe *your* tree
- `mix ash_agent.gaps` — Digests the kaizen tool-gap telemetry aggregate as JSON (reads the ETS aggregate of the VM where `AshAgentTools.Kaizen.attach/0` was called; a fresh mix boot has none)
- `mix ash_agent.edit OP NAME_PATH [--body ...] [--write --expected-digest D]` — Semantic DSL-entity edits (dry-run by default) as JSON: `replace`, `insert-before`, `insert-after`, `delete`
- `mix ash_agent.laws [FILE...] [--code SNIPPET] [-] [--diff] [--min-tier TIER]` — Judges code against the codified iron laws as JSON (`--law ID` restricts; `-` reads stdin). No boot at all — pure text processing. With no arguments it prints the law registry.
- `mix ash_agent.rules [MODULE] [--facts JSON | --bundle FILE --facts JSON]` — Lists AshRules rule sets and dry-evaluates them as JSON (the optional `ash_rules` tooling; see the optional tooling section below)
- `mix ash_agent.transitions RESOURCE [--no-mermaid]` — Describes an AshStateMachine resource as JSON (+ Mermaid); the optional `ash_state_machine` tooling
- `mix ash_agent.processes [DOMAIN] [--key K]` — Lists BPMN process definitions per key as JSON; the optional `ash_bpmn` tooling
- `mix ash_agent.graph KEY [--version N] [--draft] [--no-elements]` — Prints one BPMN definition's compiled graph as JSON, plus the element digests
- `mix ash_agent.instance [--instance-id ID | --subject TYPE:ID] [--key K]` — Shows in-flight BPMN instances, tokens, and open tasks as JSON (read-only)
- `mix ash_agent.decisions [DOMAIN] [--key K] [--graph] [--verification]` — Lists DMN decision definitions per key as JSON; the optional `ash_decisions` catalogue
- `mix ash_agent.evaluate KEY JSON_INPUTS [--decision NAME] [--version N]` — Dry-evaluates a DMN decision against JSON inputs; records nothing
- `mix ash_agent.subjects ROOT` — Extracts code units as judgment subjects, as JSON (see "Code as judgment subjects" below)
- `mix ash_agent.seeds ROOT --standards FILE` — Seed labels for standards over code, from the laws judge and fix commits, as JSON
- `mix ash_agent.gate --verify | --explain JSON` — Explains a pre-flight gate decision, or verifies the gate's tables, as JSON (see "The pre-flight gate" above)
- `mix ash_agent.serve [--port N] [--no-watch]` — Serve the Ash introspection MCP daemon (read-only); see the next section. Same compile-only boot contract as the other introspection tasks; the application is never started.
- `mix ash_agent.domain_map [--check] [--init] [--source PATH] [--target PATH] [--adr-dir PATH]` — Render the domain map regions in a markdown file from an editorial JSON + Ash introspection (see "The domain map" below)
- `mix ash_agent.domain_map --affected BASE[..HEAD]` — The contexts an ADR change touches, as JSON (see "The domain map" below)
- `mix ash_agent.package_card [--check] [--root DIR]...` — Render a package's README regions from package_card.json (see "The package card" below); reads files only
- `mix ash_agent.adr [--check] [--contiguous] [--adr-dir PATH]` — Lists the ADR register as JSON, or checks it agrees with itself (status, supersedes/amends in both directions)

All tasks run under the **compile-only boot contract** (except
`ash_agent.runtime`, which is *justified* in a full boot — the running tree
is the point; `ash_agent.diff`/`ash_agent.laws`/`ash_agent.gaps`, which need
no application at all — `laws` never even compiles; and `ash_agent.serve`,
which keeps the contract but holds the compiled context long-lived instead
of exiting). The contract is
`app.config` + compile + the domains configured under
`config :my_app, ash_domains: [...]`. **The application is not started** —
no Oban queues consuming jobs, no projectors draining, no endpoints. If a
tool needs the running tree, that is a different tool.

Tasks print compact JSON by default (`--pretty` for humans) and guarantee
**pure-JSON stdout**: Logger output is suppressed and compilation output is
routed away from stdout for the duration of the task. Errors are answers
too — `describe`/`validate`/`search`/`edit` emit
`{"is_error?": true, ...}` JSON on stdout and exit non-zero (unknown
actions carry `did_you_mean`). Cold starts may still print dependency
compilation before the task body runs, so compile before parsing if that
matters. Flags: `--out FILE` writes the JSON to a file instead of stdout;
`--verbose` restores the logs (breaking pure-JSON stdout).

## The package card

`package_card.json` holds what a package says about itself that no other file
owns: its status, the rung of the spectrum it serves, what each companion
package enables, its surfaces, its journeys or worked example, and its limits.
`mix ash_agent.package_card` renders it into five README regions
(`<!-- package-card:<name>:start/end -->`: `overview`, `works-with`,
`surfaces`, `journeys`, `limits`).

- **Never edit a region.** Change the card, run the task, commit both.
- **Never copy a fact into the card.** The purpose is `description` in
  `mix.exs`, and how a companion arrives is read from `deps`; the task takes
  both from there and refuses a card that restates the purpose.
- **Every claim cites a file in the package.** A cited file that moved or was
  deleted fails `--check`.
- A host checks the packages it pins with `--check --root deps/<package>`.

## The domain map

**Start here when you don't yet know what governs a change.** Find the
context in `docs/DOMAIN-MAP.md` (its mission, terms and resources). Follow its
ADR links for the design intent; each link shows the record's current status,
read from the record. Then verify the live contract with `describe` and
`validate`: an ADR says what was decided, the code says what exists, and a
proposed or "accepted, not built" ADR is not evidence of either. When a
change edits an ADR, run `mix ash_agent.domain_map --affected origin/main`
and update the missions, terms or citations of the contexts it lists in the
same change. Never copy a pattern from a superseded ADR. The map cites the
successor, and `mix ash_agent.adr` shows the chain.

`mix ash_agent.domain_map` renders the domain map — a host's bounded contexts,
their planes, substrates and relationships — into the marked
`<!-- domain-map:<name>:start/end -->` regions of a markdown file, from two
inputs: the host's editorial JSON (default `docs/domain-map.json`) and what
the registered domains introspect (`config :my_app, ash_domains`, each
domain's resources, relationships, and the declared signal graph).

- **Editorial content lives in the host's JSON.** Everything between region
  markers is generated — never hand-edit a generated region; change the JSON
  or the declarations and re-run the task. Generated cells never carry prose
  the declarations do not themselves carry.
- **Host policy is JSON data, not code**: `"first_party_orgs"` (which git
  origins count as first-party, checked against `mix.lock` completeness),
  `"vendor_tokens"` (strings whose resource rows are omitted from the
  artifact), the in-repo substrate's `"path"`, and `"draft": true` while a
  seed is still being written.
- **Regeneration is manual by design** — derived output arrives through
  review. CI gates drift with `mix ash_agent.domain_map --check`, which exits
  non-zero when the regions disagree with the JSON or the domains.
- **Adoption**: `mix ash_agent.domain_map --init` seeds the JSON (one plane,
  one context per registered domain, `"draft": true` — validation holds to
  referential integrity, lock existence and completeness until you remove the
  flag) and a skeleton markdown, then prints the next steps. It never
  rewrites an existing file.
- **ADR citations are checked, and their status is derived.** A context's
  `"adrs"` are record numbers. Rendering fails if one isn't in the register
  or is superseded (cite what governs now), and if a mission, term or edge
  note writes an ADR's status in prose (`"ADR 0048, proposed"`). The status
  shown next to each link comes from the record, so it can't go stale.
- **The register itself** is checked by `mix ash_agent.adr --check`:
  headings, `Status`/`Date` lines, status families, `superseded by` naming an
  existing successor, `Supersedes`/`Amends` targets existing, a superseded
  record's own status agreeing, the `README.md` index, and dangling links
  and mentions. An ADR reference qualified by another register's name
  (`ash_enterprise ADR 0070`, `AE ADR 0070`) is left alone. Run both checks
  in CI.
- `--source`, `--target` and `--adr-dir` relocate the files when a host keeps
  them elsewhere. The renderers are pure code (`AshAgentTools.DomainMap`):
  `validate!/1` validates the JSON, `build_model/2` + `regions/3` render the
  region strings — tests and CI gates call the same functions the task calls.

## The MCP daemon (`mix ash_agent.serve`)

`mix ash_agent.serve` starts a supervised daemon in this VM: a loopback
HTTP MCP server (`127.0.0.1:4100` by default, POST-only JSON-RPC,
stateless — no sessions, no SSE) plus a file watcher on `lib/` and
`config/`. Point an MCP client at it with a `"type": "http"` entry:

```json
{ "ash-agent": { "type": "http", "url": "http://127.0.0.1:4100" } }
```

- **Tools:** `ash_describe` (no args → discovery summary), `ash_validate`,
  `ash_can`, `ash_search`, `ash_context`, `ash_forbidden`, `ash_rules`,
  `ash_transitions`, `ash_processes`, `ash_process_graph`,
  `ash_process_instance`, `ash_decisions`, `ash_decision_evaluate`,
  `ash_laws`, `ash_journeys`, `ash_journeys_touched`, `ash_gate`,
  `ash_daemon_status`, `ash_reload`. The cards (name,
  description, input schema) live in `AshAgentTools.Mcp.Cards`. All
  read-only — same contract as the facade — except that `ash_gate` (and
  `POST /gate`) append the gate's audit line. Before proposing a diff, call
  `ash_laws` with `diff` (or `source`, or a project-relative `file`;
  `min_tier`, `laws` as on `mix ash_agent.laws`): it is the deterministic
  judge, no model. Before changing UI or Ash code a journey may walk,
  write a manifest (`mix ash_agent.manifest --out tmp/before.json`); after
  the change, `ash_journeys_touched` with `old` names the journeys it
  touches and why, and `ash_journeys` gives each one's proof per locale.
  Module names in arguments are matched against
  the loaded modules, never converted to atoms. There is no
  edit tool on the daemon: write paths stay in `mix ash_agent.edit` and
  your edit tools.
- **Boot contract holds:** the daemon compiles the project and loads the
  configured domains but never starts the application. The mix boot is
  paid once at daemon start; every tool call is an in-memory read served
  through a checksum-keyed describe cache.
- **Hot reload:** file events trigger a recompile + cache invalidation,
  serialized behind the runtime process so a reload can never race a tool
  call. `ash_reload` is the manual backstop (git stash edge cases, watcher
  misses). Every reload emits `[:ash_agent, :daemon, :reloaded]` telemetry.
- **Loopback only:** the daemon is a dev tool with no auth — do not expose
  the port. Origin headers are validated (DNS-rebinding defense) and
  `MCP-Protocol-Version` is negotiated down to the client (`2024-11-05`
  accepted).
- **Optional deps:** `plug` and `bandit` (HTTP surface) and `file_system`
  (watcher) are optional — Phoenix apps ship all three. Without them the
  daemon refuses to boot (with an install hint) or starts without hot
  reload, respectively.
- Prefer the daemon over per-query `mix ash_agent.*` tasks when you are
  making **many** introspection calls in one session: the boot is paid
  once instead of per call. Single-question sessions are fine with the
  tasks. Prefer in-VM calls (above) when you are already attached to a
  running node.

## The pre-flight gate (`AshAgentTools.Gate`)

A deterministic check a harness runs before each tool call: the
repository's own rules as DMN decision tables (hit policy `FIRST`), asked
with the tool, the command, each path and the kind of repository, and
answered `allow`, `ask`, `deny` or `defer` with a `rule_id` and a `reason`.
It needs the optional `ash_decisions` dep; no model is called.

- **Tables, in order:** the host's `priv/decisions/agent_gate_rules.dmn`
  (when present), then the generic seed shipped in `priv/gate/`. The first
  answer that is not `defer` wins, so a host table can allow a narrow case
  ahead of the seed's broader refusal. Several paths: the strictest answer
  wins. Every table ends with a match-all rule that defers, which is what
  makes it complete.
- **Write rules as input columns, not cells.** Each command or path
  pattern is an input expression of type boolean (`matches(command, "...")`,
  an XPath regular expression), and rules are rows of `true`, `false` and
  `-`. The `ash_decisions` verifier can then prove the table (`mix
  ash_agent.gate --verify`: no error or warning findings, no obligations;
  overlaps are legal under `FIRST`). A `matches(?, ...)` cell is neither
  evaluable nor provable.
- **Patterns:** absent `command` and `path` are `""`, so every pattern
  sees a string. Anchor a narrow allow on the whole command (`^...$`), so a
  compound command falls through to the refusal, and keep its arguments
  to plain path characters (no `$`, backtick or parentheses), so a
  substitution never rides inside an allowed command. `.` does not cross
  a newline; avoid `.` inside a character class.
- **What the patterns read:** the command as `Request.command_input/1`
  writes it: `$IFS` is a space, a newline outside quotes is `;`, a
  here-document body is dropped, and quotes around a plain word are
  dropped (`"--force"` is `--force`). Match a command at a command
  position (the start, `;`, `&`, `|`, `(`, a backtick) and allow the
  prefixes that leave it the same command (assignments, `env`, `timeout
  N`, git's global options); the seed's columns show how.
- **Tools:** MCP tools that do what a built-in does fold into it by name:
  a shell tool is `bash`, a file-writing tool is `edit` (its
  `relative_path` is the path), and a code-evaluating tool is `eval`,
  which the seed asks about. Each path is relative to its own nearest
  repository, so a worktree nested in the checkout has its own root.
- **Directories:** the repository a command acts in follows its `cd`s
  (also inside a subshell) and `git -C`; one the shell would compute
  (`$(...)`, a backtick, a variable other than `$HOME`) is unknown, so
  its kind is `null`.
- **Repository kind** comes from git remotes and `.agents/gate.json`
  (`first_party`, `private`, `community_fork` lists of regular
  expressions over the `origin` URL; a remote named `upstream` makes a
  community fork). Unclassified is `null`, and the rules decide what it
  may do (the seed asks before a push).
- **Errors are asks.** A table that does not compile, or a request the
  gate cannot read, is `ask` with `rule_id: "gate_error"`. The adapters
  answer `ask` when the daemon is unreachable, except for read-only tools.
  Never turn either into an allow.
- **`allow` is not a grant.** The adapters leave `allow` and `defer` to the
  harness's own permissions; only `deny` and `ask` change anything.
- **Serving:** `mix ash_agent.serve` answers `POST /gate` (add
  `?format=claude_code` for Claude Code's hook output) and the MCP tool
  `ash_gate`; both append one line to `.agents/logs/gate.jsonl` with the
  rule, the table's `definition_hash` and the engine's `matched_rule_ids`.
  `mix ash_agent.gate --explain JSON` answers without writing.
- **Adapters:** `priv/hooks/claude_pretooluse.sh` (a `PreToolUse` command
  hook; POSIX `sh` and `curl`, `jq` only to let read-only tools through when
  the daemon is down) and `priv/hooks/opencode-gate.ts` (a
  `tool.execute.before` plugin, which blocks on `deny` and on `ask`).
  `ASH_AGENT_GATE_URL` points both at the daemon.
- **A guardrail, not a security boundary.** A pattern only sees what it
  anticipates. Sandboxes and harness permissions stay the security
  controls.
- **The System One rung (optional).** `config :ash_agent_tools, :gate,
  system_one: MyApp.Rung` puts a call every rules table deferred to the
  host's model rung: `judge(request, opts)` returns `{:ok, %{inputs:,
  certified:, audit:}}` or `{:error, reason}`, and the host's
  `priv/decisions/agent_gate.dmn` bands `inputs` (plus `tool` and
  `repo_kind`) into `allow`, `ask` or `deny`. The model call lives in the
  rung, in the gate service: never in a read, a calculation or a policy
  check. The gate caps the answer: an `allow` from band tables that are not
  `certified` is an `ask`, a `deny` is an `ask` (a model never refuses on
  its own), and an error, a timeout (`:system_one_timeout`, 4000 ms) or an
  unreadable answer is `ask` with `rule_id: "system_one_unavailable"`. Only
  `defer` reaches the rung. A rung that exports `child_spec/1` is started
  by the daemon (its repo, say). The audit line carries `rung` and
  `system_one` (the rung's `inputs`, `certified`, `capped` and `audit`).
  Raise the adapter's `ASH_AGENT_GATE_TIMEOUT` (default 1 s) above the
  rung's timeout.

## Optional concept tooling (the activation contract)

Some capabilities are concept-specific (compliance rules, state machines).
They ship behind **optional dependencies** so hosts that do not need the
concept pay nothing:

- **`ash_rules`** — compliance rules as data (fact schemas, rule bundles,
  dry evaluation). GitHub dep: `{:ash_rules, github: "lukegalea/ash_rules"}`.
- **`ash_state_machine`** — resource state machines. Hex dep:
  `{:ash_state_machine, "~> 0.2.13"}`.
- **`ash_bpmn`** — the BPMN process engine (definitions, graphs, in-flight
  state). GitHub dep: `{:ash_bpmn, github: "lukegalea/ash_bpmn"}`.
- **`ash_decisions`** — the DMN decision engine (catalogue, dry
  evaluation). GitHub dep: `{:ash_decisions, github: "lukegalea/ash_decisions"}`.
- **`ash_journeys`** — declared user journeys (what each walks, the
  approved run that proves it per locale). GitHub dep:
  `{:ash_journeys, github: "lukegalea/ash_journeys"}`. The journeys a
  change touches (`journeys_touched/2`) reads semantic manifests and needs
  no dep.

The contract, in both directions:

- **Add the dep → the tools activate.** Nothing to configure; the tools
  detect the integration through `Code.ensure_loaded?/1` (the module is
  loaded exactly when your app ships the dep). `AshAgentTools.availability/0`
  reports the live status per integration: `active?`, the `dep` to add,
  and the `tools` it unlocks. Check it first when unsure why a tool is
  unavailable.
- **No dep → structured error, never a crash.** The tools answer with a
  pointed `ArgumentError` ("ash_rules tooling is not available: add
  {:ash_rules, github: ...} to your deps to use this") that the MCP
  daemon and Mix tasks turn into their structured JSON errors. Nothing
  here raises at compile time: every optional integration is behind
  conditional compilation, so this package builds cleanly with or
  without any of them.

When active:

- **Rules** (`AshAgentTools.rule_sets/0`, `evaluate_rules/3`,
  `AshAgentTools.Rules`): listing reads the compiled, content-hashed
  `AshRules.Ir.Bundle` (`AshRules.Info.bundle/1`) — revisions, combining
  algorithm, content hash, fact schema (with absence semantics:
  `missing: :unknown` etc.), and rules with their predicates. Evaluation
  is **dry and pure**: a bundle (module or JSON document path) plus fact
  triples you provide → the full result (`overall`, per-rule `requirements`
  with consumed/probed/missing facts, aggregate `missing_facts`). Zero
  host state: no data layer is read, nothing is persisted. Absence
  semantics are honored — a rule probing an `:unknown` fact is `:unknown`,
  never silently compliant; read `overall` before any `compliant`.
  Names are strings: fact and predicate names, `bindings` keys and the
  values of `:atom` facts come back as strings, and atom inputs are
  converted (`{:customer, :status, :active}` and
  `{"customer", "status", "active"}` evaluate alike). A string subject from
  JSON matches a bundle subject of the same spelling, atom or string. No
  name or value from a fact or a bundle document becomes an atom. The
  DSL-level view of the same
  rule sets is searchable: fact schema entities appear as kind
  `rules_fact_schema` in `semantic_search/2` and resolve via name paths
  like `MyApp.Rules/rules_fact_schema/status` — use that to find fact
  names, and the rules tool to see them in rule context.
- **Transitions** (`AshAgentTools.transitions/2`,
  `AshAgentTools.Transitions`): projects the compiled `state_machine`
  section — `states` (wildcards expanded), `initial_states`,
  `default_initial_state`, `state_attribute`, and every `transition`
  (`action`/`from`/`to`, `:*` passed through verbatim) — plus the
  extension's own Mermaid renderings (`mermaid.state_diagram` as
  `stateDiagram-v2`, `mermaid.flowchart` as `flowchart TD`), ready to
  paste into docs. A resource without the section gets a structured error
  naming the resource — the same path as an unknown action.
- **Processes** (`AshAgentTools.processes/2`, `process_graph/2`,
  `process_instance/1`, `AshAgentTools.Bpmn`): the BPMN half. `processes`
  aggregates definitions per key — representative version (the draft when
  one exists, else the latest published), status, content hash, stored
  error count, draft flag — and **never** returns the raw `xml`, which the
  engine marks `sensitive?`. `process_graph` returns one definition's
  compiled graph plus the per-element occupancy digests a migration
  classification compares; an uncompiled draft renders its stored compile
  `errors` instead of inventing an empty graph. `process_instance` is the
  engine's own read-only export of what is in flight, plus each instance's
  open human tasks with candidates. Three lines hold here:
  - **Correlation keys are digested** unless `include_correlation_keys:
    true` is explicitly requested — the privacy line `StateExport` draws,
    kept opt-in.
  - **Token positions are interpreted against the pinned definition**, and
    each instance carries `definition_version` +
    `definition_content_hash` — so "the process changed since this
    started" is decidable, not a guess.
  - **Nothing mutates.** No task is completed, no token advanced, no
    instance cancelled: `complete_task` advances tokens and fires host
    service actions downstream, and can never be a default. (A future
    opt-in config could revisit that; today it does not exist.)
- **Decisions** (`AshAgentTools.decisions/2`, `decision_evaluate/3`,
  `AshAgentTools.Decisions`): the DMN half. `decisions` is the catalogue
  projection per key — status, draft flag, latest published version, and
  the decisions each document declares in document order; the stored
  publish-time `verification` is available per request and is reported
  **as stored** — a catalogue read has no business re-running the
  Verifier. `decision_evaluate` is a **designer preview**:
  `record: false` is hard-coded, so evaluating a decision here never
  writes an `Evaluation` row — it answers a question about the model, not
  about a case. Published by default; drafts only via `draft: true`,
  because draft evaluation churns the engine's `persistent_term` model
  cache for a document that can still change.

## Output conventions

- **stdout from the Mix tasks is pure JSON, always** — pipe it straight
  into a JSON parser. Application logger noise is suppressed (unless
  `--verbose`); compile output can still appear when the project is stale,
  so compile before parsing if that matters.
- All reports are plain maps of JSON-safe values — `Jason.encode!/1` always
  works. Atom values (module names, relationship types) encode as strings.
- Input paths and `normalized_inputs` keys are strings, matching the JSON
  params you passed in. Cast values are normalized (e.g. `"7"` becomes `7`
  for `:integer`).
- Unknown-input errors appear exactly once per input, with Ash's own hint
  (valid-inputs list, "Perhaps you meant ...") folded into the structured
  entry rather than duplicated.
- Source locations come from Spark annotations (`file`, `line`, `column`);
  they are best-effort and `nil` where unavailable.
- `context/3` derives symbol spans from consecutive annotation starts (they
  are best-effort, not parsed block ends), and its `manifests` report carries
  the manifest document's string values verbatim. With no semantic manifests
  present (`priv/semantic/**/*.json`, or the `:manifests` option) the field
  is `nil`.
- Types are normalized to readable strings: `:string`, `array<string>`,
  `ci_string` (builtins report their short name; extensions keep their
  module name). Search hits on actions/relationships report the action /
  relationship type instead of a value type.
- `diff_manifest/2` reports field-level changes with `old`/`new` values; a
  field missing on one side reports `null` there. Symbol ids follow the RFC
  §4.3 grammar, so policies (which have no name) appear as ordinal ids like
  `ash:v0:Mod#policies/0` — those ids are position-dependent by design.

## Traces, runtime state, and the kaizen loop

**`AshAgentTools.Trace.explain/2`** (facade: `explain_trace/2`) is the
read-side of trace debugging. Feed it spans from any source — a host-side
ring buffer, an OTLP export, a fixture — and read `report.errors`
(innermost first), `report.queries` (`n_plus_one?: true` entries are your
N+1s), `report.policy`, `report.async`, `report.symbols`, and
`report.truncated?` before anything else. The `:budget` (default ~8000
characters of encoded JSON) is enforced by dropping whole entries, never by
silently shortening them; pass `:backend_url` to get a deep-link echoed
back for the human you escalate to.

**`AshAgentTools.Runtime`** is point-in-time VM introspection — the state
plane that answers "which process is stuck?" while the trace answers "when
did it happen?". `snapshot/1` for vitals, `top/2` for the busiest processes
(`message_queue_len` first — the hidden-queue suspect), `tree/2` for
supervision trees. When the host ships observer_cli 2.0 the answers come
from its heap-capped, JSON-safe snapshot worker (the `observer_cli.cli/v1`
envelope, passed through verbatim under `:response`); otherwise built-in
`Process`/`:ets`/`:supervisor` walks answer, and `backend` in the report
says which. Echo `trace_id:`/`correlation_id:` to join the planes.

**The kaizen loop** turns tool failures into signal. Every miss emits
`[:ash_agent, :tool_gap]` telemetry (`tool`, `gap_kind`, `question`,
`detail` with `did_you_mean` candidates) — unknown inputs, search misses,
context misses, and `can`'s unresolvable actor records
(`actor_resolve_miss`) among them. Hosts can attach any `:telemetry`
handler; the built-in dev sink is one call:

```elixir
AshAgentTools.Kaizen.attach()   # once per dev session (iex, .iex.exs, app start)
# ... let agents miss things for a week ...
AshAgentTools.Kaizen.digest()   # or: mix ash_agent.gaps
```

Read the digest as a worklist: recurring `unknown_input` gaps with the same
candidates are an alias or doc fix waiting to happen; recurring
`context_miss`es on the same directory mean the agent is looking for a
resource that is not Ash (or is not loaded). `did_you_mean` in the tool
output itself is the same signal, folded in at the moment of failure so the
agent can self-correct immediately.

## Name paths and semantic edits

Every DSL entity has a stable **name path** — the DSL-native equivalent of
Serena's `Class/method` addressing:

    Module/attributes/name        Module/relationships/name
    Module/actions/name           Module/policies/policy[0]
    Module/calculations/name      Domain/code_interfaces/name

Custom Spark extension sections are addressed the same way, through a
namespaced dsl_path: `<extension_short_name>_<section_path>` — the
underscored last component of the extension module with a trailing
`_extension`/`_dsl` stripped (`MyApp.Rules.Dsl` → `rules`), so a
`fact_schema do … end` block resolves as
`Module/rules_fact_schema/<entity>` (nested sections extend the path).
Entity names come from the entity's own `:name`/`:id`/`:tag` field (an
atom stays an atom, a string stays a string), with a positional
`"<section>_<index>"` string fallback when an entity exposes none. An
extension kind is its dsl_path string (`"rules_fact_schema"`); nothing in
the projection makes an atom.
The same kinds appear in `semantic_search/2` (`:kinds` filter included)
and `context/3` output — search `AshAgentTools.Search.valid_kinds/0` for
the live list.

The module part may be a dot-boundary **suffix** (`User/actions/read`);
a leading `/` demands the full module name. Policies are unnamed, so they
are addressed by occurrence. `AshAgentTools.resolve/1` returns the symbol
(kind, type, span, `provenance: :source | :synthetic`) plus the file's
shape digest; misses raise with did_you_mean candidates, ambiguous
suffixes raise with the match list — refine and retry.

**Creation** — agents create more than they edit, so the editor creates
too: `Edit.create_entity(section_path, body, opts)` inserts a new entity
into any addressable section, `section_path` being
`"Module/dsl_path"` (`"MyApp.Post/actions"`). Placement ladder (reported
as `placement`): an `anchor:` + `position:` (`:after` default) next to an
existing entity; else the section tail; else, when the section's block
exists but is empty (or holds only transformer-injected entities), inside
the block before its `end`; else the block is **synthesized**
(`actions do … end` appended within the module body — after the last
section block, or before the final `end` when none exists) and the
placement says `:synthesized_section`. A duplicate identifier is refused
with a pointer to the existing entity.

**Batch apply** — `Edit.apply_batch/2` takes a list of ops (any mix of
create/replace/insert/delete, JSON-shaped maps) and applies them
transactionally: one digest handshake up front, sequential in-memory
application — later ops may anchor on entities created earlier in the
batch — one atomic write, one gate. Any failure at any step reverts
everything: no partial application. `mix ash_agent.edit --batch ops.json`
drives it from the shell.

**The formatter contract** — region-correct indentation is unconditional;
a whole-file reformat happens if and only if the touched file was already
format-clean (formatter rules resolved from the project the file lives
in, including the `locals_without_parens` its `import_deps` export). A
dirty file is left exactly as spliced and every report carries
`format_hint: "run mix format"` — never surprise-diff a file that wasn't
clean.

The Serena-shaped loop, end to end: `resolve` (address the entity) →
dry-run (diff + digest) → `--write --expected-digest` (handshake, splice,
format) → gate (recompile + validate canary, auto-revert on failure).

Boundaries, deliberate: still no daemon/MCP edit tool (edits are
compile-time DSL text; an MFA driven from client JSON over a daemon would
be RCE). Policies remain positional. Rename propagation remains future
work.

**`AshAgentTools.Edit`** performs semantic edits at those anchors:
`replace_entity_block/3`, `insert_before_entity/3`,
`insert_after_entity/3`, `safe_delete_entity/2`, `create_entity/3`,
`apply_batch/2`. The safety model is
mechanical, not prompt-level:

1. **Dry-run default.** Without `write: true` you get the planned diff and
   the file's shape digest; nothing is written.
2. **Digest handshake.** Writes require `expected_digest` from your last
   read — any change to the file in between refuses the edit
   (`stale_file`).
3. **Provenance guard.** Transformer-injected declarations (no Spark
   annotation — `defaults [:read]` actions and friends) are refused
   (`synthetic_symbol`); edit the declaring construct instead.
4. **Atomic write** with the file's EOLs and indentation preserved.
5. **Post-edit gate.** The file is recompiled with diagnostics captured and
   the resource runs a per-action validate canary; a failed gate reverts
   the file and reports the diagnostics. `safe_delete_entity/2` refuses
   while anything references the entity (`has_references`, with the list),
   extension declarations included (`references_for/3`'s `extensions`). It
   also refuses when a declaration that could refer to it could not be read
   (`references_unknown`, with the `unreadable` list): unknown is never
   "nothing refers to it".
6. **Formatter contract.** Region-correct indentation is unconditional;
   the whole file is reformatted only when it was already format-clean.
   Otherwise the report says `format_hint: "run mix format"` and nothing
   else is touched.

`mix ash_agent.edit OP NAME_PATH [--body ... | --body-file FILE]
[--anchor NAME_PATH --position after|before] [--batch FILE]
[--write --expected-digest D]` wraps all of it with the same JSON
contract.

Truncation is a ladder, not a wall: `semantic_search/2` takes
`:max_results` (default 100) and refuses over-limit searches with
per-resource counts; `context/3` takes `:max_list` (default 25) and marks
capped lists with `*_truncated?` shown/total entries.

## Function selectors

A name path and the semantic manifest name DSL declarations. To record or look
up a **plain function**, use `AshAgentTools.FunctionSelector`:

```elixir
{:ok, id} = AshAgentTools.FunctionSelector.new(MyApp.Accounts, :register, 2)
# "ash:v0:MyApp.Accounts#function:register/2"
AshAgentTools.FunctionSelector.resolve(id)
# {:ok, %{selector: id, visibility: :public, source: %{file: _, line: _}, ...}}
```

- Give `new/3` the **defined** arity: `def f(a, b \\ 1)` is `f/2`. It writes text
  and checks nothing exists. `resolve/1` answers `f/1` with `f/2`.
- All clauses of a name and arity are one symbol. Private functions resolve too.
- Macros, symbolic operators (`<~>`) and quoted names have no selector.
- Every refusal is `{:error, %{error: code, message: _}}`. `unknown_module` and
  `unknown_function` mean it is not there. `no_debug_info` means the compiled
  module cannot say (a stripped release, a module compiled in memory): do not
  read it as "removed". `not_a_function_selector` is any other `ash:v0` id.
- `source` is where the function was compiled from. The file may have changed or
  gone since.
- `AshAgentTools.resolve/1` and the edit tools take name paths, not these ids.

## The iron-law judge

`judge_laws/2` (facade for `AshAgentTools.Laws.judge/2`) checks a snippet, a
file's content, or a unified diff against the codified **26 Iron Laws**
(adapted from phxagents.dev/iron-laws, MIT — every law is a scar). It is a
deterministic, grep-tier judge: no LLM, no provider keys, and no boot at
all — a pure function over the text you hand it. Output is violations-only,
tiered by pattern certainty (`definite` → `likely` → `review`), with a
default floor of `likely` so review-tier hints stay in `counts` without
flooding `violations`.

```elixir
report = AshAgentTools.judge_laws(source)
report.violations   # [%{law: "10", name: ..., tier: "definite", line: 3, text: ..., hint: ...}]
report.counts       # %{definite: 1, likely: 0, review: 2} — every tier, even when filtered
report.laws_without_detectors  # the behavioral laws (a review checklist, not greps)
```

`diff?: true` judges only the added (`+`) lines of a unified diff — the
pre-apply gate for your own edits. `laws:` restricts by id; `:min_tier`
moves the floor. The full law text ships as the **`usage-rules/iron-laws.md`
sub-rule**, so `mix usage_rules.sync` distributes the laws themselves as
agent rules (`ash_agent_tools:iron-laws` section) alongside this file —
that sub-rule, not this paragraph, is what to consult for what each law
means.

Read hits honestly: a hit means the *pattern* matched, and the tier is the
pattern's certainty — judge context. #10 also covers atoms
built by interpolation: `:"prefix_#{x}"` and `:'#{x}'` (`definite`), and
quoted keyword or map keys such as `["#{x}": 1]` (`likely`), and the
word-list sigil `~w(... #{x} ...)a` with any delimiter, on one line or
several (`definite`, reported on the line it opens on). A #10 hit is
never baselined: rewrite the code to keep the value a string, or use
`String.to_existing_atom/1` or a fixed allow-list. This repository's
`scripts/iron-laws.sh` fails when its baseline lists one.

An atom that must be built at compile time (a Spark transformer naming a
generated action, a macro, a module attribute) carries a reviewed marker,
`# law-10: compile-time — <reason>`, where the separator is `—`, `–`, `-`
or `:` and the reason is three words or more. Put it on its own line
directly above the code:

```elixir
# law-10: compile-time — named after a declared question
name = :"answer_#{question.name}"
```

`mix format` moves a trailing comment onto its own line above the code, so
that is where the marker ends up anyway. The judge accepts it there, or on
the hit's own line. A comment line above covers only the next line: a blank
line, a code line or another comment between the marker and the hit breaks
it. The hit moves from `violations` to the report's `marked` list, with its
`reason`, and out of `counts`. The marker is read from the raw lines, so it
works with `ignore_comments: true` and `diff?: true`; one without a reason
stays a hit. In a diff the line above is the nearest context or added line
in the same hunk (removed lines are skipped); a hit on the first line of a
hunk has no line above in the diff, so only a marker on its own line counts
there, which happens with `git diff -U0`.
It covers the interpolated-atom detectors only: the `String.to_atom` family
cannot be marked. Those detectors also skip files with a `test/`
directory in their path (in a diff, the hunk's `+++` path); a snippet has no
path and is judged in full.

## Code as judgment subjects

`AshAgentTools.CodeSubjects` (facade: `code_subjects/2`) makes code units
addressable for questions judged over code. Extraction is syntactic, so it
reads any checkout, loaded or not.

```elixir
%{subjects: subjects} =
  AshAgentTools.code_subjects(root, repository: "my_app", context: [:module_header, {:section, :policies}])

subject.id          # "my_app:lib/my_app/post.ex#MyApp.Post.publish/1"
subject.location    # "lib/my_app/post.ex:42" (a committed message: its sha)
subject.kind        # :module | :function | :dsl_entity | :doc_paragraph | :diff_hunk | :commit_message

AshAgentTools.CodeSubjects.from_diff(diff, root: root)        # hunks under the unit that encloses them
AshAgentTools.CodeSubjects.from_commits(root, "main..HEAD")   # commit messages (runs git log, read-only)
AshAgentTools.CodeSubjects.locate(subjects, path, line)       # a laws-judge hit -> the subject it is about
AshAgentTools.CodeSubjects.chunk(subject, projection)         # line-aligned chunks within 1,024 tokens
```

- **Addresses survive unrelated edits.** Name paths and digests never
  contain line numbers. `resolve/3` finds a subject again in today's
  source by path and name path.
- **A question declares what it sees.** Context is chosen per question:
  `:module_header`, `:moduledoc`, `{:section, name}` or `:module`. Capture
  at extraction the union of what your questions declare; a projection
  over uncaptured context raises rather than digesting a guess.
- **Digests compare with recorded judgments** (optional `ash_judgments`
  dependency). `digest/2` is `AshJudgments.Registry.Canonical` over the
  projected state, the same computation a judgment's `state_digest` uses.
  Pass `current_digests/3` to `AshJudgments.Query` as `:current_digests`;
  a fact about changed code reads `{:unknown, :stale}`.
- **One projection module per declared context:**
  `use AshAgentTools.CodeSubjects.Projection, context: [...]` gives the
  `state_projection` and `shape/0` (for `state_shape`) a question names.
  The judge action's `input` is the subject map.
- `AshAgentTools.CodeSubjects.Fragment` is the subject resource: include
  it on your own resource, declare questions there, and pass that
  resource's name as `type:` to `subject_term/2`.
- DSL entities are recognised by syntax: a call inside a section whose
  first argument is a literal atom, or any call in `policies`,
  `field_policies`, `validations`, `changes` or `preparations`
  (addressed by occurrence). Core Ash sections match `resolve/1`'s name
  paths; an option with a literal atom value (`strategy :context`) is
  addressed as an entity too.

### Standards over code: seeds, the standing re-scan, the advisory review

- `mix ash_agent.subjects ROOT` prints the subjects as JSON (`--kind`,
  `--context`, `--diff -`, `--commits RANGE`, `--chunk`, `--locate
  PATH:LINE`, `--summary`). Pure text processing: nothing boots.
- `mix ash_agent.seeds ROOT --standards FILE` (`CodeSubjects.Seeds`) seeds
  labels for a standard from two deterministic sources. The laws judge
  gives positives where a detector exists, and a reviewed iron-laws
  baseline (`scripts/iron-laws.baseline.json`) turns excused hits into
  person-reviewed negatives. Fix commits give before/after pairs, marked
  `weak`. Seeds are candidates for a person, not verdicts.
- `CodeSubjects.Standing.assess/4` is the standing re-scan: scan, digest
  under the question's projection, read the facts, and return the units to
  judge next (stale and new). `statuses/4` rolls chunk facts up to their
  unit with `CodeSubjects.roll_up/2`; an unknown chunk never folds into
  either side.
- `CodeSubjects.Advisory.review/3` assembles a review comment. The `laws`
  section is `Laws.judge/2`'s output untouched, the model findings sit in
  a separate advisory section, and nothing there changes a deterministic
  report or exit status (ADR 0045).

## Integration posture

- Three ways in, one facade: plain functions and Mix tasks (evaluate
  in-VM or run from a shell); the MCP daemon (`mix ash_agent.serve`),
  which compiles the project and never starts it; or, with the optional
  `ash_ai` dependency, `AshAgentTools.AshAi` mounted on ash_ai's MCP router
  in a dev-only route. Pick the daemon when an MCP client should call the
  tools without the app running; pick ash_ai when the app is running and
  you want one MCP server; pick the functions when you are already
  attached to a node.
- The ash_ai adapter serves `ash_describe`, `ash_validate`, `ash_can`,
  `ash_forbidden`, `ash_context` and `ash_search` with the daemon's names,
  cards, results and errors. ash_ai wraps the arguments in an `input`
  object. Inside the app, `ash_can` reads the actor record from your dev
  data (it never runs the action), and every action refuses when `Mix` is
  not loaded.
- The boundary: dev-time, read-only introspection of the framework
  contract. Nothing here exposes the application's own actions at
  runtime — that is ash_ai's production MCP server.
- Tidewave history, for context: package-registered tools were closed
  without merging there (PRs #237, #242); a tool-definition API is an open
  proof of concept (PR #215). The functions take and return plain data, so
  they map onto such an API directly.
- If you add agent-facing behavior to this package, keep it read-only and
  JSON-encodable, add its card to `AshAgentTools.Mcp.Cards` if it is a
  daemon tool, and document it here.

## Known limits

- Domain-level `define` code interfaces are discovered by scanning loaded
  domains that list the resource; very large projects may prefer describing
  the action directly.
- `validate_input/3` reports input-level errors (casting, missing required
  keys, unknown keys, build-time errors). It cannot predict
  context-dependent failures (authorization, uniqueness checks, custom
  validations that need an actor) — those only surface when an action
  actually runs. Use `can/4` for the authorization half of that question.
- `explain_forbidden/2` requires `Ash.Policy.Authorizer` for policy
  listings; resources with other authorizers get a pointer instead.
- `can/4` answers for the input you give it, with `run_queries?: false`:
  checks that need data-layer access stay `:maybe` (the report says so),
  and a record-dependent strict check may need the `record:` option to
  become decidable. It never executes the action and never writes.
- `context/3` positions symbols via Spark annotations; modules compiled
  without debug info carry no annotations, so their symbols cannot be
  positioned (the module still cannot be matched by file) and the report
  comes back with `module: null`, `match: null`.
- `explain_trace/2` reports durations in the input's own time units (it
  cannot know whether an exporter produced nanoseconds or milliseconds),
  and its N+1 detection is purely structural: identical sources under one
  parent. It does not execute anything and does not fetch spans from a
  backend.
- `AshAgentTools.Runtime` observes the VM it runs in — point it at the node
  that actually runs your application (the `runtime` task boots it for
  you). The builtin tree walk reports a library application with no
  running top supervisor as `root: null`; that is data, not a failure.
- The kaizen ETS aggregate lives in the VM that attached it; a fresh mix
  boot digests to `gaps: []`. Emitting never raises and a broken handler
  never breaks a tool.
