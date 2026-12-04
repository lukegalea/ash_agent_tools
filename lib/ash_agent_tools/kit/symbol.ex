# SPDX-FileCopyrightText: 2026 ash_agent_tools contributors <https://github.com/lukegalea/ash_agent_tools>
#
# SPDX-License-Identifier: MIT

defmodule AshAgentTools.Kit.Symbol do
  @moduledoc """
  Elixir edits by symbol: replace, insert next to, or delete a module, a
  function (every clause of a name/arity), an Ash/Spark DSL entity, a
  function's `@doc`, a module's `@moduledoc`, or a module attribute,
  addressed by the `AshAgentTools.CodeSubjects` name path the read outline
  shows:

  | Symbol | Unit |
  |---|---|
  | `MyApp.Accounts` | the module (its whole `defmodule`) |
  | `MyApp.Accounts.register/2` | every clause of `register/2`, with leading comments |
  | `MyApp.User/actions/create` | a DSL entity |
  | `MyApp.Accounts.register/2@doc` | the `@doc` attribute above `register/2` |
  | `MyApp.Accounts@moduledoc` | the module's `@moduledoc` |
  | `MyApp.Accounts@timeout` | the module attribute `@timeout` (its first definition) |

  Spans come from Sourceror ranges, never line arithmetic on the text. The
  new text replaces whole lines; when it is written at column 0 it is
  re-indented to the unit's indentation. The result must parse before
  anything is written, and the write goes through
  `AshAgentTools.Kit.Validate` (format, compile gate, revert).
  """

  alias AshAgentTools.CodeSubjects.ElixirSource
  alias AshAgentTools.Kit
  alias AshAgentTools.Kit.{Edit, Validate}

  @modes ~w(replace insert_before insert_after delete)a

  @doc """
  Edits `symbol` in the Elixir file `path` under `root`.

  Options: `:mode` (`:replace` default, `:insert_before`, `:insert_after`,
  `:delete`), `:expected_digest`, `:format` and `:check` (see
  `AshAgentTools.Kit.Validate`, both default true).
  """
  @spec edit(String.t(), String.t(), String.t(), String.t() | nil, keyword()) ::
          {:ok, map()} | {:error, term()}
  def edit(root, path, symbol, new_source, opts \\ [])

  def edit(root, path, symbol, new_source, opts) when is_binary(symbol) do
    mode = mode(opts[:mode])

    with :ok <- valid_mode(mode, new_source),
         {:ok, abs, rel} <- Kit.resolve_for_write(root, path),
         {:ok, before} <- read(abs, path),
         :ok <- Edit.check_digest(before, opts[:expected_digest]),
         {:ok, unit} <- locate(before, rel, symbol),
         after_text = splice(before, unit, new_source, mode),
         :ok <- parses(after_text),
         :ok <- write(abs, after_text),
         {:ok, checked} <- Validate.after_write(root, %{rel => before}, opts) do
      final = Map.fetch!(checked.texts, rel)

      {:ok,
       Edit.report(rel, before, final, %{
         symbol: symbol,
         kind: unit.kind,
         mode: mode,
         format: checked.format,
         diagnostics: checked.diagnostics
       })}
    end
  end

  def edit(_root, _path, _symbol, _new, _opts), do: {:error, :bad_arguments}

  @doc """
  Finds `symbol` in `source`: `{:ok, %{kind, start_line, end_line, indent}}`,
  or `{:error, {:symbol_not_found, symbol, suggestions}}`.
  """
  @spec locate(String.t(), String.t(), String.t()) :: {:ok, map()} | {:error, term()}
  def locate(source, path, symbol) do
    with {:ok, units, _modules} <- extract(source, path) do
      lines = String.split(source, "\n")

      result =
        case split_attribute(symbol) do
          {owner, "doc"} -> doc_of(source, units, owner)
          {owner, "moduledoc"} -> module_attribute(source, units, owner, :moduledoc)
          {owner, attr} -> module_attribute(source, units, owner, existing_atom(attr))
          nil -> unit(units, symbol)
        end

      case result do
        {:ok, %{start_line: s} = found} ->
          {:ok, Map.put(found, :indent, indent_at(lines, found[:line] || s))}

        :error ->
          {:error, {:symbol_not_found, symbol, suggestions(units, symbol)}}
      end
    end
  end

  # --- locating -----------------------------------------------------------------

  defp extract(source, path) do
    case ElixirSource.extract(source, path) do
      {:ok, units, modules} -> {:ok, units, modules}
      {:error, message} -> {:error, {:parse_error, message}}
    end
  end

  @editable [:module, :function, :dsl_entity]

  defp unit(units, symbol) do
    case Enum.find(units, &(&1.kind in @editable and &1.name_path == symbol)) do
      nil ->
        :error

      u ->
        {:ok,
         %{kind: u.kind, start_line: u.span.start_line, end_line: u.span.end_line, line: u.line}}
    end
  end

  # "Mod.fun/2@doc" -> {"Mod.fun/2", "doc"}; "Mod@attr" -> {"Mod", "attr"}.
  defp split_attribute(symbol) do
    case Regex.run(~r/\A(.+)@([a-z_][a-zA-Z0-9_]*)\z/, symbol) do
      [_, owner, attr] -> {owner, attr}
      _ -> nil
    end
  end

  # The `@doc` directly above a function's first clause: the last `@doc`
  # that ends before the clause and after the previous function.
  defp doc_of(source, units, function_path) do
    with {:ok, fun} <- unit_of_kind(units, function_path, :function) do
      previous_end =
        units
        |> Enum.filter(&(&1.kind == :function and &1.span.end_line < fun.line))
        |> Enum.map(& &1.span.end_line)
        |> Enum.max(fn -> 0 end)

      source
      |> attribute_ranges(:doc)
      |> Enum.filter(fn {s, e} -> e < fun.line and s > previous_end end)
      |> List.last()
      |> found(:doc)
    end
  end

  # A module's own attribute (not a nested module's): the first one.
  defp module_attribute(source, units, module, name) do
    with {:ok, mod} <- unit_of_kind(units, module, :module) do
      nested =
        units
        |> Enum.filter(
          &(&1.kind == :module and &1.name_path != module and
              String.starts_with?(&1.name_path, module <> "."))
        )
        |> Enum.map(&{&1.span.start_line, &1.span.end_line})

      source
      |> attribute_ranges(name)
      |> Enum.filter(fn {s, e} ->
        s >= mod.span.start_line and e <= mod.span.end_line and
          not Enum.any?(nested, fn {ns, ne} -> s >= ns and e <= ne end)
      end)
      |> List.first()
      |> found(:attribute)
    end
  end

  # The source was parsed already, so an attribute it defines is an existing
  # atom; a name that is not cannot match (and model input never mints atoms).
  defp existing_atom(name) do
    String.to_existing_atom(name)
  rescue
    ArgumentError -> :__no_such_attribute__
  end

  defp unit_of_kind(units, path, kind) do
    case Enum.find(units, &(&1.kind == kind and &1.name_path == path)) do
      nil -> :error
      u -> {:ok, u}
    end
  end

  defp found(nil, _kind), do: :error
  defp found({s, e}, kind), do: {:ok, %{kind: kind, start_line: s, end_line: e, line: s}}

  defp attribute_ranges(source, name) do
    {:ok, ast} = Sourceror.parse_string(source)

    {_, acc} =
      Macro.prewalk(ast, [], fn
        {:@, _, [{^name, _, [_value]}]} = node, acc ->
          %{start: start, end: finish} = Sourceror.get_range(node)
          {node, [{start[:line], finish[:line]} | acc]}

        node, acc ->
          {node, acc}
      end)

    acc |> Enum.reverse() |> Enum.sort()
  end

  defp suggestions(units, symbol) do
    units
    |> Enum.filter(&(&1.kind in @editable))
    |> Enum.map(& &1.name_path)
    |> Enum.uniq()
    |> Enum.sort_by(&(-String.jaro_distance(&1, symbol)))
    |> Enum.take(8)
  end

  # --- splicing -----------------------------------------------------------------

  defp splice(source, unit, new_source, mode) do
    lines = String.split(source, "\n")
    before = Enum.take(lines, unit.start_line - 1)
    body = Enum.slice(lines, (unit.start_line - 1)..(unit.end_line - 1)//1)
    rest = Enum.drop(lines, unit.end_line)
    new = if new_source, do: reindent(new_source, unit.indent), else: []

    out =
      case mode do
        :replace -> before ++ new ++ rest
        :delete -> before ++ drop_blank_run(rest, before)
        :insert_before -> before ++ new ++ [""] ++ body ++ rest
        :insert_after -> before ++ body ++ [""] ++ new ++ rest
      end

    Enum.join(out, "\n")
  end

  # Deleting a unit leaves the blank line before it; drop one blank that
  # follows so two blanks never remain.
  defp drop_blank_run(["" | rest], before) do
    if List.last(before) in ["", nil], do: rest, else: ["" | rest]
  end

  defp drop_blank_run(rest, _before), do: rest

  # Text written at column 0 is moved to the unit's indentation; text that
  # is already indented is kept as given.
  defp reindent(text, indent) do
    lines = text |> String.trim_trailing() |> String.trim_leading("\n") |> String.split("\n")

    at_zero =
      lines
      |> Enum.reject(&(String.trim(&1) == ""))
      |> Enum.map(&(byte_size(&1) - byte_size(String.trim_leading(&1))))
      |> Enum.min(fn -> 0 end)
      |> Kernel.==(0)

    if at_zero and indent != "",
      do: Enum.map(lines, fn l -> if String.trim(l) == "", do: "", else: indent <> l end),
      else: lines
  end

  defp indent_at(lines, line) do
    text = Enum.at(lines, line - 1, "")
    String.slice(text, 0, byte_size(text) - byte_size(String.trim_leading(text)))
  end

  # --- checks and io -------------------------------------------------------------

  defp mode(nil), do: :replace
  defp mode(m) when is_atom(m), do: m
  defp mode(m) when is_binary(m), do: Enum.find(@modes, :invalid, &(Atom.to_string(&1) == m))

  defp valid_mode(:invalid, _),
    do: {:error, {:bad_mode, "mode is one of #{Enum.join(@modes, ", ")}"}}

  defp valid_mode(:delete, _), do: :ok
  defp valid_mode(_mode, text) when is_binary(text) and text != "", do: :ok

  defp valid_mode(_mode, _),
    do: {:error, {:missing_source, "new source text is required unless mode is delete"}}

  defp parses(text) do
    case Sourceror.parse_string(text) do
      {:ok, _} ->
        :ok

      {:error, {meta, message, token}} when is_list(meta) ->
        {:error,
         {:syntax_error,
          "line #{meta[:line]}: #{text_of(message)}#{text_of(token)}; nothing was written"}}

      {:error, other} ->
        {:error, {:syntax_error, "#{inspect(other)}; nothing was written"}}
    end
  end

  defp text_of(m) when is_binary(m), do: m
  defp text_of({a, b}), do: text_of(a) <> text_of(b)
  defp text_of(m), do: inspect(m)

  defp read(abs, path) do
    case File.read(abs) do
      {:ok, text} -> {:ok, text}
      {:error, :enoent} -> {:error, {:not_found, path}}
      {:error, reason} -> {:error, {:read_failed, reason}}
    end
  end

  defp write(abs, text), do: Edit.atomic_write(abs, text)
end
