# Rules for working with AshAgentTools: iron-laws (the 26 Iron Laws + judge)

The codified **26 Iron Laws** — adapted from the phxagents project's
published set (phxagents.dev/iron-laws, MIT; "every Iron Law is a scar",
audited against production Phoenix codebases and 1,351 session transcripts)
— plus the deterministic judge that checks code against them. They govern
Phoenix/Ecto/Oban/OTP work in general; `AshAgentTools.Laws` mechanically
enforces the subset that can be detected from source text.

## The judge

Given a snippet, a file's content, or a unified diff, the judge reports
violations only, tiered by pattern certainty:

- **definite** — the matched text is the violation (e.g. `String.to_atom(`)
- **likely** — the matched shape is almost always the violation (e.g.
  `Repo.all/1` inside `def mount`)
- **review** — the matched shape deserves a look (e.g. `cast_assoc/3`)

```elixir
# in-VM (attached session, no mix boot):
report = AshAgentTools.judge_laws(source)
# %{source: "inline", laws_checked: 26, violations: [...], counts: %{...},
#   clean?: false, laws_without_detectors: [...]}

AshAgentTools.judge_laws(source, min_tier: :review)  # include review-tier hits
AshAgentTools.judge_laws(source, laws: ["10", "04"]) # restrict by law id
AshAgentTools.judge_laws(diff_text, diff?: true)     # judge only added (+) lines
AshAgentTools.Laws.laws()                            # the full registry
```

```sh
# from the shell (pure text processing: no boot, no compile):
mix ash_agent.laws                            # the law registry as JSON
mix ash_agent.laws FILE [FILE...]             # judge files
mix ash_agent.laws --code 'SNIPPET'           # judge a snippet
git diff main | mix ash_agent.laws - --diff   # judge only added lines
mix ash_agent.laws FILE --min-tier review     # definite|likely|review floor
mix ash_agent.laws FILE --ignore-comments     # comments and @doc are not code
```

Default floor is `likely`: review-tier hits stay out of `violations` but are
always visible in `counts`. Five laws are behavioral (#06, #18, #20, #22,
#26; see `laws_without_detectors`, where #18 and #22 say
`detectable_from: "session"`) — apply them as a review checklist. The judge is
grep-tier, with one parse-based exception: #08 and #09 parse the source and
look at the args of an Oban job being built (`Oban.Job.new`, `Some.Worker.new`,
anything given to `Oban.insert*`). So read a hit's `hint` and judge context.

The judge reads text, so a comment or a `@doc` that mentions a pattern
trips the law about it. `--ignore-comments` (`ignore_comments: true`) blanks
`#` comments, `@doc`/`@moduledoc`/`@typedoc` values and HEEx/HTML comments
first, line for line, so line numbers hold; in `--diff` mode only the
one-line forms are applied. Off by default.

## Project laws

A project can add its own rules (its UI conventions, say) to the same judge
instead of keeping a parallel lint task. They are judged, tiered, selected
with `--law`, filtered by `--min-tier`, checked in `--diff` mode and reported
exactly like the core laws:

```elixir
# config/config.exs
config :ash_agent_tools, extra_laws: [MyAppWeb.Laws.UI]

# a module implementing AshAgentTools.Laws.Source
def laws do
  [%{id: "ui-01", name: "design-system-buttons", category: :ui,
     title: "Buttons come from the design system",
     summary: "A raw <button> drifts from the design system; use <ds-button>.",
     detectors: [%{kind: :line, tier: :likely, pattern: ~r/<button[\s>]/,
                   hint: "use <ds-button> instead of a raw <button>"}]}]
end
```

- The core numbering stays `01`–`26`. Project ids must not be all digits
  and must be unique; use a prefix (`ui-01`). Invalid laws raise
  `ArgumentError` naming the problem.
- Detectors use the core kinds (`:line`, `:mount`, `:window`, `:file`) and
  match Elixir/HEEx source text. A rule a regex cannot express (a tag that
  spans lines, a whole-file check, another language) is a `:custom`
  detector: `check: &MyApp.Laws.f/2`, called as `check.(source, meta)` with
  `meta` = `%{file:, lines:, diff?:}`, returning the lines it objects to as
  line numbers or `%{line:, text:, hint:}` maps. It runs in `--diff` mode
  too, receiving the diff text with `diff?: true`.
