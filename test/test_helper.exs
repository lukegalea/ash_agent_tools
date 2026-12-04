# SPDX-FileCopyrightText: 2026 ash_agent_tools contributors <https://github.com/lukegalea/ash_agent_tools>
#
# SPDX-License-Identifier: MIT

# The introspection API is a pure function over *loaded* modules; make sure
# the test support modules are loaded before any doctest or test runs.
[
  AshAgentTools.Test.Domain,
  AshAgentTools.Test.InterfaceDomain,
  AshAgentTools.Test.Post,
  AshAgentTools.Test.Author,
  AshAgentTools.Test.Comment,
  AshAgentTools.Test.Guarded,
  AshAgentTools.Test.Injected,
  AshAgentTools.Test.ContextProbe,
  AshAgentTools.Test.ProbeDsl,
  AshAgentTools.Test.Probed,
  AshAgentTools.Test.User,
  AshAgentTools.Test.Machine,
  AshAgentTools.Test.RuleSets.KYC,
  # the BPMN/decision fixtures join the symbol index (search suggestions,
  # discovery counts) whether or not the database tests run
  AshAgentTools.Test.BpmnDomain,
  AshAgentTools.Test.Bpmn.Definition,
  AshAgentTools.Test.Bpmn.Instance,
  AshAgentTools.Test.Bpmn.Token,
  AshAgentTools.Test.Bpmn.HumanTask,
  AshAgentTools.Test.Bpmn.TaskCandidate,
  AshAgentTools.Test.Bpmn.ProcessEvent,
  AshAgentTools.Test.DecisionsDomain,
  AshAgentTools.Test.Decisions.Definition,
  AshAgentTools.Test.Decisions.Evaluation,
  # the code-subject host (a code-unit resource with a declared question,
  # and its facts table) joins the index the same way
  AshAgentTools.Test.CodeSubjectsDomain,
  AshAgentTools.Test.CodeUnit,
  AshAgentTools.Test.CodeFact,
  # the journeys fixtures: two A2UI surfaces (one with a form), a resource no
  # journey names, and the journeys over them
  AshAgentTools.Test.Journeys.Domain,
  AshAgentTools.Test.Journeys.Member,
  AshAgentTools.Test.Journeys.Team,
  AshAgentTools.Test.Journeys.Ledger,
  AshAgentTools.Test.Journeys.Offboarding,
  AshAgentTools.Test.Journeys.Teams,
  # the signal fixtures (the domain map's signal graph): loaded here, not
  # lazily by the first async test that names them, so discovery counts read
  # the same set on every call
  AshAgentTools.Test.Signals,
  AshAgentTools.Test.SignalDomain,
  AshAgentTools.Test.SignalSource,
  AshAgentTools.Test.SignalSinkDomain,
  AshAgentTools.Test.SignalSink
]
|> Enum.each(&Code.ensure_loaded!/1)

# The ETS-backed fixture resources create their tables lazily on first
# write, and two parallel tests racing on that first write can hit
# `:table_not_found`. Create them eagerly, once, before the fan-out.
AshAgentTools.Test.User
|> Ash.Changeset.for_create(:create, %{email: "seed@example.com"})
|> Ash.create!(authorize?: false)

# The daemon watcher tests drive a real `file_system` backend; environments
# where the port program cannot bootstrap or deliver events (bare containers
# without inotify) get them excluded instead of red.
watcher_works? =
  try do
    dir =
      Path.join(
        System.tmp_dir!(),
        "ash_agent_watcher_probe_#{System.unique_integer([:positive])}"
      )

    File.mkdir_p!(dir)

    {:ok, backend} = FileSystem.start_link(dirs: [dir])

    # start_link links the worker to this process: without the unlink, the
    # Process.exit below propagates its untrappable :killed down the link and
    # takes this evaluator — and the whole test run — with it. That only fires
    # on machines where inotifywait actually exists; where it doesn't, the
    # bootstrap fails into the rescue below and the watcher tests are simply
    # excluded, as intended.
    true = Process.unlink(backend)

    :ok = FileSystem.subscribe(backend)

    File.write!(Path.join(dir, "probe"), "x")

    received? =
      receive do
        {:file_event, _backend, {_path, _events}} -> true
      after
        2_000 -> false
      end

    Process.exit(backend, :kill)
    File.rm_rf!(dir)
    received?
  rescue
    _ -> false
  end

