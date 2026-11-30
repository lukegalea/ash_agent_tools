# SPDX-FileCopyrightText: 2026 ash_agent_tools contributors <https://github.com/lukegalea/ash_agent_tools>
#
# SPDX-License-Identifier: MIT

# Compiled conditionally (Ecto's optional-Jason pattern): `ash_journeys` is an
# *optional* dependency, so a host that does not ship it still compiles this
# package cleanly. Without it, or with a version that has no
# `AshJourneys.Index`, the tool answers with the structured "not available"
# error that names the dep to add (see `AshAgentTools.Availability`).
if Code.ensure_loaded?(AshJourneys.Index) do
  defmodule AshAgentTools.Journeys do
    @moduledoc """
    The application's declared journeys (`config :ash_journeys, journeys:
    [...]`), what each walks, and the run that proves each in each of its
    locales. Active only when the host ships the optional `ash_journeys`
    dependency.

    A journey's verdict in a locale is `AshJourneys.Index.status/5`'s: proven
    by an approved run (`proven: %{commit:, run_id:, locale:, browser:}`, the
    commit the approved run recorded), or not (`not_proven:` its reasons, and
    `refusal:` `AshJourneys.Lock.verify/6`'s refusal: `unapproved`, `stale`,
    `altered` or `drifted`). A journey claims its title, goal and outcome only
    in a locale it is proven in. The lock is read from the project root:
    `config :ash_journeys, root:` (an application or a path) when set, the
    working directory otherwise.

    Which journeys a change touches is `AshAgentTools.JourneyImpact`, over two
    semantic manifests.
    """

    alias AshAgentTools.{Registry, Suggest}
    alias AshJourneys.{Index, Info, Lock}

    @typedoc "A structured error, as the MCP tools return it."
    @type error :: %{error: String.t(), did_you_mean: [String.t()]}

    @doc """
    The declared journeys, sorted by id, each with what it walks and its
    verdict per locale.

    Options: `:surface` keeps the journeys that open, land on or act on that
    surface (an id of the journeys' surface registry); `:id` keeps one journey.
    An id or surface no declared journey or registry knows is an error with
    `did_you_mean` candidates.
    """
    @spec journeys(keyword()) :: {:ok, %{journeys: [map()]}} | {:error, error()}
    def journeys(opts \\ []) do
      with {:ok, declared} <- declared(),
           {:ok, declared} <- by_id(declared, opts[:id]),
           {:ok, declared} <- by_surface(declared, opts[:surface]),
           {:ok, lock} <- lock(root()) do
        {:ok, %{journeys: Enum.map(Enum.sort(declared), &entry(&1, lock))}}
      end
    end

    defp declared do
      case Lock.declared() do
        {:ok, declared} -> {:ok, declared}
        {:error, problems} -> {:error, %{error: Enum.join(problems, "; "), did_you_mean: []}}
      end
    end

    defp lock(root) do
      case Lock.read(root) do
        {:ok, lock} -> {:ok, lock}
        {:error, problems} -> {:error, %{error: Enum.join(problems, "; "), did_you_mean: []}}
      end
    end

    defp by_id(declared, nil), do: {:ok, declared}

    defp by_id(declared, id) do
      case Map.fetch(declared, to_string(id)) do
        {:ok, journey} ->
          {:ok, %{to_string(id) => journey}}

        :error ->
          {:error,
           %{
             error: "#{inspect(to_string(id))} is not a declared journey",
             did_you_mean: Suggest.closest(to_string(id), Map.keys(declared))
           }}
      end
    end

    defp by_surface(declared, nil), do: {:ok, declared}

    defp by_surface(declared, surface) do
      surface = to_string(surface)
      ids = Index.for_surface(declared, surface)

      if ids != [] or registered?(declared, surface) do
        {:ok, Map.take(declared, ids)}
      else
        walked = for {_id, %{ir: ir}} <- declared, s <- Index.surfaces(ir), uniq: true, do: s

        {:error,
         %{
           error: "#{inspect(surface)} is not a surface of the journeys' surface registry",
           did_you_mean: Suggest.closest(surface, walked)
         }}
      end
    end

    # A registered surface no journey walks is a known surface with no
    # journeys, not a misspelling. Its atom exists if the registry names it.
    defp registered?(declared, surface) do
      id = String.to_existing_atom(surface)

      declared
      |> Enum.map(fn {_id, journey} -> Info.surface_registry(journey.module) end)
      |> Enum.uniq()
      |> Enum.any?(&(&1.surface(id) != nil))
    rescue
      ArgumentError -> false
    end

    defp entry({id, %{module: module, ir: ir, hash: hash} = journey}, lock) do
      root = root()

      %{
        id: id,
        module: Registry.module_name(module),
        kind: ir["kind"],
        version: ir["version"],
        declaration_hash: hash,
        surfaces: Index.surfaces(ir),
        row_actions: row_actions(journey),
        locales: Enum.map(ir["locales"], &verdict(root, lock, journey, &1))
      }
    end

    defp row_actions(journey) do
      case Index.references(journey) do
        {:ok, refs} ->
          Enum.map(refs.row_actions, &%{&1 | resource: Registry.module_name(&1.resource)})

        {:error, problems} ->
          %{error: Enum.join(problems, "; ")}
      end
    end

    defp verdict(root, lock, journey, locale) do
      case Index.status(root, lock, journey, locale) do
        {:proven, proof} ->
          guide = Index.guide(root, lock, journey, locale)

          %{
            locale: locale,
            proven: proof,
            title: guide.title,
            goal: guide.goal,
            outcome: guide.outcome
          }

        {:not_proven, refusal, reasons} ->
          %{locale: locale, not_proven: reasons, refusal: refusal}
      end
    end

    defp root do
      case Application.get_env(:ash_journeys, :root) do
        nil -> File.cwd!()
        app when is_atom(app) -> Application.app_dir(app)
        path when is_binary(path) -> path
      end
    end
  end
else
  defmodule AshAgentTools.Journeys do
    @moduledoc """
    The `ash_journeys` tooling stub, compiled when the optional `ash_journeys`
    dependency is absent (or has no `AshJourneys.Index`). `journeys/1` returns
    the structured "not available" error that names the dep to add — see
    `AshAgentTools.Availability`.
    """

    @doc "Returns the structured error that names the dependency to add."
    @spec journeys(keyword()) :: {:error, %{error: String.t(), did_you_mean: [String.t()]}}
    def journeys(_opts \\ []) do
      AshAgentTools.Availability.ensure_active!(:ash_journeys)
      {:error, %{error: "ash_journeys has no AshJourneys.Index; update it", did_you_mean: []}}
    rescue
      error in ArgumentError -> {:error, %{error: Exception.message(error), did_you_mean: []}}
    end
  end
end
