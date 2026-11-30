# SPDX-FileCopyrightText: 2026 ash_agent_tools contributors <https://github.com/lukegalea/ash_agent_tools>
#
# SPDX-License-Identifier: MIT

defmodule Mix.Tasks.AshAgent.Manifest do
  @shortdoc "Writes the semantic manifest of the compiled application as JSON"

  @moduledoc """
  Writes the semantic manifest of the project's application
  (`AshAgentTools.SemanticManifest`): its resources, actions, policies, A2UI
  surfaces and row actions, and journeys, as RFC v0 symbols with their
  digests, in canonical JSON. Two runs over the same compiled code write the
  same bytes.

  Compiles the project and never starts it. `mix ash_agent.diff OLD NEW`
  diffs two manifests, and `mix ash_agent.journeys --touched OLD` names the
  journeys a change touches.

  ## Usage

      mix ash_agent.manifest [--out FILE] [--verbose]

  ## Command line options

    * `--out FILE` - write the JSON to FILE instead of stdout
    * `--verbose` - do not suppress Logger output (breaks pure-JSON stdout)

  ## Examples

      $ mix ash_agent.manifest --out before.json
      # ... change the code ...
      $ mix ash_agent.journeys --touched before.json

  """

  use Mix.Task

  @impl Mix.Task
  def run(args) do
    AshAgentTools.MixTask.run(args, fn
      [], opts ->
        Mix.Project.config()[:app]
        |> AshAgentTools.semantic_manifest()
        |> AshAgentTools.SemanticManifest.canonical_json()
        |> AshAgentTools.TaskOutput.write_json(opts)

      _positional, _opts ->
        Mix.raise("Usage: mix ash_agent.manifest [--out FILE]")
    end)
  end
end
