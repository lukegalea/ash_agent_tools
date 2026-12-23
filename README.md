<!-- SPDX-FileCopyrightText: 2026 ash_agent_tools contributors <https://github.com/lukegalea/ash_agent_tools> -->
<!-- SPDX-License-Identifier: MIT -->

# AshAgentTools

<!-- package-card:overview:start -->

Lets a coding agent ask a compiled Ash app what its actions accept, check an input and see who may run it, without starting the application. Also checks code against the Iron Laws and edits DSL blocks.

- **Status:** early. 0.1.0, unreleased, git only. The API may change.
- **On the [spectrum](https://github.com/lukegalea/ash_enterprise/blob/main/docs/manifesto/08-models-observe-declarations-decide.md#the-spectrum):** underneath it: every rung uses this. It reads what your app declares and helps agents work on it. The optional gate applies decision tables.
- **Where it fits:** [the domain map](https://github.com/lukegalea/ash_enterprise/blob/main/docs/DOMAIN-MAP.md).

<!-- package-card:overview:end -->

## The idea in thirty seconds

Ask the compiled app what an action accepts, check an input against it and
see who may run it. None of these calls run the action.

```elixir
AshAgentTools.describe_action(MyApp.Post, :create)

report = AshAgentTools.validate_input(MyApp.Post, :create, %{"title" => "Hi", "score" => "7"})
report.valid?                             #=> true
report.normalized_inputs["score"]         #=> 7

AshAgentTools.explain_forbidden(MyApp.Post, :create)  # which policies could deny
AshAgentTools.can(MyApp.Post, :approve, %{resource: MyApp.User, id: actor_id})
#=> %{allowed: false, verdict: :forbidden, per_policy: [...], responsible: ...}
```

The same from a shell, as pure JSON on stdout:

```sh
mix ash_agent.describe MyApp.Post create
mix ash_agent.validate MyApp.Post create '{"title": "Hi"}'
```

## Ways in

- **Functions and Mix tasks.** Call `AshAgentTools` from `iex`, Livebook or
  an eval tool in a running node, or run `mix ash_agent.*`.
- **An MCP daemon.** `mix ash_agent.serve` serves the tools on loopback. It
  compiles your project and never starts it.
- **ash_ai's MCP router.** With the optional `ash_ai` dependency, nine of
  the tools are served from your running app in dev.

The introspection tools only read. Some others write: `mix ash_agent.edit`
changes source files when given `--write`, `mix ash_agent.domain_map` and
`mix ash_agent.package_card` rewrite marked regions of Markdown, and
`AshAgentTools.Kit` holds edit and shell functions for a host to wrap.

## Installation

Not on Hex. The Hex package named `ash_agent_tools` is a different,
unrelated project. Install from GitHub:

```elixir
def deps do
  [
    {:ash_agent_tools, github: "lukegalea/ash_agent_tools", only: :dev, runtime: false}
  ]
end
```

It needs Elixir 1.20 or later. It does not need a database.

It requires `ash`, `jason`, `telemetry`, `sourceror` and `ash_induction`.
**`ash_induction` is source-available, not open source**, see
[Licence](#licence). It is pinned by commit, so a host that also depends on
`ash_induction` itself has to add `override: true` to its own entry.

The daemon needs `plug` and `bandit` in your app; `file_system` adds hot
reload. Every concept integration below is optional: add the dependency and
its tools work. Without it they answer with the dependency to add.

If you use `mix usage_rules.sync`, add `:ash_agent_tools` to the list to get
the agent rules in your `AGENTS.md`.

## Works with

<!-- package-card:works-with:start -->

| With | You get | How it arrives | Where they join |
|---|---|---|---|
| `ash_induction` | Search for better Iron Law detectors against a corpus of recorded cases. | required dependency | [code](lib/ash_agent_tools/laws/induction_space.ex) |
| `ash_rules` | Agents list your rule sets and try facts against them without writing anything. | optional dependency | [code](lib/ash_agent_tools/rules.ex) |
| `ash_state_machine` | Agents read a resource's states and transitions, with Mermaid diagrams. | optional dependency | [code](lib/ash_agent_tools/transitions.ex) |
| `ash_bpmn` | Agents read process definitions, their graphs and what is in flight, without moving anything. | optional dependency | [code](lib/ash_agent_tools/bpmn.ex) |
| `ash_decisions` | Agents list decisions and evaluate a published one without recording it, and the pre-flight gate runs on its tables. | optional dependency | [code](lib/ash_agent_tools/gate.ex) |
| `ash_journeys` | Agents see which journeys are proven and which ones a change touches. | optional dependency | [code](lib/ash_agent_tools/journeys.ex) |
| `ash_a2ui` | Screens and their row actions appear in the semantic manifest, so a change can be traced to a screen. | optional dependency | [code](lib/ash_agent_tools/semantic_manifest.ex) |
| `ash_judgments` | Recorded judgments about code read as stale once the code they saw has changed. | optional dependency | [code](lib/ash_agent_tools/code_subjects/digest.ex) |
| `ash_ai` | Nine of the tools on ash_ai's MCP router inside your app, in dev. | optional dependency | [code](lib/ash_agent_tools/ash_ai.ex) |

<!-- package-card:works-with:end -->

## What it adds

<!-- package-card:surfaces:start -->

| Surface | Kind |
|---|---|
| [`AshAgentTools`](lib/ash_agent_tools.ex) | functions: describe, validate, can, search, context |
| [`mix ash_agent.*`](lib/mix/tasks/ash_agent.describe.ex) | Mix tasks with JSON output |
| [`mix ash_agent.serve`](lib/ash_agent_tools/mcp/cards.ex) | MCP daemon on loopback |
| [`AshAgentTools.AshAi`](lib/ash_agent_tools/ash_ai.ex) | ash_ai tool domain |
| [`AshAgentTools.Edit`](lib/ash_agent_tools/edit.ex) | edits to DSL blocks, dry run by default |
| [`AshAgentTools.Laws`](lib/ash_agent_tools/laws.ex) | judge for the Iron Laws and your own |
| [`AshAgentTools.Gate`](lib/ash_agent_tools/gate.ex) | pre-flight check of an agent's tool call |
| [`AshAgentTools.CodeSubjects`](lib/ash_agent_tools/code_subjects.ex) | code as addressable subjects for judged questions |
| [`mix ash_agent.domain_map`, `mix ash_agent.adr`](lib/mix/tasks/ash_agent.domain_map.ex) | domain map and decision register |
| [`mix ash_agent.package_card`](lib/mix/tasks/ash_agent.package_card.ex) | renders a package's README regions |
| [`AshAgentTools.Kit`](lib/ash_agent_tools/kit.ex) | workspace read, search, edit and shell functions |

<!-- package-card:surfaces:end -->

## See it working

<!-- package-card:journeys:start -->

A worked example that CI runs: [`test/ash_agent_tools_test.exs`](test/ash_agent_tools_test.exs).

<!-- package-card:journeys:end -->

## What it does not do

<!-- package-card:limits:start -->

- It requires `ash_induction`, which is source-available, not open source. Organisations need a written licence to use it.
- It sees only loaded modules. The daemon and the tasks compile your project but do not start it.
- Validation checks inputs only. Authorization, uniqueness and actor-dependent validations surface when the action runs.
- `can` answers `:maybe` where a check would need a database query. It reads the actor record, and the target record for an update or destroy, without authorization.
- The daemon has no authentication. It listens on loopback only.
- The pre-flight gate is a guardrail, not a security boundary, and needs `ash_decisions`.

<!-- package-card:limits:end -->

## Guides

- [Tools reference](docs/guides/tools-reference.md): every function, task and daemon tool, and the finer limits.
- [Using it with ash_ai](docs/guides/ash-ai.md): mounting the tools on ash_ai's MCP router.
- [Pre-flight gate](docs/guides/pre-flight-gate.md): checking an agent's tool call against decision tables.
- [Usage rules](usage-rules.md) and the [iron laws](usage-rules/iron-laws.md): what agents read.
- [Changelog](CHANGELOG.md).

## Contributing

Conventional Commits, with REUSE/SPDX headers on source files. Run
`bin/install-hooks` once per clone. Agents read [AGENTS.md](AGENTS.md) first.
[Developing this package](docs/guides/development.md) covers the toolchain
and the checks.

## Licence

MIT, see [LICENSES/MIT.txt](LICENSES/MIT.txt).

The required dependency `ash_induction` has its own
[Individual Use Licence](https://github.com/lukegalea/ash_induction/blob/main/LICENSES/LicenseRef-Individual-Use-1.0.txt),
which is source-available and not open source. Individuals may use it for
personal study, evaluation, education or research, not in production.
Organisations may read it but need a written licence to use it. The licence
says that depending on it counts as using it, so these terms apply when you
install this package. The optional `ash_judgments` dependency is under the
same licence.
