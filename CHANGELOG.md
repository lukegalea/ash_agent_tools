# Changelog

## Unreleased

### Features

- `AshAgentTools.FunctionSelector`: an `ash:v0` id for a plain function, public
  or private, `ash:v0:<Module>#function:<name>/<arity>`. `new/3` writes it from
  a module, name and arity, `parse/1` reads it, and `resolve/1` finds the
  function in its compiled module's debug info. All clauses are one symbol, an
  arity made by a default resolves to the defined one, and macros and symbolic
  operators are refused. The ids of DSL declarations are unchanged, and the
  semantic manifest lists no functions.
- `mix ash_agent.package_card` renders a package's README regions from
  `package_card.json`, taking the purpose and the dependency kinds from
  `mix.exs`. `--check` fails on a stale README or a cited file that is gone;
  `--root` checks another checkout without compiling or running it.
- `mix ash_agent.adr` lists the ADR register as JSON (status, family, and
  supersedes/amends in both directions). `--check` fails when the register
  disagrees with itself. This was `mix ash_enterprise.adr.check`, moved here
  for its second host, and it now also reads `Supersedes`/`Amends`. It
  accepts MADR-style `# NNNN. Title` records.
- The domain map shows each ADR link's status, read from the record. Rendering
  and `--check` fail on a citation that isn't in the register, a superseded
  citation, or an ADR status written into prose.
- `mix ash_agent.domain_map --affected BASE[..HEAD]` prints the contexts an
  ADR change touches, following amendments and supersession.
- Usage rules: the domain map is the agents' front door to design intent.

### Bug Fixes

- The gate no longer answers `ask`/`gate_error` because the decision engine was
  still loading: the locked `ash_decisions` loads the engine's code before it
  starts an expression's 250 ms limit. A busy VM's first decision could fail
  `expression did not finish within 250ms`, which also made the gate tests fail
  under the whole suite. A host needs `ash_decisions` 7b0c5c1 or later.

### Breaking Changes

`ash_rules` now keeps the rule IR's open names as strings (fact, predicate
and variable names, `one_of` values, and the values of `:atom` facts), so no
rule text or fact value makes an atom. The tools follow it, and so does the
symbol index, which used to atomize DSL entity names. JSON output is
unchanged: an atom and its string encode the same. What changes is what an
Elixir caller gets back.

- `AshAgentTools.Rules.describe/1` and `AshAgentTools.rule_sets/0`: a fact
  schema entry's `name`, `one_of` and `dependencies` are strings, and so are a
  rule predicate's `name` and an `:atom` fact's literal `value`. Match on
  `%{name: "status"}`, not `%{name: :status}`.
- `AshAgentTools.evaluate_rules/3`: `predicate` in `consumed_facts`,
  `probed_facts` and `missing_facts` is a string, and so is the value of an
  `:atom` fact. `bindings` were already string-keyed; a bound `:atom` value is
  now a string. Derived facts are reported as `ash_rules` reports them
  (`{rule_id, :finding, n}`, unchanged). Subjects come back as given.
- `AshAgentTools.evaluate_rules/3` inputs: atom predicates and values are
  still accepted and converted. A string subject matches a bundle subject of
  the same spelling, as before, but by reading the bundle's subjects rather
  than through `String.to_existing_atom/1`.
- `AshAgentTools.Symbols.extension_symbols/1`, and so `semantic_search/2`,
  `resolve/1` and `context/3`: a custom extension symbol's `kind` is its
  dsl_path string (`"rules_fact_schema"`, was `:rules_fact_schema`). Its
  `name` is the atom or string the DSL holds (a rules DSL's fact names are
  strings), and the positional fallback is a string (`"badges_1"`, was
  `:badges_1`). Core kinds (`:attribute`, `:action`, `:calculation`,
  `:relationship`) are unchanged.
- `AshAgentTools.Search.valid_kinds/0` returns the core kind atoms followed by
  the extension kind strings. The `:kinds` filter still takes either form.

### References

- `AshAgentTools.Context.references_for/3` is public and documented: what
  refers to one field or action of a resource. The `actions`,
  `relationships` and `code_interfaces` groups keep their shape. Two groups
  are added: `extensions`, the references other Spark extensions declare
  (A2UI table columns, tables and row actions; JSON:API routes and field
  options; GraphQL queries, mutations and field options; ash_ai tools;
  strangler mappings and keys), each `%{kind, module, name, source}`; and
  `unreadable`, the declarations that raised while being read. An extension
  that is not loaded gives no entries. A module that is not a loaded Ash
  resource gives empty groups (it gave `[]` before).
