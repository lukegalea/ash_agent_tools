# SPDX-FileCopyrightText: 2026 ash_agent_tools contributors <https://github.com/lukegalea/ash_agent_tools>
#
# SPDX-License-Identifier: MIT

defmodule AshAgentTools.JourneyImpact do
  @moduledoc """
  The journeys a change touches, from two semantic manifests
  (`AshAgentTools.SemanticManifest`) of the application, before and after it.

  The two documents are diffed by symbol id (`AshAgentTools.Diff`). A journey
  is touched when its own symbol was added, removed or changed (its
  declaration, its locales, the surfaces it walks), or when a symbol it
  references was: a surface it opens, lands on or acts on; a row action drawn
  on a table it shows; a row action it takes, with the action and resource
  that run it; or a policy of that resource. A surface's own references count
  too: a journey that walks a surface is touched by a change to a read action
  whose records the surface's tables show.

  Each touched journey names every reason, one per changed symbol: how it
  changed, and the shortest chain of references that ties it to the journey.
  The references are read from both manifests, so a reference a change
  removes still ties.

  Both documents must be semantic manifests this tool can read: an unknown or
  unreadable one raises `ArgumentError`, and is never read as "no journey
  touched".
  """

  alias AshAgentTools.Diff

  @doc """
  The journeys a change from the `old` manifest to the `new` one touches.
  Each is a path to a manifest file, or a manifest document (as
  `AshAgentTools.SemanticManifest.build/1` returns it, reported as `nil`
  file).

  Returns `%{old_file:, new_file:, summary:, journeys:}`. `summary` is the
  diff's counts; `journeys` lists each touched journey, sorted by symbol id,
  as `%{id:, symbol:, reasons:}`, each reason `%{symbol:, kind:, change:,
  via:}` (`change` is `"added"`, `"removed"` or `"changed"`; `via` lists the
  symbols between the journey and the changed one, nearest the journey
  first). A change no journey references gives `journeys: []`.
  """
  @spec touched(String.t() | map(), String.t() | map()) :: map()
  def touched(old, new) do
    {old_path, old} = load!(old)
    {new_path, new} = load!(new)
    diff = Diff.diff_symbols(old, new)

    changes =
      Map.new(
        Enum.map(diff.added, &{&1.id, {"added", &1.kind}}) ++
          Enum.map(diff.removed, &{&1.id, {"removed", &1.kind}}) ++
          Enum.map(diff.changed, &{&1.id, {"changed", &1.kind}})
      )

    symbols = Map.merge(old, new)

    journeys =
      for {id, %{"kind" => "journey"} = journey} <- Enum.sort(symbols),
          reasons = reasons(id, old, new, changes),
          reasons != [] do
        %{id: journey["name"], symbol: id, reasons: reasons}
      end

    %{old_file: old_path, new_file: new_path, summary: diff.summary, journeys: journeys}
  end

  defp load!(path) when is_binary(path), do: {path, Diff.load_symbols!(path)}
  defp load!(%{} = document), do: {nil, Diff.symbols!(document, "the built manifest")}

  defp reasons(journey, old, new, changes) do
    # Each reference path from the journey: [ref] for a direct one, [surface,
    # ref] for one of a surface's own references.
    paths =
      for direct <- references(journey, old, new),
          path <- [[direct] | for(ref <- surface_references(direct, old, new), do: [direct, ref])],
          uniq: true,
          do: path

    own = if change = changes[journey], do: [reason(journey, change, [])], else: []

    # One reason per changed symbol, by the shortest chain that reaches it.
    through =
      for(
        path <- paths,
        changed <- [List.last(path) | owned(List.last(path), changes)],
        change = changes[changed],
        changed != journey,
        do: reason(changed, change, Enum.drop(path, -1) ++ via(changed, List.last(path)))
      )
      |> Enum.group_by(& &1.symbol)
      |> Enum.map(fn {_symbol, reasons} -> Enum.min_by(reasons, &{length(&1.via), &1.via}) end)
      |> Enum.sort_by(& &1.symbol)

    own ++ through
  end

  defp surface_references(id, old, new) do
    if Enum.any?([old[id], new[id]], &match?(%{"kind" => "a2ui_surface"}, &1)),
      do: references(id, old, new),
      else: []
  end

  defp references(id, old, new) do
    for(%{"references" => refs} <- [old[id], new[id]], ref <- refs, do: ref) |> Enum.uniq()
  end

  # A resource reference also ties the resource's policies: they decide who may
  # run the action the journey takes.
  defp owned("ash:v0:" <> rest, changes) do
    case String.split(rest, "#", parts: 2) do
      [module, "resource"] ->
        prefix = "ash:v0:#{module}#policies/"
        for {id, _change} <- changes, String.starts_with?(id, prefix), do: id

      _other ->
        []
    end
  end

  defp owned(_ref, _changes), do: []

  defp via(changed, changed), do: []
  defp via(_changed, owner), do: [owner]

  defp reason(symbol, {change, kind}, via),
    do: %{symbol: symbol, kind: kind, change: change, via: via}
end
