# SPDX-FileCopyrightText: 2026 ash_agent_tools contributors <https://github.com/lukegalea/ash_agent_tools>
#
# SPDX-License-Identifier: MIT

defmodule AshAgentTools.PackageCard do
  @moduledoc """
  The package card's pure half: what a package is, what it works with and what
  it shows, kept once in `package_card.json` and rendered into marked regions
  of the package's README. `mix ash_agent.package_card` is the I/O shell.

  Each fact has one owner, and the card holds only the facts nothing else owns:

    * the purpose is the `description` in `mix.exs`, and so is never in the
      card. A repository with no `mix.exs` states `"purpose"` in the card.
    * how a package in `"works_with"` arrives (required, optional, tests only,
      or through the host) is read from the `deps` in `mix.exs`.
    * a journey is named by the page its declaration generates, never retold.

  Every path the card cites must exist, so a claim whose evidence was deleted
  or moved fails `--check` rather than staying in the README.

  `mix.exs` is parsed, never evaluated: reading another checkout's card runs
  none of its code.
  """

  @region_regex ~r/<!-- package-card:([a-z-]+):start -->.*?<!-- package-card:\1:end -->/s
  @regions ["overview", "works-with", "surfaces", "journeys", "limits"]

  @keys [
    "purpose",
    "status",
    "spectrum",
    "links",
    "works_with",
    "surfaces",
    "journeys",
    "figures",
    "example",
    "limits"
  ]

  @rungs %{
    "open" => "a person or an open-ended model",
    "judgment" => "a typed, calibrated judgment",
    "candidate" => "an induced candidate, waiting for a person",
    "declaration" => "a rule, a decision table or a constraint",
    "schema" => "a schema or a type",
    "substrate" => "underneath it: every rung uses this"
  }

  @stages ["experimental", "early", "stable"]

  @doc "The README regions a card renders, in reading order."
  @spec region_names() :: [String.t()]
  def region_names, do: @regions

  @doc """
  Reads and validates the card of the package at `root`. Returns the card with
  the facts `mix.exs` owns merged in: `"purpose"`, and `"arrives"` on each
  `"works_with"` entry. Raises `Mix.Error` naming the first problem.
  """
  @spec load!(Path.t()) :: map()
  def load!(root) do
    path = Path.join(root, "package_card.json")
    unless File.exists?(path), do: Mix.raise("#{path} does not exist.")

    card =
      case path |> File.read!() |> Jason.decode() do
        {:ok, card} when is_map(card) -> card
        {:ok, _} -> Mix.raise("#{path} must hold a JSON object.")
        {:error, error} -> Mix.raise("#{path} is not valid JSON: #{Exception.message(error)}")
      end

    project = project(root)
    validate!(card, root, project)

    card
    |> Map.put("purpose", (project && project.description) || card["purpose"])
    |> Map.update("works_with", [], fn entries ->
      Enum.map(entries, &Map.put(&1, "arrives", arrives(project, &1["package"])))
    end)
  end

  @doc "Renders every region of a loaded card, keyed by region name."
  @spec render(map()) :: %{String.t() => String.t()}
  def render(card) do
    %{
      "overview" => overview(card),
      "works-with" => works_with(card["works_with"]),
      "surfaces" => surfaces(card["surfaces"] || []),
      "journeys" => journeys(card),
      "limits" => Enum.map_join(card["limits"], "\n", &"- #{&1}")
    }
  end

  @doc """
  Rewrites the card's regions in README `text`. Raises when a region is
  missing or unknown, so a README cannot quietly drop one.
  """
  @spec rewrite(String.t(), %{String.t() => String.t()}) :: String.t()
  def rewrite(text, rendered) do
    found = @region_regex |> Regex.scan(text, capture: :all_but_first) |> List.flatten()

    case {@regions -- found, found -- @regions} do
      {[], []} ->
        :ok

      {[], extra} ->
        Mix.raise("The README repeats or invents regions: #{Enum.join(extra, ", ")}.")

      {missing, _} ->
        Mix.raise("The README is missing regions: #{Enum.join(missing, ", ")}.")
    end

    Regex.replace(@region_regex, text, fn _whole, name ->
      # GitHub needs a blank line between an HTML comment and a table.
      "<!-- package-card:#{name}:start -->\n\n#{Map.fetch!(rendered, name)}\n\n" <>
        "<!-- package-card:#{name}:end -->"
    end)
  end

  # -- mix.exs --------------------------------------------------------------

  # The project's description and dependencies as literals in the source, or nil
  # when there is no mix.exs. A description built from anything but literals,
  # `<>`, a module attribute or a zero-arity function reads as nil.
  defp project(root) do
    path = Path.join(root, "mix.exs")

    if File.exists?(path) do
      ast = path |> File.read!() |> Code.string_to_quoted!(file: path)
      {_, bindings} = Macro.prewalk(ast, %{attrs: %{}, defs: %{}, descriptions: []}, &collect/2)

      description = Enum.find_value(bindings.descriptions, &literal(&1, bindings))
      %{description: description && squish(description), deps: deps(ast)}
    end
  end

  defp collect({:@, _, [{name, _, [value]}]} = node, acc) when is_atom(name),
    do: {node, put_in(acc.attrs[name], value)}

  defp collect({kind, _, [{name, _, args}, [do: body]]} = node, acc)
       when kind in [:def, :defp] and args in [nil, []],
       do: {node, put_in(acc.defs[name], body)}

  defp collect({:description, value} = node, acc),
    do: {node, update_in(acc.descriptions, &(&1 ++ [value]))}

  defp collect(node, acc), do: {node, acc}

  defp literal(value, _bindings) when is_binary(value), do: value

  defp literal({:<>, _, [left, right]}, bindings) do
    with l when is_binary(l) <- literal(left, bindings),
         r when is_binary(r) <- literal(right, bindings),
         do: l <> r
  end

  defp literal({:@, _, [{name, _, args}]}, bindings) when args in [nil, []],
    do: literal(bindings.attrs[name], bindings)

  # A zero-arity function whose body is anything but a literal is not followed.
  defp literal({name, _, []}, bindings) when is_atom(name) do
    case bindings.defs[name] do
      body when is_binary(body) -> body
      _ -> nil
    end
  end

  defp literal(_other, _bindings), do: nil

  defp deps(ast) do
    {_, deps} =
      Macro.prewalk(ast, %{}, fn
        {:{}, _, [name, _requirement, opts]} = node, acc when is_atom(name) and is_list(opts) ->
          {node, Map.put_new(acc, Atom.to_string(name), opts)}

        {name, value} = node, acc when is_atom(name) and (is_binary(value) or is_list(value)) ->
          if dep?(value),
            do: {node, Map.put_new(acc, Atom.to_string(name), opts(value))},
            else: {node, acc}

        node, acc ->
          {node, acc}
      end)

    deps
  end

  defp dep?(value) when is_binary(value), do: value =~ ~r/^\s*(~>|==|>=|>|<|\d)/

  defp dep?(value),
    do:
      Keyword.keyword?(value) and Enum.any?([:github, :git, :path], &Keyword.has_key?(value, &1))

  defp opts(value) when is_list(value), do: value
  defp opts(_requirement), do: []

  defp arrives(nil, _package), do: "joined by the host, or by the other package"

  defp arrives(%{deps: deps}, package) do
    case deps do
      %{^package => opts} ->
        cond do
          opts[:optional] == true -> "optional dependency"
          opts[:only] != nil -> "development and tests"
          true -> "required dependency"
        end

      _ ->
        "joined by the host, or by the other package"
    end
  end

  # -- validation -----------------------------------------------------------

  defp validate!(card, root, project) do
    no_unknown!(card, @keys, "the card")
    purpose!(card, project)
    status!(map!(card["status"], "status"))
    spectrum!(map!(card["spectrum"], "spectrum"))
    links!(map!(card["links"], "links"))

    entries!(card, "works_with", ["package", "enables", "evidence"], root)
    entries!(card, "surfaces", ["name", "kind", "evidence"], root)
    entries!(card, "journeys", ["title", "page"], root)
    entries!(card, "figures", ["path", "alt"], root)

    limits!(card["limits"])
    shown!(card, root)
  end

  defp purpose!(card, nil),
    do: text!(card["purpose"], "\"purpose\" (there is no mix.exs to read it from)")

  defp purpose!(%{"purpose" => _}, _project),
    do: Mix.raise("The purpose is mix.exs's description; drop \"purpose\" from the card.")

  defp purpose!(_card, %{description: nil}),
    do: Mix.raise("mix.exs has no literal description. It is the package's purpose; add one.")

  defp purpose!(_card, _project), do: :ok

  defp status!(status) do
    no_unknown!(status, ["stage", "note"], "status")

    unless status["stage"] in @stages,
      do: Mix.raise("status.stage must be one of #{Enum.join(@stages, ", ")}.")

    text!(status["note"], "status.note")
  end

  defp spectrum!(spectrum) do
    no_unknown!(spectrum, ["rung", "note"], "spectrum")

    unless Map.has_key?(@rungs, spectrum["rung"]),
      do: Mix.raise("spectrum.rung must be one of #{@rungs |> Map.keys() |> Enum.join(", ")}.")

    text!(spectrum["note"], "spectrum.note")
  end

  defp links!(links) do
    no_unknown!(links, ["domain_map", "spectrum"], "links")
    Enum.each(["domain_map", "spectrum"], &text!(links[&1], "links.#{&1}"))
  end

  defp limits!([_ | _] = limits), do: Enum.each(limits, &text!(&1, "limits"))

  defp limits!(_limits),
    do: Mix.raise("The card needs \"limits\": say at least one thing the package does not do.")

  # Something a reader can see: a journey, a figure, or a file CI runs.
  defp shown!(%{"example" => example}, root), do: exists!(root, example, "example")

  defp shown!(card, _root) do
    if list(card, "journeys") == [] and list(card, "figures") == [],
      do: Mix.raise("With no journey or figure, the card needs an \"example\": a file CI runs.")
  end

  defp list(card, key), do: card[key] || []

  defp entries!(card, key, fields, root) do
    unless is_list(list(card, key)), do: Mix.raise("\"#{key}\" must be a list.")

    for entry <- list(card, key) do
      map!(entry, key)
      no_unknown!(entry, fields, key)
      Enum.each(fields, &text!(entry[&1], "#{key}.#{&1}"))

      for field <- ["evidence", "path"],
          path = entry[field],
          do: exists!(root, path, "#{key} #{inspect(entry["name"] || entry["package"] || path)}")
    end
  end

  defp exists!(root, path, where) do
    unless Path.type(path) == :relative and ".." not in Path.split(path) and
             File.exists?(Path.join(root, path)),
           do: Mix.raise("#{where} cites #{path}, which is not a file in the package.")
  end

  defp map!(value, _where) when is_map(value), do: value
  defp map!(_value, where), do: Mix.raise("#{where} must be an object.")

  defp text!(value, where) do
    unless is_binary(value) and String.trim(value) != "", do: Mix.raise("#{where} must be text.")
  end

  defp no_unknown!(map, known, where) do
    case Map.keys(map) -- known do
      [] ->
        :ok

      unknown ->
        Mix.raise("Unknown key(s) #{Enum.map_join(unknown, ", ", &inspect/1)} in #{where}.")
    end
  end

  # -- rendering ------------------------------------------------------------

  defp overview(card) do
    """
    #{card["purpose"]}

    - **Status:** #{card["status"]["stage"]}. #{card["status"]["note"]}
    - **On the [spectrum](#{card["links"]["spectrum"]}):** #{@rungs[card["spectrum"]["rung"]]}. #{card["spectrum"]["note"]}
    - **Where it fits:** [the domain map](#{card["links"]["domain_map"]}).\
    """
  end

  defp works_with([]), do: "It needs no other package in the family, and none builds on it yet."

  defp works_with(entries) do
    rows =
      Enum.map_join(entries, "\n", fn entry ->
        "| `#{entry["package"]}` | #{cell(entry["enables"])} | #{entry["arrives"]} | " <>
          "[code](#{entry["evidence"]}) |"
      end)

    "| With | You get | How it arrives | Where they join |\n|---|---|---|---|\n" <> rows
  end

  defp surfaces([]), do: "None: it adds no screen, task or DSL of its own."

  defp surfaces(entries) do
    rows =
      Enum.map_join(entries, "\n", fn entry ->
        "| [#{cell(entry["name"])}](#{entry["evidence"]}) | #{cell(entry["kind"])} |"
      end)

    "| Surface | Kind |\n|---|---|\n" <> rows
  end

  defp journeys(card) do
    links = Enum.map(list(card, "journeys"), &"- [#{&1["title"]}](#{&1["page"]})")
    figures = Enum.map(list(card, "figures"), &"![#{&1["alt"]}](#{&1["path"]})")

    example =
      if card["example"],
        do: ["A worked example that CI runs: [`#{card["example"]}`](#{card["example"]})."],
        else: []

    [Enum.join(links, "\n") | figures ++ example]
    |> Enum.reject(&(&1 == ""))
    |> Enum.join("\n\n")
  end

  defp cell(text), do: String.replace(text, "|", "\\|")
  defp squish(text), do: text |> String.split() |> Enum.join(" ")
end
