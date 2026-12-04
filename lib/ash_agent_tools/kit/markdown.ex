# SPDX-FileCopyrightText: 2026 ash_agent_tools contributors <https://github.com/lukegalea/ash_agent_tools>
#
# SPDX-License-Identifier: MIT

defmodule AshAgentTools.Kit.Markdown do
  @moduledoc """
  Markdown edits by section: address a section by its heading path (the
  spelling `AshAgentTools.CodeSubjects` uses, `"Setup > Postgres"`, or the
  last heading alone when it is unique) and replace its body, append or
  prepend to it, insert after it, or delete it.

  A section is its heading line and everything up to the next heading of
  the same or a higher level; fenced code is skipped, so a `#` inside a
  code block never opens a section.

  **Validated by re-parsing.** After the edit the heading tree is parsed
  again: every heading outside the edited region must still be there, in
  order, and content placed inside a section may only add headings deeper
  than the section's own. A violation writes nothing.
  """

  alias AshAgentTools.Kit
  alias AshAgentTools.Kit.Edit

  @modes ~w(replace append prepend insert_after delete)a
  @heading ~r/^(\#{1,6})\s+(.+?)\s*#*\s*$/

  @doc """
  Edits the section `heading_path` of the Markdown file `path`.

  Options: `:mode` (`:replace` default: the body, keeping the heading line;
  `:append`, `:prepend`, `:insert_after`, `:delete`: the heading and its
  body), `:expected_digest`.
  """
  @spec edit_section(String.t(), String.t(), String.t(), String.t() | nil, keyword()) ::
          {:ok, map()} | {:error, term()}
  def edit_section(root, path, heading_path, content, opts \\ [])

  def edit_section(root, path, heading_path, content, opts) when is_binary(heading_path) do
    mode = mode(opts[:mode])

    with :ok <- valid_mode(mode, content),
         {:ok, abs, rel} <- Kit.resolve_for_write(root, path),
         {:ok, before} <- read(abs, path),
         :ok <- Edit.check_digest(before, opts[:expected_digest]),
         lines = String.split(before, "\n"),
         headings = headings(lines),
         {:ok, target} <- find(headings, heading_path),
         {out, region} = splice(lines, headings, target, content, mode),
         :ok <- validate(headings, target, out, region, mode),
         after_text = keep_final_newline(before, Enum.join(out, "\n")),
         :ok <- Edit.atomic_write(abs, after_text) do
      {:ok, Edit.report(rel, before, after_text, %{section: target.path, mode: mode})}
    end
  end

  def edit_section(_root, _path, _heading, _content, _opts), do: {:error, :bad_arguments}

  @doc "The headings of `lines`: `%{index, level, title, path}` (index 0-based)."
  @spec headings([String.t()]) :: [map()]
  def headings(lines) do
    {acc, _stack, _fence} =
      lines
      |> Enum.with_index()
      |> Enum.reduce({[], [], nil}, fn {text, i}, {acc, stack, fence} ->
        trimmed = String.trim(text)

        cond do
          fence != nil ->
            {acc, stack, if(String.starts_with?(trimmed, fence), do: nil, else: fence)}

          String.starts_with?(trimmed, "```") or String.starts_with?(trimmed, "~~~") ->
            {acc, stack, String.slice(trimmed, 0, 3)}

          match = Regex.run(@heading, text) ->
            [_, hashes, title] = match
            level = String.length(hashes)
            stack = Enum.reject(stack, fn {lvl, _} -> lvl >= level end) ++ [{level, title}]
            path = Enum.map_join(stack, " > ", &elem(&1, 1))
            {[%{index: i, level: level, title: title, path: path} | acc], stack, nil}

          true ->
            {acc, stack, nil}
        end
      end)

    Enum.reverse(acc)
  end

  defp find(headings, wanted) do
    wanted = String.trim(wanted)

    case Enum.filter(headings, &(&1.path == wanted)) do
      [one] ->
        {:ok, one}

      [] ->
        case Enum.filter(headings, &(&1.title == wanted)) do
          [one] -> {:ok, one}
          [] -> {:error, {:section_not_found, wanted, Enum.map(headings, & &1.path)}}
          many -> {:error, {:ambiguous_section, wanted, Enum.map(many, & &1.path)}}
        end

      many ->
        {:error, {:ambiguous_section, wanted, Enum.map(many, & &1.path)}}
    end
  end

  # The section's last line index (inclusive): before the next heading of
  # the same or a higher level, or the end of the file.
  defp section_end(lines, headings, target) do
    next =
      Enum.find(headings, fn h -> h.index > target.index and h.level <= target.level end)

    if next, do: next.index - 1, else: length(lines) - 1
  end

  # Returns the new lines and the region (index range in the new lines)
  # that holds the edited content.
  defp splice(lines, headings, target, content, mode) do
    last = section_end(lines, headings, target)
    before = Enum.take(lines, target.index)
    heading_line = Enum.at(lines, target.index)
    body = Enum.slice(lines, (target.index + 1)..last//1)
    rest = Enum.drop(lines, last + 1)
    new = block(content)

    case mode do
      :replace ->
        section = [heading_line, ""] ++ new ++ trailing_blank(rest)
        {before ++ section ++ rest, region(before, 1, length(new) + 1)}

      :append ->
        kept = trim_trailing_blank(body)
        section = [heading_line] ++ kept ++ [""] ++ new ++ trailing_blank(rest)
        {before ++ section ++ rest, region(before, 1 + length(kept), length(new) + 1)}

      :prepend ->
        kept = trim_leading_blank(body)
        section = [heading_line, ""] ++ new ++ [""] ++ kept
        {before ++ section ++ rest, region(before, 1, length(new) + 1)}

      :insert_after ->
        kept = trim_trailing_blank(body)
        old_section = [heading_line] ++ kept ++ [""]
        added = new ++ trailing_blank(rest)
        out = before ++ old_section ++ added ++ rest
        start = length(before) + length(old_section)
        {out, start..(start + length(new) - 1)//1}

      :delete ->
        {before ++ rest, 0..-1//1}
    end
  end

  defp keep_final_newline(before, text) do
    text = String.trim_trailing(text, "\n")
    if String.ends_with?(before, "\n"), do: text <> "\n", else: text
  end

  defp region(before, offset, count) do
    start = length(before) + offset
    start..(start + count - 1)//1
  end

  defp block(nil), do: []

  defp block(content),
    do: content |> String.trim_trailing() |> String.trim_leading("\n") |> String.split("\n")

  defp trailing_blank([]), do: []
  defp trailing_blank(_rest), do: [""]

  defp trim_trailing_blank(lines),
    do: lines |> Enum.reverse() |> Enum.drop_while(&(String.trim(&1) == "")) |> Enum.reverse()

  defp trim_leading_blank(lines), do: Enum.drop_while(lines, &(String.trim(&1) == ""))

  # Re-parse: headings outside the edited region keep their order and
  # paths; headings inside it (the content's own) are deeper than the
  # section unless the content was inserted after the section.
  defp validate(old_headings, target, out, region, mode) do
    new_headings = headings(out)
    last_old = section_end_index(old_headings, target)

    expected =
      case mode do
        :delete ->
          Enum.reject(old_headings, &in_subtree?(&1, target, last_old))

        m when m in [:replace] ->
          Enum.reject(
            old_headings,
            &(in_subtree?(&1, target, last_old) and &1.index != target.index)
          )

        _ ->
          old_headings
      end

    outside = Enum.reject(new_headings, &(&1.index in region))
    added = Enum.filter(new_headings, &(&1.index in region))

    cond do
      Enum.map(outside, & &1.path) != Enum.map(expected, & &1.path) ->
        {:error,
         {:structure_changed,
          "the edit would change headings outside the section (content headings must not close it); nothing was written"}}

      mode != :insert_after and Enum.any?(added, &(&1.level <= target.level)) ->
        {:error,
         {:heading_too_shallow,
          "headings inside the section must be deeper than level #{target.level}; use insert_after to add a sibling section"}}

      true ->
        :ok
    end
  end

  defp section_end_index(headings, target) do
    case Enum.find(headings, fn h -> h.index > target.index and h.level <= target.level end) do
      nil -> :infinity
      next -> next.index - 1
    end
  end

  defp in_subtree?(h, target, last) do
    h.index >= target.index and (last == :infinity or h.index <= last)
  end

  defp mode(nil), do: :replace
  defp mode(m) when is_atom(m), do: m
  defp mode(m) when is_binary(m), do: Enum.find(@modes, :invalid, &(Atom.to_string(&1) == m))

  defp valid_mode(:invalid, _),
    do: {:error, {:bad_mode, "mode is one of #{Enum.join(@modes, ", ")}"}}

  defp valid_mode(:delete, _), do: :ok
  defp valid_mode(_mode, text) when is_binary(text) and text != "", do: :ok

  defp valid_mode(_mode, _),
    do: {:error, {:missing_content, "content is required unless mode is delete"}}

  defp read(abs, path) do
    case File.read(abs) do
      {:ok, text} -> {:ok, text}
      {:error, :enoent} -> {:error, {:not_found, path}}
      {:error, reason} -> {:error, {:read_failed, reason}}
    end
  end
end
