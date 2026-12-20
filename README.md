<!-- SPDX-FileCopyrightText: 2026 ash_agent_tools contributors <https://github.com/lukegalea/ash_agent_tools> -->
<!-- SPDX-License-Identifier: MIT -->

# AshAgentTools

**Read-only [Ash](https://ash-hq.org) introspection for AI agents.**

`ash_agent_tools` answers the questions an agent asks while composing Ash
actions on your behalf — *what resources exist? what does this action
accept? is this input valid? why was I forbidden?* — as plain,
JSON-encodable maps, without executing anything.

```elixir
AshAgentTools.list_domains()
AshAgentTools.describe_resource(MyApp.Post)
AshAgentTools.describe_action(MyApp.Post, :create)

report = AshAgentTools.validate_input(MyApp.Post, :create, %{"title" => "Hi", "score" => "7"})
report.valid?          #=> true
report.normalized_inputs["score"]  #=> 7

AshAgentTools.explain_forbidden(MyApp.Post, :create)  # which policies could deny
AshAgentTools.can(MyApp.Post, :approve, %{resource: MyApp.User, id: actor_id})
                      #=> %{allowed: false, verdict: :forbidden, per_policy: [...], responsible: ...}

AshAgentTools.semantic_search("tag")   #=> [%{resource: MyApp.Post, kind: :action, name: :by_tag, ...}]
AshAgentTools.diff_manifest("old.json", "new.json")  #=> %{summary: %{added: 1, ...}, ...}
AshAgentTools.semantic_manifest(:my_app)            #=> %{"symbols" => [...], "hashes" => ...}
AshAgentTools.journeys_touched("before.json", AshAgentTools.semantic_manifest(:my_app))
                      #=> %{journeys: [%{id: "...", reasons: [%{symbol: ..., change: "changed"}]}]}

{:ok, ctx} = AshAgentTools.context("lib/my_app/accounts/post.ex", 42)
ctx.module.name        #=> "MyApp.Post"
ctx.match.name         #=> :title  (the symbol whose declaration covers line 42)
ctx.references         #=> actions that accept it, interfaces that call it, ...

report = AshAgentTools.explain_trace(spans)  #=> errors innermost first,
                                             #=> queries with N+1 flagged, policies, ...
AshAgentTools.Runtime.top(20)          #=> the busiest processes, JSON-safe
AshAgentTools.Runtime.tree("MyApp")    #=> your supervision tree
AshAgentTools.Kaizen.attach()          #=> fold every tool miss into an ETS aggregate

# optional concept tooling — hosts add the dep, the tools activate:
AshAgentTools.availability()           #=> which integrations are active, and the dep to add
AshAgentTools.rule_sets()              #=> AshRules bundles: fact schemas, rules, content hashes
AshAgentTools.evaluate_rules(MyApp.Rules, facts)  #=> dry evaluation: overall + per-rule outcomes
AshAgentTools.transitions(MyApp.Order) #=> states, transitions, and the Mermaid diagrams
AshAgentTools.journeys(surface: "users")  #=> {:ok, %{journeys: [%{id: ..., locales: [%{proven: ...}]}]}}
```

**Already attached to a running node?** Don't pay a mix boot per query —
evaluate the API directly (via `project_eval`, Livebook, `iex --server`).
`AshAgentTools.eval_docs()` returns the exact snippet to evaluate: the
facade module, every public function with an example, and a worked loop.

Or from the shell, no code execution required:

```sh
mix ash_agent.describe                       # discovery summary
mix ash_agent.describe MyApp.Post            # resource description
mix ash_agent.describe MyApp.Post create     # action contract
mix ash_agent.validate MyApp.Post create '{"title": "Hi"}'
mix ash_agent.validate MyApp.Post create '{"title": "Hi"}' --out report.json
mix ash_agent.can MyApp.Order approve --actor MyApp.User:8e1c-...   # the verdict, no execution
mix ash_agent.search tag                     # find symbols by name substring
mix ash_agent.context lib/my_app/accounts/post.ex:42  # what lives at this position
mix ash_agent.references MyApp.Post title  # what refers to a field or action
mix ash_agent.manifest --out before.json   # the semantic manifest of the compiled app
mix ash_agent.diff manifest-old.json manifest-new.json
mix ash_agent.journeys --touched before.json # the journeys a change since before.json touches
mix ash_agent.runtime snapshot               # also: top 20 | tree MyApp
mix ash_agent.gaps                           # the kaizen tool-gap digest
mix ash_agent.laws lib/foo_live.ex           # the iron-law judge (also: --code, --diff, stdin)
mix ash_agent.rules                          # optional: AshRules bundles (also: --facts, --bundle)
mix ash_agent.transitions MyApp.Order        # optional: states/transitions + Mermaid
mix ash_agent.processes                      # optional: BPMN definitions per key
mix ash_agent.graph access_request --version 2   # optional: one definition's graph + digests
mix ash_agent.instance --key access_request  # optional: in-flight state (read-only)
mix ash_agent.decisions                      # optional: the DMN catalogue
mix ash_agent.evaluate surcharge '{"region": "international"}'  # optional: dry evaluation, records nothing
mix ash_agent.journeys --surface users       # optional: journeys and the run that proves each
mix ash_agent.edit replace MyApp.Post/attributes/score \
  --body "attribute :score, :integer, allow_nil?: false"   # dry-run; add --write --expected-digest D to apply
```

Both tasks emit **pure JSON on stdout** (application logger noise is
suppressed; `--verbose` keeps it) so output pipes straight into a JSON
parser.

## How agents reach it

The tools are one read-only facade (`AshAgentTools`) with three ways in:

- **Plain functions and Mix tasks.** Evaluate the facade from
  `project_eval`, Livebook or `iex`, or run `mix ash_agent.*` from a shell.
  Agents learn the API from the bundled `usage-rules.md`. Nothing to
  register, and nothing in the tool list until an agent needs it.
- **An MCP daemon.** `mix ash_agent.serve` serves the facade as MCP tools
  on loopback. It compiles your project and never starts it, so it works
  whether or not your app or Phoenix is running.
- **Inside ash_ai's MCP router.** With the optional `ash_ai` dependency,
  `AshAgentTools.AshAi` serves nine of the daemon's tools (`ash_describe`,
  `ash_validate`, `ash_can`, `ash_forbidden`, `ash_context`, `ash_search`,
  `ash_laws`, `ash_journeys`, `ash_journeys_touched`)
  from your running app in dev. See [Using it with ash_ai](#using-it-with-ash_ai).

All surfaces return the same JSON-encodable maps. The tool cards (name,
description, input schema) live in one module, `AshAgentTools.Mcp.Cards`,
and both MCP surfaces read them from there.

### Where this fits

| | Where it runs | Needs the app started? | Auth | Purpose |
|---|---|---|---|---|
| [Tidewave](https://github.com/tidewave-ai/tidewave_phoenix) | Inside the running app, as a plug in the endpoint | Yes | None; local requests only by default | Evaluate code, run SQL, read logs and docs in the running app |
| [ash_ai](https://github.com/ash-project/ash_ai) dev MCP (`AshAi.Mcp.Dev`) | Inside the running Phoenix endpoint, in the code-reloading block | Yes | None; dev only | Dev tools for agents: list resources, usage rules, generators |
| ash_ai production MCP (`AshAi.Mcp.Router`) | Your app's router | Yes | OAuth 2.1 or API keys | Exposes your app's own actions to external agents |
| ash_agent_tools daemon (`mix ash_agent.serve`) | A separate `mix` process | No: it compiles the project and never starts it; Phoenix is not needed | None; loopback only | Read-only introspection: describe, validate, can, forbidden, search, context |
| ash_agent_tools via ash_ai (`AshAgentTools.AshAi`) | Inside the running app, on ash_ai's MCP router in a dev-only route | Yes | None; dev only (refuses when `Mix` is not loaded) | The same read-only tools, next to ash_ai's own dev tools |

This package does dev-time, read-only introspection of the framework
contract (what resources, actions, inputs and policies exist, and what they
would do). It never exposes your application's actions at runtime; that is
what ash_ai's production MCP server is for.

A note on history: two Tidewave PRs that let packages register their own
tools ([#237](https://github.com/tidewave-ai/tidewave_phoenix/pull/237),
[#242](https://github.com/tidewave-ai/tidewave_phoenix/pull/242)) were
closed without merging. Tidewave has a proof of concept for a tool-definition API
([#215](https://github.com/tidewave-ai/tidewave_phoenix/pull/215), open as
of 2026-10-15). The facade functions take and return plain data, so they
map onto such an API directly if one lands.

## Using it with ash_ai

`AshAgentTools.AshAi` is an ash_ai tool domain. Its resource,
`AshAgentTools.AshAi.Tools`, has one generic action per tool. Each action
calls the daemon's dispatch, so names, descriptions, input schemas, results
and errors match the daemon. It compiles only when `ash_ai` is in your deps.

```elixir
def deps do
  [
    {:ash_ai, "~> 1.1"},
    {:ash_agent_tools, github: "lukegalea/ash_agent_tools", only: :dev, runtime: false}
  ]
end
```

**Mounting it today (ash_ai 1.1 and later).** ash_ai's dev plug,
`AshAi.Mcp.Dev`, serves a fixed tool list, so mount `AshAi.Mcp.Router`
on its own path in your router's dev-only block:

```elixir
if Application.compile_env(:my_app, :dev_routes) do
  scope "/" do
    forward "/ash_agent/mcp", AshAi.Mcp.Router,
      otp_app: :my_app,
      protocol_version_statement: "2024-11-05",
      actions: [{AshAgentTools.AshAi.Tools, :*}],
      tools: [:ash_describe, :ash_validate, :ash_can, :ash_forbidden, :ash_context,
              :ash_search, :ash_laws, :ash_journeys, :ash_journeys_touched]
  end
end
```

Then add `http://localhost:4000/ash_agent/mcp` to your MCP client config.
ash_ai's MCP server wraps each tool's arguments in an `input` object
(`{"input": {"resource": "MyApp.Post", "action": "create"}}`).

**Proposed upstream: one dev server.** A change proposed to ash_ai would
let its dev plug take extra tool domains, so the tools appear next to
ash_ai's own dev tools on `/ash_ai/mcp`. It is not available in ash_ai yet.
If it lands as proposed, the endpoint would read:

```elixir
plug AshAi.Mcp.Dev,
  otp_app: :my_app,
  dev_tool_domains: [AshAgentTools.AshAi]
```

What runs where: inside the app the tools run in your app's VM.
`ash_describe`, `ash_validate`, `ash_forbidden`, `ash_context` and
`ash_search` read compiled DSL only. `ash_can` reads the actor record (and,
for update/destroy, the target record) with an unauthorized `Ash.get`, so
it reads your dev data; it never runs the action. `ash_journeys` reads the
journeys lock and approved runs under the project root, and
`ash_journeys_touched` reads manifest files there. Every action refuses
when `Mix` is not loaded, as in a release. The daemon-only tools
(`ash_daemon_status`, `ash_reload`) and the optional concept tools are not
part of the adapter, and the adapter's own domain and resource are left
out of discovery.

## Features

- **Discovery** — `list_domains/0`, `list_resources/0` over loaded modules.
- **Resource descriptions** — fields (types, constraints, nullability,
  defaults), relationships, actions with typed arguments, and source
  locations lifted from Spark annotations.
- **Action contracts** — required/optional/private input keys with
  normalized types, return shapes, and code interfaces (resource-level and
  domain-level `define`s).
- **Input validation without execution** — casts each param with
  `Ash.Type.cast_input/3` (the same machinery Ash uses at runtime), reports
  missing/unknown/invalid inputs, and returns JSON-safe normalized values.
  The changeset/query is built with `error?: false` and never run.
- **Authorization guidance** — `explain_forbidden/2` lists an action's
  policies (bypass flags, conditions, checks) in human-readable form via
  `Ash.Policy.Check.describe/2`, with hints for reasoning about them.
- **Actor-aware verdicts** — `can/4` resolves an actor (a resource + id
  spec, resolved with an unauthorized `Ash.get!/2`; `:none`; or the target
  record itself), builds the very changeset/query an action run would
  build, and evaluates the policies with `Ash.can/3` — **without executing
  anything**. The evaluation runs with `run_queries?: false`, so
  data-dependent checks surface as an honest `:maybe`; denials come with
  the fact-backed `per_policy` breakdown (read from the fact set Ash
  attaches to its forbidden errors, via the public
  `Ash.Policy.Policy.evaluate/2` / `fetch_fact/2` /
  `responsible_for_forbidden/2`) naming the policy that decided it.
- **Optional concept tooling** — concept-specific capabilities arrive
  behind *optional* dependencies: hosts add the dep, the tools activate
  (`availability/0` reports which are active and the dep to add); without
  a dep the tools answer with a structured "add this dep" error and
  nothing fails at compile time:
  - **`ash_rules`** (compliance rules as data): `rule_sets/0` lists loaded
    rule bundles with fact schemas, rules, and content hashes;
    `evaluate_rules/3` dry-evaluates a bundle (module or JSON document)
    against fact triples you provide — the full `AshRules.Result`
    (overall, per-rule outcomes with provenance, missing facts), zero host
    state.
  - **`ash_state_machine`** (resource state machines): `transitions/2`
    projects states, transitions (`action`/`from`/`to`), initial states,
    and the extension's own Mermaid `stateDiagram-v2` / `flowchart TD`
    renderings.
  - **`ash_bpmn`** (BPMN process engine): `processes/2` aggregates the
    host's process definitions per key (versions, statuses, drafts, stored
    error counts, content hashes — never the `sensitive?` xml);
    `process_graph/2` returns one definition's compiled graph with
    `AshBpmn.StateExport.elements/1` occupancy digests (an uncompiled draft
    renders its stored compile errors instead); `process_instance/1` shows
    what is in flight — tokens interpreted against the definition each
    instance **pinned** (`definition_version` + `definition_content_hash`
    so drift is decidable), plus open human tasks with their candidate
    rows. Correlation keys stay digested unless explicitly requested, and
    nothing mutates: no task is completed, no token advanced — those are
    host mutations with downstream effects, deliberately outside this
    toolset (a future opt-in config could revisit that).
  - **`ash_decisions`** (DMN decisions): `decisions/2` is the
    `AshDecisions.Catalogue.entries/2` projection — keys, drafts, the
    decisions each document declares — with the stored publish-time
    verification available per request (the Verifier is not re-run);
    `decision_evaluate/3` evaluates a **published** decision against
    inputs with `record: false` hard-coded — a designer preview that never
    writes an `Evaluation` row. Draft evaluation sits behind an explicit
    flag because it churns the engine's model cache.
- **Symbol search** — `semantic_search/2` finds attributes, actions,
  calculations, and relationships across loaded resources by name substring
  (case-insensitive, optional kind filter), each hit with its normalized
  type and Spark source location.
- **Custom extension sections** — Spark extension sections beyond Ash's
  core DSL (an `a2ui do … end` block, a rules DSL's `fact_schema`) are
  projected into the symbol index generically: each becomes a namespaced
  kind `<extension>_<section>` (e.g. `MyApp.Rules.Dsl` + `fact_schema` →
  `"rules_fact_schema"`, a string), with entity names from
  `:name`/`:id`/`:tag` (never atomized) and a positional fallback for
  entities that expose none — so search, context,
  name paths, and semantic edits reach custom DSL entities with no
  per-DSL code.
- **Position context** — `context/3` takes a file path and 1-based line and
  returns which loaded Ash resource/domain declares there, the symbol whose
  declaration span covers the line, the nearest symbols, what references
  the matched symbol (actions that accept an attribute, code interfaces
  that call an action, relationships wired through it), and — when
  `priv/semantic/**/*.json` manifests exist — manifest-derived relations.
  One call replaces the grep → read → re-grep loop; misses are graceful.
- **In-VM bootstrap** — `eval_docs/0` returns the exact snippets an agent
  attached to a running node should evaluate to use every function
  instantly, skipping the seconds-to-minutes per-query mix boot.
- **Semantic manifests** — `semantic_manifest/1` (`mix ash_agent.manifest`)
  writes one document for a compiled app: its resources, actions, policies
  (as shape: bypass, condition and check descriptions), A2UI surfaces and
  row actions, and journeys with the symbols each references, as symbols
  with the `ash:v0:<Module>#<dsl_path>/<name>` ids and `identity`/`shape`/
  `content` digests proposed in the *Spark/Ash Semantic Manifest, v0* RFC.
  Canonical JSON, no spans: two builds of the same code are the same bytes.
- **Manifest diffing** — `diff_manifest/2` structurally diffs two
  semantic-manifest JSON documents by stable symbol id into
  added/removed/changed symbol sets. A document of an unknown
  `manifest_version`, or one that is not JSON, is an error.
- **Journeys** — with the optional `ash_journeys` dep, `journeys/1`
  (`mix ash_agent.journeys`) lists the declared journeys, the surfaces and
  row actions each walks, and per locale the approved run that proves it
  (`proven: {commit, run_id, locale, browser}`, from
  `AshJourneys.Index.status/5`) or why it is not (`not_proven: [reasons]`);
  an unknown surface or id answers with `did_you_mean`.
  `journeys_touched/2` (`mix ash_agent.journeys --touched OLD`) takes two
  semantic manifests, before and after a change, and names the journeys
  the change touches, each with the changed symbols that tie it (its
  surfaces, the row actions on tables it shows, the actions, resources and
  policies behind the row actions it takes). An unreadable or unknown
  manifest is an error, never "no journey touched".
- **Trace reduction** — `explain_trace/2` turns an OpenTelemetry span list
  into a budget-bounded report: errors innermost first, queries with
  structural **N+1 detection**, policies, notifications, async branches,
  and the `ash.symbol_id`s in the trace — with an honest `truncated?` flag
  and an optional `backend_url` deep-link. Pure and dependency-free: bring
  spans from any source.
- **BEAM runtime introspection** — `AshAgentTools.Runtime` answers
  `snapshot/1`, `top/2` (busiest processes — the hidden-queue hunt), and
  `tree/2` (supervision trees). When the host ships observer_cli 2.0 it
  delegates to its heap-capped, JSON-safe snapshot worker (the versioned
  `observer_cli.cli/v1` envelope, passed through verbatim); otherwise
  built-in `Process`/`:ets`/`:supervisor` walks answer. `trace_id`/
  `correlation_id` opts are echoed back, joining the state plane to a
  trace.
- **Kaizen loop** — tool misses (unknown input, search miss, context miss)
  emit `[:ash_agent, :tool_gap]` telemetry with `did_you_mean` candidates
  folded into the tools' output. `AshAgentTools.Kaizen.attach/0` is a
  dev-only ETS sink; `digest/0` (or `mix ash_agent.gaps`) turns the
  aggregate into the alias/doc-fix worklist. Emitting never raises and a
  broken handler never breaks a tool.
- **Name paths & semantic edits** — `resolve/1` pins any DSL entity by
  name path (`MyApp.Post/actions/by_tag`, `.../policies/policy[0]`,
  suffix-matched modules) with spans, provenance, and a shape digest;
  `AshAgentTools.Edit` performs anchor edits (`replace_entity_block`,
  `insert_before_entity`, `insert_after_entity`, `safe_delete_entity`)
  **and creation** (`create_entity` — into any addressable section, empty
  sections included: a missing `actions do … end` block is synthesized
  inside the module body) with a mechanical read-before-edit digest
  handshake, a provenance guard against transformer-injected declarations,
  atomic writes that preserve EOLs/indentation, and a post-edit compile +
  validate gate that reverts on failure. `apply_batch/2` applies a mix of
  ops to one file transactionally — one handshake, sequential in-memory
  application (later ops may anchor on earlier creations), one write, one
  gate, no partial application. `mix ash_agent.edit` is dry-run by default
  and takes `--batch <json-file>`. Search and context outputs use
  Serena-style truncation ladders (over-limit refinement errors, capped
  lists with shown/total markers). The formatter contract: region-correct
  indentation always; a whole-file reformat only when the file was already
  format-clean — otherwise a `format_hint` tells you to run `mix format`.

- **Iron-law judge** — `judge_laws/2` (and `mix ash_agent.laws`) checks a
  snippet, file, or unified diff against the codified *26 Iron Laws*
  (adapted from [phxagents.dev/iron-laws](https://phxagents.dev/iron-laws),
  MIT) with deterministic grep-tier detectors — no LLM, no keys, no boot.
  Violations-only output at three certainty tiers (`definite`, `likely`,
  `review`) with counts for every tier; the law text ships as the
  `usage-rules/iron-laws.md` sub-rule for `mix usage_rules.sync`. Projects
  add their own laws through `config :ash_agent_tools, extra_laws: [...]`
  (`AshAgentTools.Laws.Source`), judged alongside the core 26 and scoped to
  files with `paths`/`exclude` when a rule belongs to some of them only.

- **Code as judgment subjects** — `code_subjects/2` (`AshAgentTools.CodeSubjects`)
  turns a checkout into addressable subjects for questions judged over
  code: modules, functions (all clauses of a name/arity), DSL entities,
  `@moduledoc`/`@doc` and Markdown paragraphs, diff hunks and commit
  messages. Each has a stable id (`"<repository>:<path>#<name_path>"`,
  e.g. `MyApp.Post.publish/1`, `MyApp.Post/policies/policy[0]`), a
  clickable `path:line`, and its text. Line numbers are never part of an
  address or a digest, so editing one function leaves every other
  function's address and digest alone. With the optional `ash_judgments`
  dependency, `digest/2` hashes what a question sees (the unit's text plus
  the context it declares: the module header, the moduledoc, a DSL
  section such as `policies`, or the whole module) exactly as a recorded
  judgment's `state_digest`, `current_digests/3` feeds
  `AshJudgments.Query` so facts about changed code read `stale`, and
  `AshAgentTools.CodeSubjects.Projection` declares a question's
  projection. `chunk/3` splits units that would not fit the decision
  model's context (1,024 tokens by default), and
  `AshAgentTools.CodeSubjects.Fragment` is the subject resource a host
  declares its questions on. `mix ash_agent.subjects` prints subjects as
  JSON; `mix ash_agent.seeds` seeds labels for a standard from the laws
  judge (and a reviewed iron-laws baseline) and from fix commits;
  `CodeSubjects.Standing` re-scans a checkout and returns the units whose
  facts are stale or missing; `CodeSubjects.Advisory` builds a review
  comment whose iron-laws section is the judge's output, untouched.

- **MCP daemon** — `mix ash_agent.serve` starts a supervised, loopback-only
  MCP server (POST-only JSON-RPC over HTTP on `127.0.0.1:4100`, stateless,
  no sessions, no SSE) that exposes the facade as tools: `ash_describe`,
  `ash_validate`, `ash_can`, `ash_search`, `ash_context`, `ash_forbidden`,
  `ash_rules`, `ash_transitions`, `ash_processes`, `ash_process_graph`,
  `ash_process_instance`, `ash_decisions`, `ash_decision_evaluate`,
  `ash_laws` (the deterministic iron-laws judge, no model: a snippet, a
  project file or a diff in, the `mix ash_agent.laws` report out),
  `ash_journeys` (the declared journeys and the run that proves each),
  `ash_journeys_touched` (the journeys a change between two semantic
  manifests touches), `ash_daemon_status`, and `ash_reload`.
  Same compile-only boot contract as
  the tasks — the mix boot is paid once at daemon start, every tool call is
  an in-memory read — plus a debounced `lib/`/`config/` file watcher that
  recompiles and invalidates caches behind a serialized reload mutex. Add a
  `"type": "http"` entry pointing at `http://127.0.0.1:4100` to your MCP
  client config. `plug`/`bandit`/`file_system` are optional deps (Phoenix
  apps already have all three). Phoenix itself is not needed: a plain Ash
  project adds `plug` and `bandit` (both `only: :dev`). Without
  `file_system` the daemon starts without hot reload, and `ash_reload` is
  the manual refresh.

## Pre-flight gate

`AshAgentTools.Gate` checks an agent's tool call before it runs, against
the repository's own rules written as DMN decision tables, and answers
`allow`, `ask`, `deny` or `defer` with the rule and its reason. The
generic seed (`priv/gate/agent_gate_rules.dmn`) refuses force pushes,
pushes from a community fork, `--no-verify` and killing processes by
pattern, asks before a push from a repository it cannot classify, and
asks before an MCP tool that evaluates code (shell and file-writing MCP
tools meet the same rules as `Bash` and `Edit`). A
host adds its own rules in `priv/decisions/agent_gate_rules.dmn`, which is
asked first. Evaluation is `ash_decisions`' dry evaluation (no
`Evaluation` row); the tables pass its verifier (`mix ash_agent.gate
--verify`).

The daemon serves it as `POST /gate` and the MCP tool `ash_gate`, and logs
every decision to `.agents/logs/gate.jsonl`. Two thin adapters post to it:

- Claude Code: `priv/hooks/claude_pretooluse.sh`, a `PreToolUse` hook.
  ```json
  {"hooks": {"PreToolUse": [{"hooks": [{"type": "command", "timeout": 5,
    "command": "ASH_AGENT_GATE_URL=http://127.0.0.1:4100/gate deps/ash_agent_tools/priv/hooks/claude_pretooluse.sh"}]}]}}
  ```
- opencode: `priv/hooks/opencode-gate.ts`, a `tool.execute.before` plugin
  (copy it into `.opencode/plugins/`).

When the daemon does not answer, both ask a person instead of allowing
(read-only tools pass). Debug a rule with `mix ash_agent.gate --explain
'{"tool":"bash","command":"git push -f origin main","cwd":"."}'`.

A host can put the calls no rule speaks to (`defer`) to a model as well:
`config :ash_agent_tools, :gate, system_one: MyApp.Rung` names a module
whose `judge/2` asks the host's declared questions and returns readings,
which the host's `priv/decisions/agent_gate.dmn` bands into `allow`, `ask`
or `deny`. The gate only lets this rung make a call stricter: an `allow`
needs certified band tables, a `deny` becomes an `ask`, and an error or a
timeout is an `ask`. See `AshAgentTools.Gate`.

**The gate is a guardrail, not a security boundary.** Its patterns see
only what they anticipate, and an agent can phrase a command none of them
match. Sandboxes and the harness's own permissions remain the security
controls.

## Compile-only boot

The introspection tasks (`describe`, `validate`, `search`, `context`,
`edit`) boot `app.config` + compile only — **your application is never
started**: no Oban queues consuming jobs mid-task, no projectors draining,
no side effects. Introspection needs compiled DSL state, not a running
app. Only `runtime` boots the application (the running tree is the point),
and `diff`/`laws`/`gaps` need nothing at all — `laws` never even compiles.

`serve` follows the same contract: the daemon compiles your project and
loads the configured domains, then serves reads from memory. The
application is never started inside the daemon; your running app (if any)
is a separate node.

## Installation

```elixir
def deps do
  [
    {:ash_agent_tools, github: "lukegalea/ash_agent_tools", only: :dev, runtime: false}
  ]
end
```

Install it from GitHub. The hex package named `ash_agent_tools` is a
different, unrelated project.

Ash (`~> 3.0`) is the only runtime dependency besides `jason`,
`telemetry`, and `sourceror` (precise AST ranges for the edit tools; small,
pure Elixir, and already in most Ash projects' graphs via igniter). The
BEAM runtime tools use observer_cli 2.0 (+ recon) when the **host
application** ships them — both are optional, dev-only, and never pulled in
by this package; without them the built-in backends answer. The same holds
for the **concept tooling**: `ash_rules`, `ash_bpmn`, `ash_decisions` and
`ash_journeys` (GitHub: `lukegalea/…`) and `ash_state_machine` (hex,
`~> 0.2.13`) are optional — add the dep in your app and the rules/
transitions/processes/decisions/journeys tools activate; omit one and those tools answer with a structured
install hint while this package keeps compiling with zero forced
dependencies.

## Usage rules for agents

This package ships a `usage-rules.md` at the package root, following the
[usage_rules](https://hexdocs.pm/usage_rules) convention. If your project
uses `mix usage_rules.sync`, add `:ash_agent_tools` to the sync list and the
rules land in your `AGENTS.md` automatically.

## Limitations

- Discovery sees **loaded** modules; the Mix tasks handle loading for you.
- Validation reports input-level problems only — authorization, uniqueness,
  and actor-dependent validations surface when an action actually runs.
- `can/4` evaluates policies, not the action: nothing executes, and with
  `run_queries?: false` checks that would need a data-layer round-trip
  come back as `:maybe` rather than a guess. `explain_forbidden/2` remains
  the static listing — the two are designed to be read together.
- `context/3` positions symbols via Spark annotations; modules compiled
  without debug info carry none, so their files cannot be matched (the
  report comes back `module: null`, `match: null`).
- `diff_manifest/2` operates on manifest documents, not live modules — pair
  it with an exporter once one exists (the RFC's `mix ash.manifest.dump
  --semantic` proposal), or hand-authored fixtures.
- `explain_trace/2` reports durations in the input's own time units, and its
  N+1 detection is structural (identical sources under one parent); it does
  not fetch spans from a backend.
- `AshAgentTools.Runtime` observes the VM it runs in; a library application
  without a running top supervisor reports `root: null`.
- The kaizen ETS aggregate lives in the VM that attached it; a fresh mix
  boot digests to `gaps: []` (run `mix ash_agent.gaps --out` from the
  attached session, or call `digest/0` in-VM).

## Contributing

Conventional Commits; MIT licensed with REUSE/SPDX headers on every source
file (`reuse lint` clean; `eval/` fixtures are annotated via `REUSE.toml`).

Agents: read [AGENTS.md](AGENTS.md) before you change this repository. It links the agent constitution (`AGENT_PRINCIPLES.md`).

### Development environment

`devenv.nix` holds the toolchain CI uses: OTP 27, Elixir 1.20, PostgreSQL 16
and `xmllint`. `devenv shell` gives it to you locally. The same file builds
the dev container image that `.devcontainer/devcontainer.json` uses:

```sh
devenv container build devenv
devenv container copy devenv --registry docker-daemon:   # load into Docker
devenv container copy devenv                              # push to the registry in devenv.nix
```

In the dev container, `postStartCommand` starts PostgreSQL on
`localhost:5432`, so `mix test` runs the whole suite. `postCreateCommand`
adds a staged platform CA (`.sdlc-ca-bundle.crt`) to the trust store without
`sudo`; see `.devcontainer/install-ca.sh`. When you change `devenv.nix` or
`devenv.lock`, bump `containers.devenv.version` and the image tag in
`devcontainer.json` together.

### Checks before a push, and in CI

Run `bin/install-hooks` once per clone. Git then runs `.githooks/pre-push`
before every push: it runs `scripts/pre-ci --only push`, the static checks CI
runs (compile with warnings as errors in test and dev, format, Credo, unused
dependencies and the Iron Laws judge), inside the devenv shell when devenv is
installed.

Pull requests run `.github/workflows/lean.yml`: those static checks from the
same script, and the tests. Its `gate` job is the required check. Pushes to
master, tags and a weekly run also run dialyzer, the docs, both dependency
audits and REUSE (`elixir.yml`), skip a tree a green run already tested, and
keep one issue open while that run is red.

## License

MIT — see [LICENSES/MIT.txt](LICENSES/MIT.txt).