- A law that belongs to some files only carries `paths` and/or `exclude`,
  lists of globs (`**` crosses directories, `*` and `?` stay within one,
  `{a,b}` is alternatives) matched against the judged file's path. In
  `--diff` mode each added line is judged under its hunk's `+++` path.
  `--code` and non-diff stdin have no path: scoped laws are skipped there.
- Every violation names its `file` (the path given, or the hunk's path in
  `--diff` mode; `null` for a snippet).
- `mix ash_agent.laws` compiles the project only when project laws are
  configured (they are project modules); otherwise it stays compile-free.
- `AshAgentTools.Laws.core_laws/0` is the core registry alone;
  `AshAgentTools.Laws.laws/0` includes project laws.

## The laws

### LiveView

- **#01 — No unconditional DB queries in mount.** Mount runs twice (dead
  render + connected render); the dead render is crawler HTML. Query in
  `handle_params/3`, or `assign_async`/`stream` so data arrives on the
  connected render.
- **#02 — Streams for lists over ~100 items.** Assigns copy into every
  LiveView process; `stream/3` + `phx-update="stream"` keeps DOM and memory
  flat.
- **#03 — Check `connected?(socket)` before PubSub.** Subscribing in mount
  leaks a subscription from the dead render.
- **#18 — Check changeset errors before debugging the UI.** A form that
  "does nothing" is usually a failed changeset, not broken markup.
- **#21 — Never `assign_new` for per-mount values.** It re-runs per mount
  and hides state; assign directly. (Sanctioned home: LiveComponents.)
- **#24 — Match `{:error, %Ecto.Changeset{}}` explicitly.** Catch-all
  `{:error, _}` clauses swallow validation errors before they reach the form.

### Ecto

- **#04 — Never `:float` for money.** Floats round; use `:decimal`/`:money`.
- **#05 — Pin external values with `^` in queries.** Interpolation bypasses
  parameterization: injection and cache misses.
- **#06 — Separate queries for `has_many`; JOIN for `belongs_to`.** Per-row
  queries N+1; joining a has_many multiplies rows.
- **#15 — No implicit cross joins.** Every `join:` needs an explicit `on:`.
- **#17 — Deduplicate before `cast_assoc`.** It replays every embedded
  change and duplicates rows at scale.
- **#19 — Hidden inputs for required embedded fields.** Forms over embeds
  must round-trip the required PKs or the embed silently drops on submit.

### Oban

- **#07 — Jobs are idempotent.** They run at-least-once (retries, rescue);
  declare `unique:` and make `perform/1` replay-safe.
- **#08 — Args are string-keyed.** Oban serializes through JSON; atom keys
  come back as strings and `perform/1` pattern matches silently miss.
  Detected (`:likely` on a recognised job constructor, `:review` on a
  `...Job.new`) when the args map literal has an atom key at any depth.
- **#09 — Store IDs, not structs.** Structs freeze state at enqueue time;
  pass the id and re-read fresh. Detected the same way for a struct literal,
  a `__struct__` key, or a variable bound to a struct literal in the same
  function; `user.id` and `Map.from_struct/1` are not hits.

### Security

