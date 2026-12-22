# SPDX-FileCopyrightText: 2026 ash_agent_tools contributors <https://github.com/lukegalea/ash_agent_tools>
#
# SPDX-License-Identifier: MIT

defmodule Mix.Tasks.AshAgent.PackageCard do
  @shortdoc "Render a package's README regions from package_card.json"

  @moduledoc """
  Renders `package_card.json` into the `<!-- package-card:<name>:start/end -->`
  regions of the README beside it: `overview`, `works-with`, `surfaces`,
  `journeys` and `limits`. All five are required.

      mix ash_agent.package_card [--check] [--root DIR]...

  `--root` names another package's checkout, and may be repeated; a host checks
  the packages it pins with `--root deps/<package>`. `--check` writes nothing
  and exits non-zero when a README disagrees with its card, or a card cites a
  file that is not there.

  The card holds only what nothing else owns. The purpose comes from
  `description` in `mix.exs`, and how a companion package arrives comes from
  `deps`. See `AshAgentTools.PackageCard`.

  It reads files only: nothing is compiled and no code in `--root` is run.
  """

  use Mix.Task

  alias AshAgentTools.PackageCard

  @impl Mix.Task
  def run(argv) do
    {opts, _} = OptionParser.parse!(argv, strict: [check: :boolean, root: :keep])

    roots =
      case Keyword.get_values(opts, :root) do
        [] -> ["."]
        roots -> roots
      end

    stale = Enum.filter(roots, &(render(&1, opts[:check] == true) == :stale))

    unless stale == [] do
      Mix.shell().error(
        "Out of date with package_card.json: #{Enum.join(stale, ", ")}. " <>
          "Run `mix ash_agent.package_card` there and commit the README."
      )

      exit({:shutdown, 1})
    end
  end

  defp render(root, check?) do
    readme = Path.join(root, "README.md")
    before = File.read!(readme)
    text = PackageCard.rewrite(before, root |> PackageCard.load!() |> PackageCard.render())

    cond do
      text == before ->
        Mix.shell().info("#{readme} is up to date with its card.")

      check? ->
        :stale

      true ->
        File.write!(readme, text)
        Mix.shell().info("Rewrote #{readme}")
    end
  end
end
