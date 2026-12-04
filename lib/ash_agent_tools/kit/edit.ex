defmodule AshAgentTools.Kit.Edit do
  @moduledoc """
  Plain-text edits of any file format: exact replacement with a
  whitespace-tolerant fallback, and whole-file writes.

  Safety, after `AshAgentTools.EditWriter`'s pattern:
  - **Digest guard.** `expected_digest` (the `digest` a read returned) is
    checked against the file on disk before anything is written; a mismatch
    is `{:error, {:stale_file, ...}}` and nothing changes. Overwriting an
    existing file with `write/4` requires it.
  - **Unique match.** An `old` text that occurs more than once is refused
    (with the lines it occurs on) unless `replace_all: true`.
  - **Atomic write.** A temp file in the same directory, then a rename; the
    file's mode is kept.
  - **Root and links.** Writes stay under the root and never go through a
    symlink.

  The result shows what changed (the changed line range, a numbered
  snippet, a unified diff) and the new digest, so the caller need not
  re-read the file to confirm.
  """

  alias AshAgentTools.Kit

  @diff_lines 120
  @context 3

  @doc """
  Replaces `old` with `new` in `path`. Options: `:expected_digest`,
  `:replace_all` (default false).

  When `old` does not occur exactly, a whitespace-tolerant match is tried:
  lines compared with their indentation and trailing whitespace ignored. A
  unique such match is replaced (`fuzzy: true` in the result).
  """
  @spec edit(String.t(), String.t(), String.t(), String.t(), keyword()) ::
          {:ok, map()} | {:error, term()}
  def edit(root, path, old, new, opts \\ [])
  def edit(_root, _path, old, _new, _opts) when old in [nil, ""], do: {:error, :empty_old_text}
  def edit(_root, _path, old, old, _opts), do: {:error, :no_change}

  def edit(root, path, old, new, opts) when is_binary(old) and is_binary(new) do
    with {:ok, abs, rel} <- Kit.resolve_for_write(root, path),
         {:ok, before} <- read(abs, path),
         :ok <- check_digest(before, opts[:expected_digest]),
         {:ok, after_text, fuzzy, count} <- replace(before, old, new, opts[:replace_all] == true),
         :ok <- atomic_write(abs, after_text) do
      {:ok, report(rel, before, after_text, %{replacements: count, fuzzy: fuzzy})}
    end
  end

  def edit(_root, _path, _old, _new, _opts), do: {:error, :bad_arguments}

  @doc """
  Writes `content` to `path`, creating directories. An existing file is
  overwritten only with `expected_digest` matching it (read it first).
  """
  @spec write(String.t(), String.t(), String.t(), keyword()) :: {:ok, map()} | {:error, term()}
  def write(root, path, content, opts \\ [])

  def write(root, path, content, opts) when is_binary(content) do
    with {:ok, abs, rel} <- Kit.resolve_for_write(root, path) do
      cond do
        File.dir?(abs) ->
          {:error, {:is_directory, path}}

        File.exists?(abs) ->
          before = File.read!(abs)

          case opts[:expected_digest] do
            nil ->
              {:error,
               {:exists_read_first,
                "#{rel} exists: read it and pass its digest as expected_digest to overwrite, or use edit"}}

            _ ->
              with :ok <- check_digest(before, opts[:expected_digest]),
                   :ok <- atomic_write(abs, content) do
                {:ok, report(rel, before, content, %{created: false})}
              end
          end

        true ->
          File.mkdir_p!(Path.dirname(abs))

          with :ok <- atomic_write(abs, content) do
            lines = content |> String.split("\n") |> length()
            {:ok, %{path: rel, created: true, lines: lines, digest: Kit.digest(content)}}
          end
      end
    end
  end

  def write(_root, _path, _content, _opts), do: {:error, :bad_arguments}

  # --- matching ----------------------------------------------------------------

  defp replace(text, old, new, all?) do
    case count(text, old) do
      1 ->
        {:ok, String.replace(text, old, new, global: false), false, 1}

      n when n > 1 and all? ->
        {:ok, String.replace(text, old, new), false, n}

      n when n > 1 ->
        {:error, {:ambiguous, n, occurrence_lines(text, old)}}

      0 ->
        fuzzy(text, old, new)
    end
  end

  defp count(text, old), do: length(:binary.matches(text, old))

  defp occurrence_lines(text, old) do
    text
    |> :binary.matches(old)
    |> Enum.take(10)
    |> Enum.map(fn {pos, _} -> 1 + length(:binary.matches(binary_part(text, 0, pos), "\n")) end)
  end

  # Line windows whose lines equal `old`'s lines once indentation and trailing
  # whitespace are ignored. A unique window is replaced by `new` as given.
  defp fuzzy(text, old, new) do
    lines = String.split(text, "\n")
    want = old |> String.trim("\n") |> String.split("\n") |> Enum.map(&norm/1)
    size = length(want)

    windows =
      if size == 0 or size > length(lines),
        do: [],
        else:
          lines
          |> Enum.map(&norm/1)
          |> Enum.chunk_every(size, 1, :discard)
          |> Enum.with_index()
          |> Enum.filter(fn {chunk, _} -> chunk == want end)
          |> Enum.map(&elem(&1, 1))

    case windows do
      [start] ->
        new_lines = new |> String.trim("\n") |> String.split("\n")
        out = Enum.take(lines, start) ++ new_lines ++ Enum.drop(lines, start + size)
        {:ok, Enum.join(out, "\n"), true, 1}

      [] ->
        {:error,
         {:no_match,
          "old text not found (also tried ignoring indentation); read the file again and copy the text exactly"}}

      many ->
        {:error, {:ambiguous, length(many), Enum.map(Enum.take(many, 10), &(&1 + 1))}}
    end
  end

  defp norm(line), do: line |> String.trim() |> String.replace(~r/\s+/, " ")

  # --- io ----------------------------------------------------------------------

  defp read(abs, path) do
    case File.read(abs) do
      {:ok, text} -> {:ok, text}
      {:error, :enoent} -> {:error, {:not_found, path}}
      {:error, reason} -> {:error, {:read_failed, reason}}
    end
  end

  @doc false
  def check_digest(_text, nil), do: :ok
  def check_digest(_text, ""), do: :ok

  def check_digest(text, expected) do
    current = Kit.digest(text)

    if current == expected,
      do: :ok,
      else:
        {:error,
         {:stale_file, "the file changed since it was read (digest mismatch); read it again"}}
  end

  @doc false
  def atomic_write(abs, content) do
    tmp = abs <> ".kit-#{System.unique_integer([:positive])}.tmp"

    mode =
      case File.stat(abs) do
        {:ok, %File.Stat{mode: mode}} -> mode
        _ -> nil
      end

    with :ok <- File.write(tmp, content),
         :ok <- if(mode, do: File.chmod(tmp, Bitwise.band(mode, 0o7777)), else: :ok),
         :ok <- File.rename(tmp, abs) do
      :ok
    else
      {:error, reason} ->
        File.rm(tmp)
        {:error, {:write_failed, reason}}
    end
  end

  # --- reporting ---------------------------------------------------------------

  @doc false
  # The change report every kit edit returns: path, new digest, changed line
  # range, a numbered snippet and a unified diff, merged with `extra`.
  def report(rel, before, after_text, extra) do
    a = String.split(before, "\n")
    b = String.split(after_text, "\n")
    {first, last} = changed_range(a, b)

    snippet_from = max(first - @context, 1)
    snippet_to = min(last + @context, length(b))

    snippet =
      b
      |> Enum.slice((snippet_from - 1)..(snippet_to - 1)//1)
      |> Enum.with_index(snippet_from)
      |> Enum.map_join("\n", fn {line, n} -> "#{n}│#{line}" end)

    Map.merge(extra, %{
      path: rel,
      digest: Kit.digest(after_text),
      changed_lines: %{start_line: first, end_line: last},
      snippet: snippet,
      diff: unified_diff(rel, a, b)
    })
  end

  # The first and last line (1-based, in the new text) that differ.
  defp changed_range(a, b) do
    prefix = common_prefix(a, b, 0)

    suffix =
      common_prefix(Enum.reverse(Enum.drop(a, prefix)), Enum.reverse(Enum.drop(b, prefix)), 0)

    first = prefix + 1
    last = max(length(b) - suffix, first)
    {first, last}
  end

  defp common_prefix([x | a], [x | b], n), do: common_prefix(a, b, n + 1)
  defp common_prefix(_a, _b, n), do: n

  @doc false
  # A unified diff of two line lists (one hunk per changed region, #{@context}
  # lines of context), capped at #{@diff_lines} lines.
  def unified_diff(rel, a, b) do
    ops =
      a
      |> List.myers_difference(b)
      |> Enum.flat_map(fn {op, lines} -> Enum.map(lines, &{op, &1}) end)

    {annotated, _, _} =
      Enum.reduce(ops, {[], 1, 1}, fn
        {:eq, l}, {acc, i, j} -> {[{:eq, l, i, j} | acc], i + 1, j + 1}
        {:del, l}, {acc, i, j} -> {[{:del, l, i, j} | acc], i + 1, j}
        {:ins, l}, {acc, i, j} -> {[{:ins, l, i, j} | acc], i, j + 1}
      end)

    annotated = Enum.reverse(annotated) |> List.to_tuple()
    n = tuple_size(annotated)
    changed = for k <- 0..(n - 1)//1, elem(elem(annotated, k), 0) != :eq, do: k

    hunks =
      changed
      |> Enum.reduce([], fn k, acc ->
        lo = max(k - @context, 0)
        hi = min(k + @context, n - 1)

        case acc do
          [{plo, phi} | rest] when lo <= phi + 1 -> [{plo, max(phi, hi)} | rest]
          _ -> [{lo, hi} | acc]
        end
      end)
      |> Enum.reverse()

    body =
      Enum.flat_map(hunks, fn {lo, hi} ->
        items = for k <- lo..hi, do: elem(annotated, k)
        {_, _, i0, j0} = hd(items)
        olen = Enum.count(items, &(elem(&1, 0) != :ins))
        nlen = Enum.count(items, &(elem(&1, 0) != :del))

        ["@@ -#{i0},#{olen} +#{j0},#{nlen} @@"] ++
          Enum.map(items, fn
            {:eq, l, _, _} -> " " <> l
            {:del, l, _, _} -> "-" <> l
            {:ins, l, _, _} -> "+" <> l
          end)
      end)

    lines = ["--- a/#{rel}", "+++ b/#{rel}" | body]

    if length(lines) > @diff_lines,
      do:
        Enum.join(Enum.take(lines, @diff_lines), "\n") <> "\n… [diff cut at #{@diff_lines} lines]",
      else: Enum.join(lines, "\n")
  end
end
