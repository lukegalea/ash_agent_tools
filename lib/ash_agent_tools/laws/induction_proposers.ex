# SPDX-FileCopyrightText: 2026 ash_agent_tools contributors <https://github.com/lukegalea/ash_agent_tools>
#
# SPDX-License-Identifier: MIT

defmodule AshAgentTools.Laws.Induction.Proposers do
  @moduledoc """
  The bounded, pure proposers for the law-detector Space
  (`AshInduction.Proposer`). Every draw sees recorded corpus lines only —
  never the live tree (the phase's kill criterion).

  Three moves:

  * `:literal` — a recorded `:hit`/`:baselined` line, regex-escaped whole.
    Matches exactly that line: the tightest evidence a candidate can carry.
  * `:generalize` — a recorded line with ONE whitespace-separated token
    replaced by `.*` and the rest escaped: one step wider than the literal,
    still bounded by the line's own shape.
  * `:merge` — the two parent detectors become one alternation. The
    compression move: two candidates' canonical keys collapse into one, so
    the corpus needs fewer detectors — accepted only when the held-out
    error does not rise, which the scorer and the search enforce.

  Tier and paths come from a parent when there is one, else the law's
  defaults from context. Parents arrive as `AshInduction.CandidateResult`
  wrappers; the moves want the plain detector maps inside them.
  """

  @behaviour AshInduction.Proposer

  alias AshAgentTools.Laws.Induction.Space

  @impl true
  def name, do: :law_patterns

  @impl true
  def propose([], _cases, _context, rng), do: {[], rng}

  def propose(parents, cases, context, rng) do
    limit = context[:proposals_per_generation] || 12
    models = unwrap(parents)
    law_id = context[:law_id] || default_law_id(models, cases)

    Enum.map_reduce(1..limit, rng, fn _i, rng ->
      {kind, rng} = draw([:literal, :generalize, :merge, :merge, :generalize], rng)
      draw_candidate(kind, models, cases, law_id, context, rng)
    end)
    |> then(fn {candidates, rng} -> {Enum.reject(candidates, &is_nil/1), rng} end)
  end

  defp draw_candidate(:merge, models, _cases, _law_id, _context, rng), do: merge(models, rng)

  defp draw_candidate(kind, models, cases, law_id, context, rng),
    do: from_line(kind, cases, law_id, models, context, rng)

  # The search hands back CandidateResult wrappers; the moves want the
  # plain detector maps (structs do not support Access).
  defp unwrap(parents) do
    parents
    |> Enum.map(fn
      %{candidate: %{pattern: _} = detector} -> detector
      %{pattern: _} = detector -> detector
      _ -> nil
    end)
    |> Enum.reject(&is_nil/1)
  end

  # A recorded true-violation line, escaped or generalized by one token.
  defp from_line(kind, cases, law_id, models, context, rng) do
    positives = Enum.filter(cases, &(&1.outcome in [:hit, :baselined]))

    if positives == [] do
      {nil, rng}
    else
      {case_item, rng} = draw(positives, rng)
      {source, rng} = source_for(kind, case_item.line_text, rng)
      {tier, paths} = defaults(models, context)
      candidate(law_id, tier, source, paths, rng)
    end
  end

  # The compression move: one alternation over two distinct parents.
  defp merge(models, rng)

  defp merge(models, rng) when length(models) < 2, do: {nil, rng}

  defp merge(models, rng) do
    {i, rng} = :rand.uniform_s(length(models), rng)
    {j, rng} = :rand.uniform_s(length(models), rng)

    if i == j do
      {nil, rng}
    else
      a = Enum.at(models, i - 1)
      b = Enum.at(models, j - 1)
      {pa, pb} = {pattern_of(a), pattern_of(b)}
      merge_candidates(a, b, pa, pb, rng)
    end
  end

  defp merge_candidates(_a, _b, pa, pb, rng) when pa == nil or pb == nil or pa == pb,
    do: {nil, rng}

  defp merge_candidates(a, b, pa, pb, rng) do
    candidate = %{
      law_id: a[:law_id] || b[:law_id],
      kind: :line,
      tier: max_tier(a[:tier], b[:tier]),
      pattern: "(?:#{pa}|#{pb})",
      paths: Enum.uniq((a[:paths] || []) ++ (b[:paths] || []))
    }

    if Space.valid?(candidate, %{}), do: {candidate, rng}, else: {nil, rng}
  end

  defp candidate(law_id, tier, source, paths, rng) do
    spec = %{law_id: law_id, kind: :line, tier: tier, pattern: source, paths: paths}

    if Space.valid?(spec, %{}) do
      {spec, rng}
    else
      {nil, rng}
    end
  end

  defp source_for(:literal, text, rng) do
    {"\\A" <> Regex.escape(String.trim(text)), rng}
  end

  defp source_for(:generalize, text, rng) do
    tokens = String.split(String.trim(text), ~r/\s+/, trim: true)
    generalize(tokens, rng)
  end

  defp generalize(tokens, rng) when length(tokens) < 2,
    do: {"\\A" <> Regex.escape(Enum.join(tokens, " ")), rng}

  defp generalize(tokens, rng) do
    {n, rng} = :rand.uniform_s(length(tokens), rng)

    source =
      tokens
      |> Enum.with_index(1)
      |> Enum.map_join("\\s+", fn {token, k} ->
        if k == n, do: ".*", else: Regex.escape(token)
      end)

    {"\\A" <> source, rng}
  end

  defp draw(list, rng) do
    {n, rng} = :rand.uniform_s(length(list), rng)
    {Enum.at(list, n - 1), rng}
  end

  defp pattern_of(%{pattern: p}) when is_binary(p), do: p
  defp pattern_of(_), do: nil

  defp defaults([], context), do: {context[:tier] || :likely, context[:paths] || []}

  defp defaults(models, _context) do
    first = Enum.find(models, &is_map/1)
    {first[:tier] || :likely, first[:paths] || []}
  end

  defp max_tier(a, b) do
    order = [:definite, :likely, :review]

    if Enum.find_index(order, &(&1 == a)) <= Enum.find_index(order, &(&1 == b)) do
      a
    else
      b
    end
  end

  defp default_law_id(models, cases) do
    Enum.find_value(models, fn model -> model[:law_id] end) ||
      Enum.find_value(cases, fn case_item -> case_item[:law_id] end) ||
      "unknown-law"
  end
end
