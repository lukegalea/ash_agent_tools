# SPDX-FileCopyrightText: 2026 ash_agent_tools contributors <https://github.com/lukegalea/ash_agent_tools>
#
# SPDX-License-Identifier: MIT

defmodule Mix.Tasks.AshAgent.Journeys do
  @shortdoc "Lists the declared journeys and their proof, or the journeys a change touches, as JSON"

  @moduledoc """
  Lists the application's declared journeys (`AshAgentTools.journeys/1`):
  what each walks, and per locale the approved run that proves it
  (`proven: {commit, run_id, locale, browser}`) or why it is not proven
  (`not_proven: [reasons]`). Requires the optional ash_journeys dep.

  With `--touched OLD`, names instead the journeys a change touches
  (`AshAgentTools.journeys_touched/2`): OLD is a semantic manifest written by
  `mix ash_agent.manifest` before the change, and the other side is the
  manifest of the code as it is now (or `--new NEW`). An unreadable or
  unknown manifest is an error, never an empty list.

  Compiles the project and never starts it. **stdout is pure JSON.** An
  unknown journey or surface prints `{"error": ..., "did_you_mean": [...]}`
  and exits 1.

  ## Usage

      mix ash_agent.journeys [--surface S] [--id ID] [--out FILE] [--pretty]
      mix ash_agent.journeys --touched OLD [--new NEW] [--out FILE] [--pretty]

  ## Command line options

    * `--surface S` - only the journeys that open, land on or act on surface S
    * `--id ID` - only the journey ID
    * `--touched OLD` - the journeys a change since the manifest OLD touches
    * `--new NEW` - with `--touched`, the manifest after the change
    * `--out FILE` - write the JSON to FILE instead of stdout
    * `--pretty` - pretty-print the JSON (default: compact)
    * `--verbose` - do not suppress Logger output (breaks pure-JSON stdout)

  """

  use Mix.Task

  @options [surface: :string, id: :string, touched: :string, new: :string]

  @impl Mix.Task
  def run(args) do
    AshAgentTools.MixTask.run(
      args,
      fn
        [], opts -> emit(opts)
        _positional, _opts -> Mix.raise("Usage: mix ash_agent.journeys [--surface S] [--id ID]")
      end,
      @options
    )
  end

  defp emit(opts) do
    case result(opts) do
      {:ok, report} ->
        AshAgentTools.MixTask.write_json(report, opts)

      {:error, structured} ->
        AshAgentTools.MixTask.emit_json_error(structured, opts)
        exit({:shutdown, 1})
    end
  end

  defp result(opts) do
    case opts[:touched] do
      nil ->
        AshAgentTools.journeys(surface: opts[:surface], id: opts[:id])

      old ->
        new = opts[:new] || AshAgentTools.semantic_manifest(Mix.Project.config()[:app])
        {:ok, AshAgentTools.journeys_touched(old, new)}
    end
  rescue
    error in ArgumentError -> {:error, %{error: Exception.message(error), did_you_mean: []}}
  end
end
