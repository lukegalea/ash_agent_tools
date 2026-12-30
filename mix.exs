# SPDX-FileCopyrightText: 2026 ash_agent_tools contributors <https://github.com/lukegalea/ash_agent_tools>
#
# SPDX-License-Identifier: MIT

defmodule AshAgentTools.MixProject do
  use Mix.Project

  @version "0.1.0"
  @description """
  Lets a coding agent ask a compiled Ash app what its actions accept, check an
  input and see who may run it, without starting the application. Also checks
  code against the Iron Laws and edits DSL blocks.
  """

  def project do
    [
      app: :ash_agent_tools,
      version: @version,
      description: @description,
      elixir: "~> 1.20",
      start_permanent: Mix.env() == :prod,
      elixirc_paths: elixirc_paths(Mix.env()),
      deps: deps(),

      # The domain-map tests define `signals_in` listeners in test/support,
      # compiled after the app: consolidation would hide them from the graph
      # the renderer reads.
      ash: [consolidate_signals: Mix.env() != :test],
      package: package(),
      source_url: "https://github.com/lukegalea/ash_agent_tools",
      docs: docs(),

      # The mix tasks in this package call into the Mix module, so the PLT
      # must include it (it is not part of the default PLT core). The ignore
      # file documents the deliberate defensive clause Dialyzer flags.
      dialyzer: [
        plt_add_apps: [:mix],
        ignore_warnings: "dialyzer.ignore-warnings.exs"
      ]
    ]
  end

  # No supervision tree: every function in this package is a pure, read-only
  # introspection call over already-loaded Ash modules.
  def application do
    [
      extra_applications: [:logger]
    ]
  end

  # Compile the test support resources (a minimal domain + resources used by
  # the doctests and tests).
  defp elixirc_paths(:test), do: ["lib", "test/support"]
  defp elixirc_paths(_), do: ["lib"]

  defp deps do
    [
      # The static checks behind test/serial_files_guard_test.exs. ash_agent
      # (an optional dep) declares scoped_env unconditionally, so an
      # `only: :test` restriction here cannot stand: a dep's spec must be
      # coherent across the graph. runtime: false keeps it out of releases.
      {:scoped_env, github: "lukegalea/scoped_env", tag: "v0.2.0", runtime: false},
      {:ash, "~> 3.0"},
      {:jason, "~> 1.4"},

      # Kaizen tool-gap events (:telemetry is called directly, not just
      # transitively through ash).
      {:telemetry, "~> 1.2"},

      # The search kernel behind the laws induction Space
      # (`AshAgentTools.Laws.Induction`): detector candidates are data the
      # kernel evolves under seeded, budgeted search. Pure and
      # zero-dependency, so it adds nothing else to a consumer's graph.
      {:ash_induction,
       github: "lukegalea/ash_induction", ref: "0d3cda8e48742482b822b92fb335a7632fd77a25"},

      # Precise AST ranges for the semantic edit tools: editing a DSL block
      # means splicing exact source spans, and hand-rolled range math is
      # exactly the class of bug (Serena's "range-fidelity bugs") this
      # avoids. Sourceror is small, pure Elixir, and already in most Ash
      # projects' dependency graphs via igniter.
      {:sourceror, "~> 1.2"},

      # Pure-Elixir SAT solver for the test resources' policies
      # (`explain_forbidden/2`, `can/4`). Hosts using Ash.Policy.Authorizer
      # already ship their own solver (picosat_elixir is the usual pick), and
      # `can/4` evaluates policies with whichever one the host has.
      {:simple_sat, "~> 0.1", only: [:dev, :test]},

      # Optional BEAM runtime introspection backend for
      # `AshAgentTools.Runtime`. When the host application ships
      # observer_cli 2.0 (+ recon, its pinned dependency), the runtime tools
      # delegate to its heap-capped, JSON-safe snapshot worker; otherwise
      # they fall back to built-in Process/:ets/:supervisor walks. Optional
      # so hosts without it pay nothing.
      {:observer_cli, "~> 2.0", only: :dev, optional: true},
      {:recon, "2.5.6", only: :dev, optional: true},

      # Optional concept tooling. Hosts add the dep, the tools activate
      # (see AshAgentTools.Availability); without them the rules/transitions/
      # bpmn/decisions tools answer with a structured "add the dep" error and
      # the package stays useful. Both are gated behind `Code.ensure_loaded?/1`
      # conditional compilation (the Ecto-Jason pattern, as with the MCP
      # plug) so a host without either still compiles this package cleanly.
      #
      # ash_rules (compliance rules as data — fact schemas + dry evaluation),
      # ash_bpmn (BPMN process engine) and ash_decisions (DMN decisions) are
      # GitHub deps.
      {:ash_rules, github: "lukegalea/ash_rules", optional: true},
      # Pinned to the needs/fails commit until lukegalea/ash_agent merges it; drop the ref then.
      {:ash_agent,
       github: "lukegalea/ash_agent",
       ref: "2588211cc6b2e6c7ff5284cca834b8aa9923e121",
       optional: true},
      {:ash_state_machine, "~> 0.2.13", optional: true},
      {:ash_bpmn, github: "lukegalea/ash_bpmn", optional: true},
      {:ash_decisions, github: "lukegalea/ash_decisions", optional: true},

      # Optional judgment substrate for code subjects
      # (`AshAgentTools.CodeSubjects`): its canonical-JSON digest is the
      # one a recorded judgment's `state_digest` uses, so a code unit's
      # current digest and a fact's `subject_state_digest` are comparable
      # by construction. The tests also run `AshJudgments.Query` over its
      # temporal facts fragment. Without the dep, extraction and spans
      # still work and the digest functions raise the "add the dep" error.
      {:ash_judgments, github: "lukegalea/ash_judgments", optional: true},

      # Optional journeys tooling (`AshAgentTools.Journeys`): the declared
      # journeys, the run that proves each, and the journeys a change between
      # two semantic manifests touches. ash_a2ui is ash_journeys' own optional
      # dependency; declaring it here puts the A2UI surfaces (and the row
      # actions journeys name) into the semantic manifest and the tests.
      {:ash_journeys, github: "lukegalea/ash_journeys", optional: true},
      {:ash_a2ui, github: "lukegalea/ash_a2ui", optional: true},

      # Test workhorse: the ash_bpmn/ash_decisions resource macros are
      # AshPostgres by construction (`repo:` is a required option), so the
      # BPMN/decision tooling tests run against a real PostgreSQL through a
      # sandboxed TestRepo. The library code itself never touches it.
      # `optional:` (ash_bpmn requires it unconditionally, so it cannot be
      # test-only) keeps it out of consumers' dependency graphs.
      {:ash_postgres, "~> 2.13", optional: true},

      # Optional MCP-over-HTTP daemon (`mix ash_agent.serve`). All three are
      # `optional:` so hosts pay nothing unless they serve the daemon, and the
      # package keeps its MIT/no-hard-dep story. The serve task and supervisor
      # gate every use behind `Code.ensure_loaded?/1` with a pointed error
      # message when a piece is missing; `AshAgentTools.Mcp.Plug` is compiled
      # conditionally (Ecto's optional-Jason pattern) so a host without Plug
      # still compiles this package cleanly.
      {:plug, "~> 1.16", optional: true},

      # Optional ash_ai adapter (`AshAgentTools.AshAi`): the same read-only
      # tools as the daemon, served from ash_ai's MCP router inside a host
      # app in dev. Compiled only when ash_ai is loaded.
      {:ash_ai, "~> 1.1", optional: true},
      {:bandit, "~> 1.5", optional: true},

      # Extensions `AshAgentTools.Context.references_for/3` reads references
      # from when a host loads them. They are read through Spark's DSL state,
      # so the library never calls into either; the tests need real resources
      # declaring them, hence test-only.
      {:ash_graphql, "~> 1.12", only: :test},
      {:ash_strangler, github: "lukegalea/ash_strangler", only: :test},
      {:file_system, "~> 1.1", optional: true},

      # Dev hygiene: static analysis and type checking.
      {:credo, "~> 1.7", only: [:dev, :test], runtime: false},
      {:dialyxir, "~> 1.4", only: [:dev, :test], runtime: false},

      # Docs and dependency advisories, for CI's `mix docs` / `mix deps.audit`.
      {:ex_doc, "~> 0.34", only: :dev, runtime: false},
      {:mix_audit, ">= 0.0.0", only: [:dev, :test], runtime: false},

      # Writes the JUnit XML evidence that .sdlc/verification.yaml declares
      # (report.path: test/reports/junit/*.xml) on every `mix test` run.
      # Configured in config/test.exs, enabled in test/test_helper.exs, and
      # uploaded as a CI artifact by .github/workflows/elixir.yml.
      {:junit_formatter, "~> 3.4", only: :test}
    ]
  end

  defp package do
    [
      licenses: ["MIT"],
      links: %{
        "GitHub" => "https://github.com/lukegalea/ash_agent_tools",
        "Usage rules" => "https://github.com/lukegalea/ash_agent_tools/blob/HEAD/usage-rules.md"
      },
      files:
        ~w(lib priv/gate priv/hooks mix.exs README.md CHANGELOG.md LICENSE LICENSES usage-rules.md usage-rules .formatter.exs)
    ]
  end

  defp docs do
    [
      main: "readme",
      extras:
        [
          "README.md",
          "docs/guides/tools-reference.md",
          "docs/guides/ash-ai.md",
          "docs/guides/pre-flight-gate.md",
          "docs/guides/development.md",
          "CHANGELOG.md",
          "usage-rules.md",
          "usage-rules/iron-laws.md"
        ] ++ extra_docs()
    ]
  end

  # EXTRA_DOCS=AGENTS.md mix docs routes standalone agent docs (AGENTS.md,
  # usage rules output) through the extras pipeline so broken refs warn like
  # any other doc. The value is a single Path.wildcard glob; e.g.
  # EXTRA_DOCS='AGENTS.md' or EXTRA_DOCS='usage-rules/*.md' (avoid globs that
  # match files already in extras — ex_doc would see a duplicate entry). CI
  # may add warnings_as_errors: true.
  defp extra_docs do
    if glob = System.get_env("EXTRA_DOCS"), do: Path.wildcard(glob), else: []
  end
end
