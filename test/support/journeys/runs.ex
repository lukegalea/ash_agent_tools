# SPDX-FileCopyrightText: 2026 ash_agent_tools contributors <https://github.com/lukegalea/ash_agent_tools>
#
# SPDX-License-Identifier: MIT

defmodule AshAgentTools.Test.Journeys.Runs do
  @moduledoc """
  Approves a passing, fully measured run of a test journey the way a runner
  and `mix ash_journeys.approve` would: a run manifest under the project root,
  then `AshJourneys.Approval.approve/4` into the lock, through a CI lookup that
  finds the run's journeys job passed on its first attempt.
  """

  alias AshJourneys.{Approval, CiJob, L10n, Lock, Manifest, Run}
  alias AshJourneys.Manifest.Step

  @commit "0123456789abcdef0123456789abcdef01234567"

  def commit, do: @commit

  @doc "A fresh project root, removed when the test exits."
  def root(context) do
    root =
      Path.join(
        System.tmp_dir!(),
        "ash_agent_tools_journeys_#{:erlang.phash2(context.test)}_#{System.unique_integer([:positive])}"
      )

    File.rm_rf!(root)
    File.mkdir_p!(root)
    ExUnit.Callbacks.on_exit(fn -> File.rm_rf!(root) end)
    root
  end

  @doc "Approves run `run_id` of `journey` in `locale` under `root`; returns the lock."
  def approve!(root, journey, locale, run_id \\ "ci-1") do
    {:ok, declared} = Lock.declared()
    %{ir: ir, hash: hash} = declared[journey]
    {:ok, texts} = L10n.texts(declared[journey], locale)

    steps =
      ir["steps"]
      |> Enum.with_index()
      |> Enum.map(fn {step, index} ->
        traced? = Enum.any?(step["body"], &(&1["type"] == "expect" and &1["trace"] != []))

        %Step{
          name: step["name"],
          actor: step["as"],
          label: "#{index + 1}. #{step["name"]}",
          status: :passed,
          attempts: 1,
          cursor: %{from: index * 3, to: index * 3 + 3},
          correlation_id: if(traced?, do: "corr-#{index}"),
          span_ids: if(traced?, do: ["span-#{index}"], else: []),
          figures: []
        }
      end)

    %Manifest{
      run_id: run_id,
      commit: @commit,
      journey: journey,
      version: ir["version"],
      declaration_hash: hash,
      locale: locale,
      environment: :test,
      browser: %{name: "chromium", version: "141.0.7390.37", executable: "/opt/chromium/chrome"},
      framing: %{"viewport" => %{"width" => 1280, "height" => 800}},
      texts: texts,
      status: :passed,
      steps: steps
    }
    |> Manifest.write!(Run.candidate_dir(root, run_id, journey, locale))

    {:ok, _} = Approval.approve(root, run_id, declared, ci: &ci/2)
    {:ok, lock} = Lock.read(root)
    lock
  end

  # A CI lookup whose journeys job concluded `success` on its first attempt.
  defp ci(run_id, _commit) do
    {:ok,
     %CiJob{
       run_id: run_id,
       job: "Journeys",
       job_id: 7,
       conclusion: "success",
       attempt: 1,
       tree: "fedcba9876543210fedcba9876543210fedcba98"
     }}
  end
end
