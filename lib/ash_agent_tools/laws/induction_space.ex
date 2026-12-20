# SPDX-FileCopyrightText: 2026 ash_agent_tools contributors <https://github.com/lukegalea/ash_agent_tools>
#
# SPDX-License-Identifier: MIT

defmodule AshAgentTools.Laws.Induction.Space do
  @moduledoc """
  The Space over line-detector candidates for a law (`AshInduction.Space`,
  the synthesis plan's S3). A candidate is a detector spec — kind, tier,
  a regex source and optional path globs — data, never code: `Regex.compile`
  is the sandbox, and `evaluate/3` runs the compiled pattern against the
  recorded corpus lines and nothing else. Mining never touches the live
  tree; the corpus is the whole world (the phase's kill criterion).

  Expectation per case, matching a host outcome row that records `outcome`:

  * `:hit` or `:baselined` — a true violation; the detector SHOULD match.
  * `:miss` — a look-alike line; the detector must NOT match.

  Complexity stays subdominant to error (a detector costs a tenth of a
  wrong line), so a more general pattern that keeps precision wins over a
  pile of literals, and pattern length still breaks ties toward the
  smaller description — the paper's λc ≪ error.
  """

  @behaviour AshInduction.Space

  @tiers [:definite, :likely, :review]

  @impl true
  def root(%{seed_detector: seed}), do: seed

  def root(%{law_id: law_id}) when is_binary(law_id) do
    # No seed law: a never-matching but valid root, so the search starts
    # from a defined point and the proposers build from recorded lines.
    %{law_id: law_id, kind: :line, tier: :likely, pattern: "\\A\\z", paths: []}
  end

  @impl true
  def canonical_key(candidate) do
    "sha256:" <>
      Base.encode16(
        :crypto.hash(:sha256, :erlang.term_to_binary(Enum.sort(Map.to_list(candidate)))),
        case: :lower
      )
  end

  @impl true
  def valid?(candidate, _context) do
    is_struct(candidate[:pattern], Regex) or valid_source?(candidate[:pattern])
  end

  @impl true
  def evaluate(candidate, case_item, _context) do
    case compile(candidate[:pattern]) do
      {:ok, regex} -> {:ok, Regex.match?(regex, case_item.line_text)}
      _ -> {:error, :pattern_does_not_compile}
    end
  end

  @impl true
  def complexity(candidate, _context) do
    # Subdominant to error: one byte of pattern ≈ 1/100 of a wrong line,
    # plus a small constant per path glob.
    0.1 + byte_size(candidate[:pattern]) * 0.01 + length(candidate[:paths] || []) * 0.1
  end

  @doc """
  Compiles a candidate's pattern source. A candidate whose source does not
  compile is invalid, so the search refuses it before spending an
  evaluation.
  """
  def compile(%Regex{} = regex), do: {:ok, regex}

  def compile(source) when is_binary(source) do
    Regex.compile(source)
  end

  def compile(_other), do: {:error, :not_a_pattern}

  defp valid_source?(source) when is_binary(source) do
    match?({:ok, _}, Regex.compile(source))
  end

  defp valid_source?(_), do: false

  @doc "The tiers a detector candidate may carry."
  def tiers, do: @tiers
end