- **#10 — No `String.to_atom` on user input.** The atom table never GCs:
  DoS. Keep the value a string, or use `String.to_existing_atom/1` or a
  fixed allow-list. The same holds for `List.to_atom/1`,
  `:erlang.list_to_atom/1` and `:erlang.binary_to_atom/2`, and for an atom
  built by interpolation: a quoted atom (`:"prefix_#{x}"`, `:'#{x}'`) is
  `definite`, and a quoted keyword or map key (`["#{x}": 1]`,
  `%{"#{x}": v}`) is `likely`, because a JSON or YAML template in a
  heredoc has the same shape. The word-list sigil `~w(... #{x} ...)a` is
  `definite` too: lowercase `~w` interpolates and `a` makes each word an
  atom. Any delimiter counts and the sigil may span lines; the hit is the
  line it opens on. Quoted atoms with no interpolation (`:"foo-bar"`),
  `~W(...)a`, `~w(foo bar)a` and interpolation in other strings and
  sigils are not hits.
  Do not baseline a #10 hit: fix the code. A conversion that is safe today
  becomes a denial of service once a caller passes it input.

  Some atoms must be built at compile time: a Spark transformer that names
  a generated action after a declared question, a macro, a module
  attribute, a fixed pool. A reviewed one carries a marker on its own line
  directly above the code, where review sees it:

  ```elixir
  # law-10: compile-time — named after a declared question
  name = :"answer_#{question.name}"
  ```

  `mix format` moves a trailing comment onto its own line above the code,
  so write it there. A marker on the hit's own line also counts. The
  separator after `compile-time` may be `—`, `–`, `-` or `:`, and the
  reason needs three words or more. The judge then lists the hit under the
  report's `marked` (with its `reason`) instead of `violations`, and leaves
  it out of `counts`. A marker line covers only the line right below it:
  a marker two lines up, or with a blank line, a code line or another
  comment between it and the hit, does not count. A marker with no reason,
  or a shorter one, leaves the hit in place with a hint asking for it. The
  marker is read from the raw lines, so it holds under `--ignore-comments`
  and `--diff`. In a diff the line above is the nearest context or added
  line in the same hunk; a hit on a hunk's first line (as `git diff -U0`
  produces) has none, so only a same-line marker counts there. The marker
  covers interpolated atoms, keys and `~w(...)a` sigils only: `String.to_atom/1`,
  `List.to_atom/1`, `:erlang.list_to_atom/1` and
  `:erlang.binary_to_atom/2` cannot be marked.

  Files with a `test/` directory in their path (`test/...`,
  `apps/a/test/...`, `test/support/...`) may interpolate atoms: those
  detectors skip them. In `--diff` mode the path is the hunk's `+++` path;
  a `--code` snippet has no path and is judged in full. `String.to_atom` and
  its relatives still fire in tests.
- **#11 — Authorize in EVERY `handle_event`.** An event handler is a public
  endpoint; route through Ash actions with policies or check `Ash.can?`. The
  judge reads a file as authorizing when it calls `Ash.can?` or is an
  `AshA2ui.LiveRenderer` with an `actor_fn`: the renderer runs every A2UI event
  as that actor through Ash policies.
- **#12 — Never `raw/1` untrusted content.** `raw/1` marks content safe
  HTML: stored XSS. Sanitize first or drop it.

### OTP

- **#13 — No process without a runtime reason.** Processes exist to outlive
  calls (state, concurrency, fault isolation); a process per page view dies
  meaningless.
- **#14 — Supervise all long-lived processes.** Anything that must survive
  belongs in a supervision tree; `Task.start/1` leaks on crash.

### Elixir

- **#16 — `@external_resource` for compile-time files.** A module reading a
  file at compile time must declare the path or edits will not recompile it.
- **#20 — Wrap third-party APIs.** One façade module per external service;
  retries, timeouts, and shape-drift get a single home.
- **#23 — Mix tasks start only what they need.** `app.start` boots queues,
  projectors, and endpoints; prefer `app.config` + `ensure_started` of the
  apps the task actually uses.
- **#25 — Capture locale before spawning.** Spawned tasks do not inherit the
  process dictionary; capture (and restore) locale and Process-store context.

### Verification & style

- **#22 — Verify before claiming done.** Compile, test, show the output. No
  exceptions; the judge's existence is this law mechanized for style.
- **#26 — Comments aren't commit messages.** Only durable facts in code;
  narrative belongs to the commit.

## The judge over MCP

`ash_laws` serves the same judge from the daemon and the ash_ai router:
`{source | file | diff, min_tier?, laws?, ignore_comments?}` in, the report
above out. `file` is read relative to the project root and nothing outside
it. Call it with `diff` before proposing a change.

## Why this section exists

Prose rules fire unreliably; mechanical checks fire always. Run the judge on
proposed diffs before applying them (`git diff main |
mix ash_agent.laws - --diff`) and treat a non-clean report as work the
diff isn't done with.
