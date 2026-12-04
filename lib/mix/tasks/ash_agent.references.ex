# SPDX-FileCopyrightText: 2026 ash_agent_tools contributors <https://github.com/lukegalea/ash_agent_tools>
#
# SPDX-License-Identifier: MIT

defmodule Mix.Tasks.AshAgent.References do
  @shortdoc "Prints what refers to a resource's field or action, as JSON"

  @moduledoc """
  Prints what refers to one field or action of an Ash resource: the actions
  accepting it, the relationships through it, the code interfaces calling it,
  and the references loaded extensions declare (A2UI surfaces, JSON:API,
  GraphQL, ash_ai tools, strangler mappings). Wraps
  `AshAgentTools.Context.references_for/3`; see it for the result shape.

  **Boot contract: compile, don't start**, as `mix ash_agent.describe`: the
  configured domains are loaded, the application is not started.

  **stdout is pure JSON, always.** An unknown resource or name, or a name that
  is both a field and an action without `--kind`, is a JSON error on stdout
  and a non-zero exit, never an empty answer.

  ## Usage

      mix ash_agent.references MyApp.Post title
      mix ash_agent.references MyApp.Post publish --kind action

  ## Command line options

    * `--kind` - `attribute`, `relationship`, `calculation`, `aggregate` or
      `action`; required only when the name is more than one of them
    * `--out FILE` - write the JSON to FILE instead of stdout
    * `--pretty` - pretty-print the JSON
    * `--verbose` - do not suppress Logger output (breaks pure-JSON stdout)

  ## Output

      {"resource": "Elixir.MyApp.Post", "kind": "attribute", "name": "title",
       "references": {"actions": [...], "relationships": [], "code_interfaces": [],
                      "extensions": [{"kind": "json_api_field", ...}], "unreadable": []}}

  """

  use Mix.Task

  @requirements ["app.config"]

  # A fixed table: kinds are never built from user input.
  @kinds %{
    "attribute" => :attribute,
    "relationship" => :relationship,
    "calculation" => :calculation,
    "aggregate" => :aggregate,
    "action" => :action
  }

  @impl Mix.Task
  def run(args) do
    AshAgentTools.MixTask.run(
      args,
      fn positional, opts ->
        case positional do
          [resource, name] ->
            case resolve(resource, name, opts[:kind]) do
              {:ok, module, kind, name} ->
                AshAgentTools.MixTask.write_json(
                  %{
                    resource: module,
                    kind: kind,
                    name: name,
                    references: AshAgentTools.Context.references_for(module, kind, name)
                  },
                  opts
                )

              {:error, payload} ->
                AshAgentTools.MixTask.emit_json_error(payload, opts)
                exit({:shutdown, 1})
            end

          _ ->
            Mix.raise("Usage: mix ash_agent.references RESOURCE NAME [--kind KIND]")
        end
      end,
      [kind: :string],
      true
    )
  end

  @doc false
  # {:ok, resource, kind, name} or {:error, json payload}. Every input that
  # does not resolve to exactly one symbol is an error.
  def resolve(resource_name, name, kind_name) do
    with {:ok, module} <- resource(resource_name),
         {:ok, kind} <- kind(kind_name) do
      symbol(module, name, kind)
    end
  end

  defp resource(name) do
    module = Module.concat([name])

    if Code.ensure_loaded?(module) and Ash.Resource.Info.resource?(module) do
      {:ok, module}
    else
      {:error, %{error: "#{name} is not a loaded Ash resource"}}
    end
  end

  defp kind(nil), do: {:ok, nil}

  defp kind(name) do
    case Map.fetch(@kinds, name) do
      {:ok, kind} ->
        {:ok, kind}

      :error ->
        {:error, %{error: "unknown --kind #{name}", kinds: Map.keys(@kinds) |> Enum.sort()}}
    end
  end

  defp symbol(module, name, kind) do
    symbols = symbols(module)

    matches =
      for {symbol_kind, symbol_name} <- symbols, to_string(symbol_name) == name, do: symbol_kind

    matches = if kind, do: Enum.filter(matches, &(&1 == kind)), else: matches

    case matches do
      [kind] ->
        {:ok, module, kind, String.to_existing_atom(name)}

      [] ->
        {:error,
         %{
           error: "#{inspect(module)} has no #{kind || "field or action"} named #{name}",
           did_you_mean: did_you_mean(symbols, name)
         }}

      kinds ->
        {:error,
         %{
           error: "#{name} is more than one kind on #{inspect(module)}: pass --kind",
           kinds: kinds
         }}
    end
  end

  defp symbols(module) do
    for {kind, entries} <- [
          attribute: Ash.Resource.Info.attributes(module),
          relationship: Ash.Resource.Info.relationships(module),
          calculation: Ash.Resource.Info.calculations(module),
          aggregate: Ash.Resource.Info.aggregates(module),
          action: Ash.Resource.Info.actions(module)
        ],
        entry <- entries,
        do: {kind, entry.name}
  end

  defp did_you_mean(symbols, name) do
    symbols
    |> Enum.map(fn {_kind, symbol_name} -> to_string(symbol_name) end)
    |> Enum.uniq()
    |> Enum.map(&{String.jaro_distance(&1, name), &1})
    |> Enum.filter(fn {distance, _} -> distance >= 0.8 end)
    |> Enum.sort_by(fn {distance, candidate} -> {-distance, candidate} end)
    |> Enum.take(3)
    |> Enum.map(&elem(&1, 1))
  end
end
