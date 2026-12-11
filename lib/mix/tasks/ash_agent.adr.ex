# SPDX-FileCopyrightText: 2026 ash_agent_tools contributors <https://github.com/lukegalea/ash_agent_tools>
#
# SPDX-License-Identifier: MIT

defmodule Mix.Tasks.AshAgent.Adr do
  @shortdoc "Lists the ADR register as JSON, or checks it agrees with itself"

  @moduledoc """
  Reads the architecture decision register under `docs/adr/`.

      mix ash_agent.adr [--adr-dir PATH]
      mix ash_agent.adr --check [--contiguous] [--adr-dir PATH]

  Without `--check` it prints the register as JSON: per record its number,
  title, status, status family, and its relations in both directions
  (`supersedes`/`superseded_by`, `amends`/`amended_by`). That's the
  answer to "what governs here, and is it still current?" without
  reading 80 files.

  With `--check` it fails when the register disagrees with itself (see
  `AshAgentTools.Adr.check/2`): headings, `Status`/`Date` lines, status
  families, a superseded record that doesn't name its successor, `Supersedes`
  or `Amends` targets that don't exist, a superseded record whose own status
  doesn't say so, index rows in `README.md`, and dangling links or
  `ADR NNNN` mentions. `--contiguous` also requires numbers 0001..N with no
  gaps.

  Reads files only. It neither compiles nor starts the host.
  """

  use Mix.Task

  @requirements []

  @impl Mix.Task
  def run(argv) do
    {opts, _rest} =
      OptionParser.parse!(argv,
        strict: [check: :boolean, contiguous: :boolean, "adr-dir": :string]
      )

    dir = Keyword.get(opts, :"adr-dir", "docs/adr")

    if opts[:check] do
      check(dir, opts)
    else
      dir
      |> AshAgentTools.Adr.load()
      |> AshAgentTools.Adr.summary()
      |> Jason.encode!(pretty: true)
      |> IO.puts()
    end
  end

  defp check(dir, opts) do
    unless File.dir?(dir), do: Mix.raise("#{dir} does not exist.")

    case AshAgentTools.Adr.check(dir, contiguous: Keyword.get(opts, :contiguous, false)) do
      [] ->
        Mix.shell().info(
          "ADR register consistent: #{length(AshAgentTools.Adr.files(dir))} records."
        )

      errors ->
        Enum.each(errors, fn e -> Mix.shell().error(e) end)
        Mix.raise("#{length(errors)} ADR consistency problem(s); see above.")
    end
  end
end