- `mix ash_agent.references RESOURCE NAME [--kind KIND]` prints them.
- `context/3` is unchanged.
- The safe-delete gate (`safe_delete_entity/2`) counts the `extensions`
  group as references, so a field or action only an A2UI table, a JSON:API
  or GraphQL option, an ash_ai tool or a strangler mapping names is no
  longer deleted as unreferenced. It refuses with `references_unknown` (and
  the `unreadable` list) when a declaration that could refer to the entity
  could not be read, including the resource's own actions and
  relationships (`references_for/3` lists that failure in `unreadable` with
  `extension: :ash`; it gave empty groups before). Unknown never reads as
  "nothing refers to it".

### Semantic manifest

- The manifest names each field of a resource it lists: `attribute`,
  `relationship`, `calculation` and `aggregate` symbols
  (`ash:v0:M#attributes/NAME` and so on), so `mix ash_agent.diff` reports a
  changed constraint, a column made required or a removed calculation. An
  attribute records whether it has a default (`has_default`), never the
  default's value. A stored manifest from before this change diffs against a
  new one with every field symbol added: regenerate stored baselines once.

### Iron Laws judge

- Law #10 catches atoms built by interpolation. An interpolated quoted atom
  (`:"#{x}"`, `:"prefix_#{x}"`, `:'#{x}'`) is a `definite` hit, like
  `String.to_atom/1`. An interpolated quoted keyword or map key
  (`["#{x}": 1]`, `%{"#{x}": v}`) is a `likely` hit: a regex cannot tell
  an opening quote from a closing one, and a JSON or YAML template in a
  heredoc has the same shape. Quoted atoms with no interpolation,
  interpolation in ordinary strings and sigils, JSON written in a string
  (`~s("ref":"#{ref}")`), and a string inside an interpolation
  (`"#{if e, do: ": " <> e}"`) are not hits. A project that bumps this
  version may see new #10 hits.
- `ignore_comments: true` (`--ignore-comments`) now treats a single-quoted
  charlist or `:'...'` atom as a string, so a `#` inside one is no longer
  read as the start of a comment.
- `scripts/iron-laws.sh` fails when `scripts/iron-laws.baseline.json` lists a
  law #10 entry. Law #10 is never baselined; fix the code instead.
- A reviewed compile-time atom carries a law #10 marker on its own line:
  `# law-10: compile-time — <reason>`. The separator may be `—`, `–`, `-` or
  `:`, and the reason needs three words or more. A marked interpolated atom
  or key is reported under the report's new `marked` list (law, tier, file,
  line, text and `reason`), not under `violations`, and is left out of
  `counts`. A marker without a reason, or with a shorter one, leaves the hit
  in place and its hint asks for the reason. The marker is read from the raw
  lines, so it holds under `--ignore-comments` and `--diff`.
  `String.to_atom/1`, `List.to_atom/1`, `:erlang.list_to_atom/1` and
  `:erlang.binary_to_atom/2` cannot be marked.
- The law #10 marker also counts on a comment-only line directly above the
  hit, which is where `mix format` moves a trailing comment; a same-line
  marker could not pass `mix format --check-formatted`. No blank line, code
  line or other comment may sit between the marker and the hit, and a
  marker line covers only the line below it. In `--diff` mode the line
  above is the nearest context or added line in the same hunk (removed
  lines are skipped); a hit on a hunk's first line, as with `git diff
  -U0`, has no line above, so only a same-line marker counts there.
- The interpolated-atom detectors of law #10 skip files with a `test/`
  directory in their path (`test/...`, `apps/a/test/...`,
  `test/support/...`); in `--diff` mode that is the hunk's `+++` path. A
  `--code` snippet has no path and is judged in full, and the
  `String.to_atom` family still fires in tests.
- Every judge report carries `marked`, a list that is empty unless a line is
  marked.
- Law #10 catches the word-list sigil `~w(... #{x} ...)a` as a `definite`
  hit: the lowercase `~w` interpolates and the `a` modifier makes each word
  an atom. Every delimiter counts (`()`, `[]`, `{}`, `<>`, `||`, `//`,
  `""`, `''` and the `~w"""` / `~w'''` heredocs), and a sigil may span
  lines; the hit is reported on the line the sigil opens on, where the
  compile-time marker goes. `~W(...)a` (no interpolation), `~w(foo bar)a`,
  an escaped `\#{` and other modifiers are not hits. It skips `test/`
  paths like the other interpolated-atom detectors. In `--diff` mode the
  sigil is read from the hunk's new side (context and added lines) and
  reported when one of its lines was added; a sigil cut off by the hunk
  edge, as with `git diff -U0` when its first line is unchanged, is not
  seen. A project that bumps this version may see new #10 hits.
