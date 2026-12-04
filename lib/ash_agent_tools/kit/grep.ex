# SPDX-FileCopyrightText: 2026 ash_agent_tools contributors <https://github.com/lukegalea/ash_agent_tools>
#
# SPDX-License-Identifier: MIT

defmodule AshAgentTools.Kit.Grep do
  @moduledoc """
  Content search over a workspace, grouped by file and paged.

  The engine is ripgrep (`rg --json`, gitignore-aware) when it is on the
  PATH, else `git grep` (tracked plus untracked, standard excludes), so the
  results never walk `deps/`, `_build/` or ignored files. The result names
  the engine used.
  """

  alias AshAgentTools.Kit

  @max_matches 100
  @line_chars 300
  @timeout_s 60

  @doc """
  Searches `pattern` (a regular expression; `fixed: true` for a literal)
  under `root`. Options: `:path` (a file or directory inside the root),
  `:glob` (e.g. `"*.ex"`), `:ignore_case`, `:fixed`, `:offset` (matches to
  skip, for paging), `:limit` (default #{@max_matches}).

  Returns `engine`, `total` (matches found, up to the scan cap), `files`
  (`[%{path, matches: [%{line, text}]}]`), `next_offset` (nil when done).
  """
  @spec grep(String.t(), String.t(), keyword()) :: {:ok, map()} | {:error, term()}
  def grep(root, pattern, opts \\ [])
  def grep(_root, pattern, _opts) when pattern in [nil, ""], do: {:error, :empty_pattern}

  def grep(root, pattern, opts) do
    with {:ok, target} <- target(root, opts[:path]) do
      offset = max(to_int(opts[:offset], 0), 0)
      limit = to_int(opts[:limit], @max_matches) |> max(1) |> min(500)
      scan = offset + limit + 1

      {engine, result} =
        if System.find_executable("rg"),
          do: {"ripgrep", rg(root, pattern, target, opts, scan)},
          else: {"git-grep", git_grep(root, pattern, target, opts, scan)}

      with {:ok, hits} <- result do
        page = hits |> Enum.drop(offset) |> Enum.take(limit)

        files =
          page
          |> Enum.chunk_by(& &1.path)
          |> Enum.map(fn [%{path: path} | _] = group ->
            %{path: path, matches: Enum.map(group, &Map.take(&1, [:line, :text]))}
          end)

        {:ok,
         %{
           engine: engine,
           total: length(hits),
           total_capped: length(hits) >= scan,
           files: files,
           next_offset: if(length(hits) > offset + limit, do: offset + limit, else: nil)
         }}
      end
    end
  end

  defp target(_root, nil), do: {:ok, "."}
  defp target(_root, ""), do: {:ok, "."}

  defp target(root, path) do
    case Kit.resolve(root, path) do
      {:ok, _abs, ""} -> {:ok, "."}
      {:ok, _abs, rel} -> {:ok, rel}
      error -> error
    end
  end

  defp rg(root, pattern, target, opts, scan) do
    flags =
      ["--json", "--max-columns", "#{@line_chars}", "--max-columns-preview"] ++
        if(opts[:ignore_case], do: ["-i"], else: []) ++
        if(opts[:fixed], do: ["-F"], else: []) ++
        if(opts[:glob] in [nil, ""], do: [], else: ["--glob", opts[:glob]])

    cmd = Enum.map_join(["rg" | flags] ++ ["-e", pattern, "--", target], " ", &Kit.shq/1)

    case Kit.sh(root, cmd, @timeout_s) do
      {code, out} when code in [0, 1] ->
        hits =
          out
          |> String.split("\n", trim: true)
          |> Stream.map(&decode/1)
          |> Stream.filter(&match?(%{"type" => "match"}, &1))
          |> Stream.map(fn %{"data" => data} ->
            %{
              path: get_in(data, ["path", "text"]) |> to_string() |> String.trim_leading("./"),
              line: data["line_number"],
              text: data |> get_in(["lines", "text"]) |> to_string() |> clip()
            }
          end)
          |> Enum.take(scan)

        {:ok, hits}

      {code, out} ->
        {:error, {:grep_failed, code, String.slice(out, 0, 500)}}
    end
  end

  defp git_grep(root, pattern, target, opts, scan) do
    flags =
      ["grep", "-n", "-I", "--no-color", "--untracked", "--exclude-standard"] ++
        if(opts[:ignore_case], do: ["-i"], else: []) ++
        if(opts[:fixed], do: ["-F"], else: ["-E"])

    spec =
      if opts[:glob] in [nil, ""],
        do: [target],
        else: [target, ":(glob)**/" <> opts[:glob]]

    cmd = Enum.map_join(["git" | flags] ++ ["-e", pattern, "--" | spec], " ", &Kit.shq/1)

    case Kit.sh(root, cmd, @timeout_s) do
      {code, out} when code in [0, 1] ->
        hits =
          out
          |> String.split("\n", trim: true)
          |> Stream.map(fn line ->
            case Regex.run(~r/\A(.+?):(\d+):(.*)\z/s, line) do
              [_, path, n, text] -> %{path: path, line: String.to_integer(n), text: clip(text)}
              _ -> nil
            end
          end)
          |> Stream.reject(&is_nil/1)
          |> Enum.take(scan)

        {:ok, hits}

      {code, out} ->
        {:error, {:grep_failed, code, String.slice(out, 0, 500)}}
    end
  end

  defp decode(line) do
    case Jason.decode(line) do
      {:ok, map} -> map
      _ -> nil
    end
  end

  defp clip(text) do
    text = String.trim_trailing(text, "\n")

    if String.length(text) > @line_chars,
      do: String.slice(text, 0, @line_chars) <> "…",
      else: text
  end

  defp to_int(v, _d) when is_integer(v), do: v

  defp to_int(v, d) when is_binary(v) do
    case Integer.parse(v) do
      {n, _} -> n
      :error -> d
    end
  end

  defp to_int(_v, d), do: d
end
