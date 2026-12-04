# SPDX-FileCopyrightText: 2026 ash_agent_tools contributors <https://github.com/lukegalea/ash_agent_tools>
#
# SPDX-License-Identifier: MIT

defmodule AshAgentTools.Kit.Json do
  @moduledoc """
  JSON edits by pointer (RFC 6901): a list of `set` and `delete`
  operations applied in order, then a Jason round-trip that keeps object
  key order and the file's indentation. All operations apply or none do.

  - `%{"op" => "set", "pointer" => "/a/b/0", "value" => v}`: sets a member
    or an array element (creating a missing final object member; `/-`
    appends to an array). Intermediate members must exist.
  - `%{"op" => "delete", "pointer" => "/a/b"}`: removes a member or element.

  An optional `:schema` (a root-relative path to a JSON Schema file) is
  checked after the edit with `jsv`; a violation writes nothing.
  """

  alias AshAgentTools.Kit
  alias AshAgentTools.Kit.Edit
  alias Jason.OrderedObject

  @doc """
  Applies `ops` to the JSON file `path`. Options: `:expected_digest`,
  `:schema`.
  """
  @spec edit(String.t(), String.t(), [map()], keyword()) :: {:ok, map()} | {:error, term()}
  def edit(root, path, ops, opts \\ [])

  def edit(root, path, ops, opts) when is_list(ops) and ops != [] do
    with {:ok, abs, rel} <- Kit.resolve_for_write(root, path),
         {:ok, before} <- read(abs, path),
         :ok <- Edit.check_digest(before, opts[:expected_digest]),
         {:ok, doc} <- decode(before),
         {:ok, doc} <- apply_all(doc, ops),
         :ok <- check_schema(root, doc, opts[:schema]),
         after_text = encode(doc, before),
         :ok <- Edit.atomic_write(abs, after_text) do
      {:ok, Edit.report(rel, before, after_text, %{operations: length(ops)})}
    end
  end

  def edit(_root, _path, _ops, _opts),
    do: {:error, {:no_operations, "give a non-empty list of operations"}}

  defp decode(text) do
    case Jason.decode(text, objects: :ordered_objects) do
      {:ok, doc} -> {:ok, doc}
      {:error, %Jason.DecodeError{} = e} -> {:error, {:invalid_json, Exception.message(e)}}
    end
  end

  # Keeps the file's indentation (the first indented line's leading
  # whitespace) and its trailing newline.
  defp encode(doc, before) do
    indent =
      case Regex.run(~r/\n([ \t]+)\S/, before) do
        [_, ws] -> ws
        _ -> "  "
      end

    text = Jason.encode!(doc, pretty: [indent: indent])
    if String.ends_with?(before, "\n"), do: text <> "\n", else: text
  end

  # --- operations -------------------------------------------------------------------

  defp apply_all(doc, ops) do
    ops
    |> Enum.with_index()
    |> Enum.reduce_while({:ok, doc}, fn {op, i}, {:ok, doc} ->
      case apply_op(doc, op) do
        {:ok, doc} -> {:cont, {:ok, doc}}
        {:error, reason} -> {:halt, {:error, {:operation_failed, i, reason}}}
      end
    end)
  end

  defp apply_op(doc, op) when is_map(op) do
    op = Map.new(op, fn {k, v} -> {to_string(k), v} end)

    with {:ok, tokens} <- parse_pointer(op["pointer"]) do
      case op["op"] do
        "set" when is_map_key(op, "value") -> set(doc, tokens, ordered(op["value"]))
        "set" -> {:error, "set needs a value"}
        "delete" -> delete(doc, tokens)
        other -> {:error, "unknown op #{inspect(other)} (set or delete)"}
      end
    end
  end

  defp apply_op(_doc, _op), do: {:error, "an operation is a map with op and pointer"}

  @doc false
  @spec parse_pointer(term()) :: {:ok, [String.t()]} | {:error, String.t()}
  def parse_pointer(""), do: {:ok, []}

  def parse_pointer("/" <> rest) do
    {:ok,
     rest
     |> String.split("/")
     |> Enum.map(&(&1 |> String.replace("~1", "/") |> String.replace("~0", "~")))}
  end

  def parse_pointer(other), do: {:error, "a JSON pointer starts with / (got #{inspect(other)})"}

  defp set(_doc, [], value), do: {:ok, value}

  defp set(%OrderedObject{values: values} = obj, [key], value) do
    if List.keymember?(values, key, 0),
      do: {:ok, %{obj | values: List.keystore(values, key, 0, {key, value})}},
      else: {:ok, %{obj | values: values ++ [{key, value}]}}
  end

  defp set(%OrderedObject{values: values} = obj, [key | rest], value) do
    case List.keyfind(values, key, 0) do
      {^key, child} ->
        with {:ok, child} <- set(child, rest, value),
             do: {:ok, %{obj | values: List.keystore(values, key, 0, {key, child})}}

      nil ->
        {:error, "no member #{inspect(key)}"}
    end
  end

  defp set(list, ["-"], value) when is_list(list), do: {:ok, list ++ [value]}

  defp set(list, [index | rest], value) when is_list(list) do
    with {:ok, i} <- index(index, length(list)) do
      case rest do
        [] ->
          {:ok, List.replace_at(list, i, value)}

        _ ->
          with {:ok, child} <- set(Enum.at(list, i), rest, value),
               do: {:ok, List.replace_at(list, i, child)}
      end
    end
  end

  defp set(_scalar, [token | _], _value),
    do: {:error, "cannot descend into a scalar at #{inspect(token)}"}

  defp delete(_doc, []), do: {:error, "cannot delete the whole document"}

  defp delete(%OrderedObject{values: values} = obj, [key]) do
    if List.keymember?(values, key, 0),
      do: {:ok, %{obj | values: List.keydelete(values, key, 0)}},
      else: {:error, "no member #{inspect(key)}"}
  end

  defp delete(%OrderedObject{values: values} = obj, [key | rest]) do
    case List.keyfind(values, key, 0) do
      {^key, child} ->
        with {:ok, child} <- delete(child, rest),
             do: {:ok, %{obj | values: List.keystore(values, key, 0, {key, child})}}

      nil ->
        {:error, "no member #{inspect(key)}"}
    end
  end

  defp delete(list, [index]) when is_list(list) do
    with {:ok, i} <- index(index, length(list)), do: {:ok, List.delete_at(list, i)}
  end

  defp delete(list, [index | rest]) when is_list(list) do
    with {:ok, i} <- index(index, length(list)),
         {:ok, child} <- delete(Enum.at(list, i), rest),
         do: {:ok, List.replace_at(list, i, child)}
  end

  defp delete(_scalar, [token | _]),
    do: {:error, "cannot descend into a scalar at #{inspect(token)}"}

  defp index(token, size) do
    case Integer.parse(token) do
      {i, ""} when i >= 0 and i < size -> {:ok, i}
      _ -> {:error, "array index #{inspect(token)} out of range (size #{size})"}
    end
  end

  # Values from the caller are plain maps; keep objects ordered (sorted keys
  # for a fresh object, which is deterministic).
  defp ordered(%OrderedObject{} = obj), do: obj

  defp ordered(map) when is_map(map) do
    %OrderedObject{
      values: map |> Enum.map(fn {k, v} -> {to_string(k), ordered(v)} end) |> Enum.sort()
    }
  end

  defp ordered(list) when is_list(list), do: Enum.map(list, &ordered/1)
  defp ordered(other), do: other

  # --- schema -----------------------------------------------------------------------

  defp check_schema(_root, _doc, nil), do: :ok

  defp check_schema(root, doc, schema_path) do
    with {:ok, abs, _} <- Kit.resolve(root, schema_path),
         {:ok, text} <- File.read(abs),
         {:ok, schema} <- Jason.decode(text) do
      validate(plain(doc), schema)
    else
      {:error, %Jason.DecodeError{} = e} -> {:error, {:invalid_schema, Exception.message(e)}}
      {:error, reason} -> {:error, {:schema_unreadable, reason}}
    end
  end

  defp validate(data, schema) do
    if Code.ensure_loaded?(JSV) do
      jsv = JSV

      with {:ok, root} <- jsv.build(schema),
           {:ok, _} <- jsv.validate(data, root) do
        :ok
      else
        {:error, e} ->
          {:error, {:schema_violation, schema_message(jsv, e)}}
      end
    else
      {:error, {:schema_unavailable, "schema checks need the jsv package"}}
    end
  end

  defp schema_message(jsv, e) do
    case e do
      %{__exception__: true} = ex ->
        try do
          ex |> jsv.normalize_error() |> Jason.encode!() |> String.slice(0, 2000)
        rescue
          _ -> Exception.message(ex)
        end

      other ->
        inspect(other)
    end
  end

  defp plain(%OrderedObject{values: values}), do: Map.new(values, fn {k, v} -> {k, plain(v)} end)
  defp plain(list) when is_list(list), do: Enum.map(list, &plain/1)
  defp plain(other), do: other

  defp read(abs, path) do
    case File.read(abs) do
      {:ok, text} -> {:ok, text}
      {:error, :enoent} -> {:error, {:not_found, path}}
      {:error, reason} -> {:error, {:read_failed, reason}}
    end
  end
end
