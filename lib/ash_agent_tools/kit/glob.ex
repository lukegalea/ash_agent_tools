# SPDX-FileCopyrightText: 2026 ash_agent_tools contributors <https://github.com/lukegalea/ash_agent_tools>
#
# SPDX-License-Identifier: MIT

defmodule AshAgentTools.Kit.Glob do
  @moduledoc """
  Lists workspace files matching a glob (`**/*.ex`, `lib/**/note*.ex`).

  In a git checkout the listing is `git ls-files -co --exclude-standard`
  with a `:(glob)` pathspec (tracked plus untracked, never ignored files,
  never `deps/` or `_build/`), minus files deleted on disk. Outside git it is
  `Path.wildcard/2` under the root, skipping the build and dependency
  directories.
  """

  alias AshAgentTools.Kit

  @cap 500
  @skip ~w(.git deps _build node_modules .elixir_ls .expert .harness)

  @doc """
  Files under `root` matching `pattern`, sorted. Options: `:limit` (default
  #{@cap}). Returns `count`, `files` and, when capped, `truncated: true` and
  a hint.
  """
  @spec glob(String.t(), String.t(), keyword()) :: {:ok, map()} | {:error, term()}
  def glob(root, pattern, opts \\ [])
  def glob(_root, pattern, _opts) when pattern in [nil, ""], do: {:error, :empty_pattern}

  def glob(root, pattern, opts) do
    cond do
      String.contains?(pattern, "..") ->
        {:error, :outside_root}

      String.starts_with?(pattern, "/") ->
        {:error, :absolute_pattern}

      true ->
        limit = max(opts[:limit] || @cap, 1)

        files =
          case git(root, pattern) do
            {:ok, files} -> files
            :not_git -> wildcard(root, pattern)
          end
          |> Enum.sort()

        count = length(files)

        result = %{count: count, files: Enum.take(files, limit)}

        {:ok,
         if(count > limit,
           do:
             Map.merge(result, %{
               truncated: true,
               hint: "#{count} files match; showing #{limit}. Narrow the pattern."
             }),
           else: result
         )}
    end
  end

  defp git(root, pattern) do
    spec = ":(glob)" <> pattern

    with {:ok, listed} <- lines(root, ["ls-files", "-co", "--exclude-standard", "--", spec]),
         {:ok, deleted} <- lines(root, ["ls-files", "-d", "--", spec]) do
      gone = MapSet.new(deleted)
      {:ok, listed |> Enum.reject(&MapSet.member?(gone, &1)) |> Enum.uniq()}
    end
  end

  defp lines(root, args) do
    case System.cmd("git", ["-C", root | args], stderr_to_stdout: true) do
      {out, 0} -> {:ok, String.split(out, "\n", trim: true)}
      _ -> :not_git
    end
  rescue
    _ -> :not_git
  end

  defp wildcard(root, pattern) do
    base = Path.expand(root)

    base
    |> Path.join(pattern)
    |> Path.wildcard(match_dot: false)
    |> Enum.filter(&File.regular?/1)
    |> Enum.map(&Path.relative_to(&1, base))
    |> Enum.reject(fn rel -> rel |> Path.split() |> Enum.any?(&(&1 in @skip)) end)
    |> then(fn files -> Enum.filter(files, &match?({:ok, _, _}, Kit.resolve(root, &1))) end)
  end
end
