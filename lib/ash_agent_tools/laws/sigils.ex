# SPDX-FileCopyrightText: 2026 ash_agent_tools contributors <https://github.com/lukegalea/ash_agent_tools>
#
# SPDX-License-Identifier: MIT

defmodule AshAgentTools.Laws.Sigils do
  @moduledoc """
  The `:span` scanner for law #10's word-list sigils: `~w(... \#{x} ...)a`.

  The lowercase `~w` sigil interpolates, and its `a` modifier turns every
  word into an atom, so an interpolated `~w(...)a` builds atoms from runtime
  values just as `String.to_atom/1` does. `~W(...)a` does not interpolate and
  `~w(foo bar)a` interpolates nothing: neither is a hit.

  The scan is a small hand-written lexer over the text, not a parser:

    * every delimiter Elixir allows: `()`, `[]`, `{}`, `<>`, `||`, `//`,
      `""`, `''`, and the heredoc forms `~w\"\"\"` and `~w'''`
    * a sigil may span lines; the hit is the line the sigil opens on
    * `\\` escapes the next character, so `\\\#{` is not an interpolation and
      an escaped closing delimiter does not close the sigil
    * inside `\#{...}` braces nest and a double-quoted string is skipped, so a
      closing delimiter or a `}` there does not end the sigil early
    * a sigil that has not closed within 100 lines is dropped, not reported

  It does not know about strings or comments around the sigil: `~w(...)a`
  written inside a string or a comment is read as code, as every other
  line detector reads it (`ignore_comments: true` blanks comments first).
  """

  @max_lines 100

  @pairs %{?( => ?), ?[ => ?], ?{ => ?}, ?< => ?>, ?| => ?|, ?/ => ?/, ?" => ?", ?' => ?'}

  @doc """
  The interpolated `~w(...)a` sigils in `lines`, as `{first, last}` pairs of
  0-based line indexes: the line the sigil opens on and the line its `a`
  modifier is on.
  """
  @spec atom_word_lists([String.t()]) :: [{non_neg_integer(), non_neg_integer()}]
  def atom_word_lists(lines) when is_list(lines) do
    lines
    |> Enum.join("\n")
    |> scan(0, [])
  end

  defp scan(<<>>, _line, acc), do: Enum.reverse(acc)

  defp scan(<<"~w", rest::binary>>, line, acc) do
    case sigil(rest, line) do
      {:hit, last, after_sigil} -> scan(after_sigil, last, [{line, last} | acc])
      :none -> scan(rest, line, acc)
    end
  end

  defp scan(<<?\n, rest::binary>>, line, acc), do: scan(rest, line + 1, acc)
  defp scan(<<_, rest::binary>>, line, acc), do: scan(rest, line, acc)

  defp sigil(<<q, q, q, rest::binary>>, line) when q in [?", ?'],
    do: body(rest, {:heredoc, <<q, q, q>>}, %{start: line, line: line, interp?: false})

  defp sigil(<<open, rest::binary>>, line) when is_map_key(@pairs, open),
    do: body(rest, Map.fetch!(@pairs, open), %{start: line, line: line, interp?: false})

  defp sigil(_rest, _line), do: :none

  # The sigil's body, outside any interpolation.
  defp body(_rest, _close, %{line: line, start: start}) when line - start > @max_lines,
    do: :none

  defp body(<<>>, _close, _state), do: :none

  defp body(<<?\\, ?\n, rest::binary>>, close, state),
    do: body(rest, close, %{state | line: state.line + 1})

  defp body(<<?\\, _escaped, rest::binary>>, close, state), do: body(rest, close, state)

  defp body(<<"\#{", rest::binary>>, close, state) do
    case interpolation(rest, 1, state.line) do
      {rest, line} -> body(rest, close, %{state | line: line, interp?: true})
      :none -> :none
    end
  end

  defp body(<<?\n, rest::binary>>, {:heredoc, terminator} = close, state) do
    state = %{state | line: state.line + 1}

    case skip_blanks(rest) do
      <<^terminator::binary-size(3), after_close::binary>> -> closed(after_close, state)
      _ -> body(rest, close, state)
    end
  end

  defp body(<<?\n, rest::binary>>, close, state),
    do: body(rest, close, %{state | line: state.line + 1})

  defp body(<<close, rest::binary>>, close, state) when is_integer(close),
    do: closed(rest, state)

  defp body(<<_, rest::binary>>, close, state), do: body(rest, close, state)

  defp skip_blanks(<<c, rest::binary>>) when c in [?\s, ?\t], do: skip_blanks(rest)
  defp skip_blanks(rest), do: rest

  # After the closing delimiter: a hit when the sigil interpolated and its
  # modifier is `a`.
  defp closed(<<?a, rest::binary>>, %{interp?: true, line: line}) do
    if word_continues?(rest), do: :none, else: {:hit, line, rest}
  end

  defp closed(_rest, _state), do: :none

  defp word_continues?(<<c, _::binary>>)
       when c in ?a..?z or c in ?A..?Z or c in ?0..?9 or c in [?_, ??, ?!],
       do: true

  defp word_continues?(_), do: false

  # Inside `#{...}`: returns the text after the closing brace and the line it
  # is on, or `:none` when the interpolation never closes.
  defp interpolation(<<>>, _depth, _line), do: :none
  defp interpolation(<<?}, rest::binary>>, 1, line), do: {rest, line}
  defp interpolation(<<?}, rest::binary>>, depth, line), do: interpolation(rest, depth - 1, line)
  defp interpolation(<<?{, rest::binary>>, depth, line), do: interpolation(rest, depth + 1, line)
  defp interpolation(<<?\n, rest::binary>>, depth, line), do: interpolation(rest, depth, line + 1)

  defp interpolation(<<?\\, ?\n, rest::binary>>, depth, line),
    do: interpolation(rest, depth, line + 1)

  defp interpolation(<<?\\, _escaped, rest::binary>>, depth, line),
    do: interpolation(rest, depth, line)

  defp interpolation(<<?", rest::binary>>, depth, line) do
    case string(rest, line) do
      {rest, line} -> interpolation(rest, depth, line)
      :none -> :none
    end
  end

  defp interpolation(<<_, rest::binary>>, depth, line), do: interpolation(rest, depth, line)

  # A double-quoted string inside an interpolation; its own interpolations
  # are skipped as text, which is enough to find its closing quote.
  defp string(<<>>, _line), do: :none
  defp string(<<?", rest::binary>>, line), do: {rest, line}
  defp string(<<?\\, ?\n, rest::binary>>, line), do: string(rest, line + 1)
  defp string(<<?\\, _escaped, rest::binary>>, line), do: string(rest, line)
  defp string(<<?\n, rest::binary>>, line), do: string(rest, line + 1)
  defp string(<<_, rest::binary>>, line), do: string(rest, line)
end
