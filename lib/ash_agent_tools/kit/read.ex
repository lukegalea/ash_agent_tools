# SPDX-FileCopyrightText: 2026 ash_agent_tools contributors <https://github.com/lukegalea/ash_agent_tools>
#
# SPDX-License-Identifier: MIT

defmodule AshAgentTools.Kit.Read do
  @moduledoc """
  Ranged file reads: numbered lines, a page at a time, with the file's digest
  (pass it to an edit) and, on the first page of a long file, an outline.

  `path` may also be an artifact handle, `art:<id>`, which reads the full
  output a capped shell call saved (`AshAgentTools.Kit.Shell`).
  """

  alias AshAgentTools.CodeSubjects.ElixirSource
  alias AshAgentTools.Kit

  @page 300
  @max_page 2000
  @line_chars 2000
  @outline_from 100
  @outline_max 120

  @doc """
  Reads `path` under `root`. Options: `:offset` (first line, 1-based,
  default 1) and `:limit` (lines, default #{@page}, at most #{@max_page}).

  Returns `path`, `total_lines`, `start_line`, `end_line`, `content` (lines
  prefixed `N│`), `digest`, `next_offset` (nil at the end) and, on a first
  page of a file over #{@outline_from} lines, `outline`.
  """
  @spec read(String.t(), String.t(), keyword()) :: {:ok, map()} | {:error, term()}
  def read(root, path, opts \\ []) do
    with {:ok, abs, rel} <- locate(root, path),
         {:ok, content} <- File.read(abs),
         :ok <- text?(content) do
      lines = String.split(content, ~r/\r?\n/)
      lines = if List.last(lines) == "", do: Enum.drop(lines, -1), else: lines
      total = length(lines)
      offset = opts |> Keyword.get(:offset, 1) |> to_int(1) |> max(1)
      limit = opts |> Keyword.get(:limit, @page) |> to_int(@page) |> max(1) |> min(@max_page)
      page = lines |> Enum.drop(offset - 1) |> Enum.take(limit)
      last = offset + length(page) - 1

      result = %{
        path: rel,
        total_lines: total,
        start_line: offset,
        end_line: max(last, offset - 1),
        content: number(page, offset),
        digest: Kit.digest(content),
        next_offset: if(last < total, do: last + 1, else: nil)
      }

      result =
        if offset == 1 and total > @outline_from,
          do: Map.put(result, :outline, outline(rel, content)),
          else: result

      result =
        if offset > total and total > 0,
          do: Map.put(result, :note, "offset #{offset} is past the end (#{total} lines)"),
          else: result

      {:ok, result}
    else
      {:error, :enoent} -> {:error, {:not_found, path}}
      {:error, :eisdir} -> {:error, {:is_directory, path}}
      other -> other
    end
  end

  defp locate(root, "art:" <> id) do
    if Regex.match?(~r/\A[A-Za-z0-9_-]+\z/, id) do
      abs = Path.join([Path.expand(root), ".harness", "art", id <> ".log"])
      {:ok, abs, "art:" <> id}
    else
      {:error, {:bad_handle, id}}
    end
  end

  defp locate(root, path), do: Kit.resolve(root, path)

  defp text?(content) do
    head = binary_part(content, 0, min(byte_size(content), 8192))
    if String.contains?(head, <<0>>), do: {:error, :binary_file}, else: :ok
  end

  defp number(lines, offset) do
    width = lines |> length() |> Kernel.+(offset) |> Integer.to_string() |> String.length()

    lines
    |> Enum.with_index(offset)
    |> Enum.map_join("\n", fn {line, n} ->
      line =
        if String.length(line) > @line_chars,
          do: String.slice(line, 0, @line_chars) <> " …[line cut]",
          else: line

      String.pad_leading(Integer.to_string(n), width) <> "│" <> line
    end)
  end

  @doc """
  The outline of a file: for Elixir, its modules, functions and DSL entities
  with line spans; for Markdown, its headings; otherwise nil.
  """
  @spec outline(String.t(), String.t()) :: [String.t()] | nil
  def outline(path, content) do
    cond do
      String.ends_with?(path, [".ex", ".exs"]) -> elixir_outline(path, content)
      String.ends_with?(path, [".md", ".markdown", ".livemd"]) -> markdown_outline(content)
      true -> nil
    end
  end

  defp elixir_outline(path, content) do
    case ElixirSource.extract(content, path) do
      {:ok, units, _modules} ->
        units
        |> Enum.filter(&(&1[:kind] in [:module, :function, :dsl_entity]))
        |> Enum.sort_by(& &1[:line])
        |> Enum.map(fn unit ->
          span = unit[:span] || %{}
          "L#{unit[:line]}-#{span[:end_line] || unit[:line]} #{unit[:kind]} #{unit[:name_path]}"
        end)
        |> cap()

      {:error, _} ->
        nil
    end
  rescue
    _ -> nil
  end

  defp markdown_outline(content) do
    content
    |> String.split(~r/\r?\n/)
    |> Enum.with_index(1)
    |> Enum.filter(fn {line, _} -> Regex.match?(~r/^\#{1,6}\s/, line) end)
    |> Enum.map(fn {line, n} -> "L#{n} #{line}" end)
    |> cap()
  end

  defp cap(entries) when length(entries) > @outline_max,
    do:
      Enum.take(entries, @outline_max) ++
        ["… #{length(entries) - @outline_max} more entries (page with offset)"]

  defp cap(entries), do: entries

  defp to_int(value, _default) when is_integer(value), do: value

  defp to_int(value, default) when is_binary(value) do
    case Integer.parse(value) do
      {n, _} -> n
      :error -> default
    end
  end

  defp to_int(_value, default), do: default
end
