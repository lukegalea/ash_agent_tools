# SPDX-FileCopyrightText: 2026 ash_agent_tools contributors <https://github.com/lukegalea/ash_agent_tools>
#
# SPDX-License-Identifier: MIT

defmodule AshAgentTools.Laws.InductionTest do
  @moduledoc """
  The law-detector Space, extracted from the host that first mined one
  (the Ash Synthesis plan's S3): detector candidates are regex data over
  the recorded hit/miss ledger, and a planted law is recovered through
  bounded, seeded search with held-out precision the scorer never sees.
  """

  use ExUnit.Case, async: true

  alias AshAgentTools.Laws.Induction.{Proposers, Scorer, Space}
  alias AshInduction.Search

  @law "99"

  defp seed_cases do
    # The case shape a host's corpus builds: recorded ledger rows as plain
    # maps — the line text, the expectation, and the split keys.
    [
      %{line_text: "TODO: fix the leak", outcome: :hit, file: "lib/a.ex", law_id: @law},
      %{line_text: "TODO: fix the other leak", outcome: :hit, file: "lib/a.ex", law_id: @law},
      %{line_text: "defmodule Clean do\nend", outcome: :miss, file: "lib/b.ex", law_id: @law}
    ]
  end

  test "validates only patterns that compile" do
    assert Space.valid?(%{pattern: "\\ATODO"}, %{})
    assert Space.valid?(%{pattern: ~r/TODO/}, %{})
    assert Space.valid?(%{pattern: "(unclosed"}, %{}) == false
    assert Space.valid?(%{pattern: 42}, %{}) == false
  end

  test "evaluate matches the compiled pattern against the recorded line" do
    candidate = %{law_id: @law, kind: :line, tier: :likely, pattern: "\\ATODO", paths: []}
    assert Space.evaluate(candidate, %{line_text: "TODO: fix"}, %{}) == {:ok, true}
    assert Space.evaluate(candidate, %{line_text: "defmodule A"}, %{}) == {:ok, false}

    assert Space.evaluate(%{pattern: "(unclosed"}, %{line_text: "TODO"}, %{}) ==
             {:error, :pattern_does_not_compile}
  end

  test "complexity stays subdominant to error and grows with the pattern" do
    short = Space.complexity(%{pattern: "TODO", paths: []}, %{})
    long = Space.complexity(%{pattern: String.duplicate("a", 100), paths: []}, %{})
    assert short >= 0.1
    assert long > short
  end

  test "the scorer costs false hits and false misses the same" do
    assert Scorer.score_case(true, %{outcome: :hit}, %{}) == 0.0
    assert Scorer.score_case(false, %{outcome: :hit}, %{}) == 1.0
    assert Scorer.score_case(true, %{outcome: :miss}, %{}) == 1.0
    assert Scorer.score_case(false, %{outcome: :miss}, %{}) == 0.0
    assert Scorer.score_case({:error, :x}, %{outcome: :hit}, %{}) == 2.0
  end

  test "a planted law is recovered through bounded seeded search" do
    cases = seed_cases()
    context = %{law_id: @law, tier: :likely, paths: [], proposals_per_generation: 8}

    {:ok, result} =
      Search.run(Space, [Proposers], Scorer, cases,
        seed: 13,
        max_generations: 5,
        context: context
      )

    winner = Enum.find(result.candidates, &(&1.proposer != :root))
    assert winner != nil, "the search found no candidate better than the root"

    assert {:ok, true} = Space.evaluate(winner.candidate, %{line_text: "TODO: fix the leak"}, %{})
    assert {:ok, false} = Space.evaluate(winner.candidate, %{line_text: "defmodule Clean"}, %{})

    root = Enum.find(result.candidates, &(&1.proposer == :root))
    assert winner.total_score < root.total_score
  end

  test "the same seed produces the same walk" do
    cases = seed_cases()
    context = %{law_id: @law, tier: :likely, paths: []}

    runs =
      for _i <- 1..2 do
        {:ok, result} =
          Search.run(Space, [Proposers], Scorer, cases,
            seed: 13,
            max_generations: 3,
            context: context
          )

        {result.evaluations, result.stop_reason,
         Enum.map(result.candidates, &{&1.key, &1.total_score})}
      end

    assert hd(runs) == List.last(runs)
  end
end
