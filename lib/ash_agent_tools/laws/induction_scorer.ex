# SPDX-FileCopyrightText: 2026 ash_agent_tools contributors <https://github.com/lukegalea/ash_agent_tools>
#
# SPDX-License-Identifier: MIT

defmodule AshAgentTools.Laws.Induction.Scorer do
  @moduledoc """
  Per-case cost for the law-detector Space (`AshInduction.Scorer`): a
  prediction is a boolean — the pattern matched the recorded line or it
  did not — and the expectation comes from the case's recorded outcome.

  0 exact, 1.0 wrong: a false hit (a `:miss` line matched) and a false miss
  (a `:hit`/`:baselined` line unmatched) cost the same, because the pass
  bar needs both — precision on what is matched, and no true violation
  left behind.
  """

  @behaviour AshInduction.Scorer

  @impl true
  def score_case(matched, case_item, _context) when is_boolean(matched) do
    case case_item.outcome do
      o when o in [:hit, :baselined] -> if matched, do: 0.0, else: 1.0
      :miss -> if matched, do: 1.0, else: 0.0
    end
  end

  @impl true
  def score_case({:error, _}, _case_item, _context), do: 2.0
end
