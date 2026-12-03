# Changelog

## Unreleased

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
