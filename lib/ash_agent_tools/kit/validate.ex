# SPDX-FileCopyrightText: 2026 ash_agent_tools contributors <https://github.com/lukegalea/ash_agent_tools>
#
# SPDX-License-Identifier: MIT

defmodule AshAgentTools.Kit.Validate do
  @moduledoc """
  The checks a structured edit runs after it writes, after
  `AshAgentTools.EditWriter`'s pattern: format, then a compile gate, and a
  revert when the edit broke the file.

  - **Format.** `mix format <file>` in the file's Mix project (its own VM,
    with the project's `.formatter.exs`, so DSL `locals_without_parens`
    hold). A format failure that is not a syntax error (a formatter that
    cannot load its `import_deps`) leaves the file as written and says so.
  - **Compile gate.** `AshAgentTools.Kit.Diagnostics.run/2` with the file
    as touched. An error located in a touched file reverts every touched
    file to its text before the edit; errors elsewhere are reported, not
    acted on (they may predate the edit).

  Only `.ex`/`.exs` files inside a Mix project (a `mix.exs` at or above the
  file, below the root) are formatted or compiled.
  """

  alias AshAgentTools.Kit
  alias AshAgentTools.Kit.{Diagnostics, Edit}

  @format_timeout_s 180

  @doc """
  Checks the files in `before` (`%{rel_path => text before the edit}`),
  which the caller has already written. Options: `:format` (default true),
  `:check` (compile gate, default true), `:diagnostics_opts`.

  Returns `{:ok, %{format: ..., diagnostics: ... | nil, texts: %{rel => final text}}}`,
  or `{:error, {:compile_errors, errors}}` after reverting.
  """
  @spec after_write(String.t(), %{String.t() => String.t()}, keyword()) ::
          {:ok, map()} | {:error, term()}
  def after_write(root, before, opts \\ []) do
    files = Map.keys(before)
    elixir = Enum.filter(files, &elixir?/1)

    projects =
      elixir
      |> Enum.group_by(&project_of(root, &1))
      |> Map.delete(nil)

    format =
      if Keyword.get(opts, :format, true) and projects != %{},
        do: Map.new(projects, fn {project, rels} -> {project, format(root, project, rels)} end),
        else: :skipped

    case gate(root, projects, files, opts) do
      {:revert, errors} ->
        revert(root, before)
        {:error, {:compile_errors, errors}}

      diagnostics ->
        texts = Map.new(files, fn rel -> {rel, File.read!(Path.join(Path.expand(root), rel))} end)
        {:ok, %{format: format_summary(format), diagnostics: diagnostics, texts: texts}}
    end
  end

  @doc "The Mix project directory (root-relative, `.` for the root) holding `rel`, or nil."
  @spec project_of(String.t(), String.t()) :: String.t() | nil
  def project_of(root, rel) do
    base = Path.expand(root)

    rel
    |> Path.dirname()
    |> Path.split()
    |> then(fn parts -> for n <- length(parts)..0//-1, do: Enum.take(parts, n) end)
    |> Enum.map(fn
      [] -> "."
      ["."] -> "."
      parts -> Path.join(parts)
    end)
    |> Enum.uniq()
    |> Enum.find(fn dir -> File.regular?(Path.join([base, dir, "mix.exs"])) end)
  end

  defp elixir?(rel), do: Path.extname(rel) in [".ex", ".exs"]

  defp format(root, project, rels) do
    {:ok, abs, _} = Kit.resolve(root, project)

    args =
      Enum.map_join(rels, " ", fn rel ->
        rel |> Path.expand(Path.expand(root)) |> Path.relative_to(abs) |> Kit.shq()
      end)

    case Kit.sh(abs, "mix format " <> args, @format_timeout_s) do
      {0, _} -> :formatted
      {code, out} -> {:not_formatted, code, tail(out)}
    end
  end

  defp format_summary(:skipped), do: :skipped

  defp format_summary(per_project) do
    case Enum.reject(Map.values(per_project), &(&1 == :formatted)) do
      [] -> :formatted
      [{:not_formatted, _code, out} | _] -> %{not_formatted: out}
    end
  end

  defp gate(_root, projects, _files, _opts) when projects == %{}, do: nil

  defp gate(root, projects, files, opts) do
    if Keyword.get(opts, :check, true) do
      results =
        Enum.map(projects, fn {project, rels} ->
          dopts = Keyword.merge([project: project, touched: rels], opts[:diagnostics_opts] || [])

          case Diagnostics.run(root, dopts) do
            {:ok, result} -> result
            {:error, reason} -> %{ok: false, errors: [], error: inspect(reason)}
          end
        end)

      errors = Enum.flat_map(results, &Map.get(&1, :errors, []))
      mine = Enum.filter(errors, &(&1.file in files))

      if mine != [],
        do: {:revert, mine},
        else: summarize(results)
    end
  end

  defp summarize([one]), do: Map.take(one, [:ok, :errors, :new_warnings, :standing_warnings])

  defp summarize(many) do
    %{
      ok: Enum.all?(many, & &1[:ok]),
      errors: Enum.flat_map(many, &Map.get(&1, :errors, [])),
      new_warnings: Enum.flat_map(many, &Map.get(&1, :new_warnings, [])),
      standing_warnings: Enum.sum(Enum.map(many, &Map.get(&1, :standing_warnings, 0)))
    }
  end

  defp revert(root, before) do
    Enum.each(before, fn {rel, text} ->
      abs = Path.join(Path.expand(root), rel)

      case text do
        nil -> File.rm(abs)
        text -> Edit.atomic_write(abs, text)
      end
    end)
  end

  defp tail(out) do
    out |> String.split("\n") |> Enum.take(-15) |> Enum.join("\n")
  end
end