# The BPMN/decision tooling tests talk to a real PostgreSQL (the ash_bpmn/
# ash_decisions resource macros are AshPostgres by construction). The database
# is created and migrated here, once per test run, so a fresh clone needs no
# setup task; `SKIP_DB=1` excludes those tests (`:db` tag) for runs without a
# database. Migrations run outside the sandbox (:auto), and the pool is
# switched to manual ownership afterwards.
db_tests? =
  if Application.get_env(:ash_agent_tools, :db_tests_enabled?, true) do
    {:ok, _} = AshAgentTools.TestRepo.start_link()

    Ecto.Adapters.SQL.Sandbox.mode(AshAgentTools.TestRepo, :auto)

    case AshAgentTools.TestRepo.__adapter__().storage_up(AshAgentTools.TestRepo.config()) do
      :ok -> :ok
      {:error, :already_up} -> :ok
    end

    Ecto.Migrator.run(AshAgentTools.TestRepo, "priv/test_repo/migrations", :up, all: true)

    Ecto.Adapters.SQL.Sandbox.mode(AshAgentTools.TestRepo, :manual)

    # The decision engine parses every FEEL expression in a task with a 250ms
    # wall-clock bound (`AshDecisions.Config.feel_timeout_ms/0`) and caches
    # each successful parse in :persistent_term. The first decision test to
    # publish the fixture paid for module loading and the first parses
    # inside that bound, competing with the async suite. When it overran,
    # the draft stored "expression did not finish within 250ms" as a compile
    # error, publish! refused it, and whichever decision test was first
    # failed, so the failure followed the seed (AST-150).
    #
    # Run the fixture through the real path once, before the fan-out:
    # compile, verify, evaluate. That loads every module the path needs,
    # whichever app owns it, and caches the fixture's expressions, so the
    # tests do not depend on wall-clock time. The bound is raised only for
    # this warm-up and restored before any test runs.
    feel_timeout = Application.fetch_env(:ash_decisions, :feel_timeout_ms)
    Application.put_env(:ash_decisions, :feel_timeout_ms, 10_000)

    try do
      dmn = File.read!("test/fixtures/surcharge.dmn")
      graph = AshDecisions.Compiler.compile!(dmn)
      AshDecisions.Verifier.verify(graph)

      {:ok, _} =
        AshAgentTools.Test.Decisions.Definition
        |> struct(key: "warm-up", version: 0, xml: dmn, graph: graph)
        |> AshDecisions.Evaluator.evaluate(%{"region" => "domestic"},
          record: false,
          timeout: 10_000
        )
    after
      case feel_timeout do
        {:ok, ms} -> Application.put_env(:ash_decisions, :feel_timeout_ms, ms)
        :error -> Application.delete_env(:ash_decisions, :feel_timeout_ms)
      end
    end

    true
  else
    false
  end

# JUnitFormatter writes the JUnit XML evidence that .sdlc/verification.yaml
# declares (test/reports/junit/*.xml, configured in config/test.exs);
# CLIFormatter keeps the usual console output.
ExUnit.start(formatters: [ExUnit.CLIFormatter, JUnitFormatter])

# Same watcher semantics as before; `:db` excludes the BPMN/decision tests
# under SKIP_DB.
ExUnit.configure(exclude: [watcher: not watcher_works?] ++ if(db_tests?, do: [], else: [:db]))

unless db_tests? do
  IO.puts("note: SKIP_DB — excluding the BPMN/decision tooling tests (:db tag)")
end

unless watcher_works? do
  IO.puts("note: file_system backend unavailable — excluding @tag :watcher tests")
end
