# SPDX-FileCopyrightText: 2026 ash_agent_tools contributors <https://github.com/lukegalea/ash_agent_tools>
#
# SPDX-License-Identifier: MIT

defmodule AshAgentTools.Diff do
  @moduledoc """
  Structural diff of two semantic-manifest JSON documents, keyed on stable
  symbol ids.

  Symbol ids follow the grammar proposed in the *Spark/Ash Semantic Manifest,
  v0* RFC (§4.3): `ash:v0:<Module>#<dsl_path>/<name>` — e.g.
  `ash:v0:AshEnterprise.Accounts.Team#attributes/team_type`. Diffing by id
  turns "did my DSL change?" into set arithmetic: a symbol present only in
  the new document was **added**, only in the old one **removed**, and
  present in both but semantically different **changed**.

  What "semantically different" means follows the RFC's content definition
  (§4.4): a symbol's content is everything except `hashes`, `span`, and
  `property_spans`. Comparing that structurally — rather than trusting the
  document's hash values — means hand-authored fixtures with placeholder
  hashes diff correctly, and a moved declaration (span-only change) is
  correctly reported as *unchanged*, since moving code must not invalidate
  semantic caches.

  Works on the manifests `mix ash_agent.manifest` writes
  (`AshAgentTools.SemanticManifest`) and on hand-authored ones. A document
  whose `manifest_version` is not one this module knows is refused, never
  read as having no symbols.
  """

  # Per RFC §4.4, these carry no semantic content: spans are excluded so
  # moving a declaration does not count as a change, and hashes are excluded
  # because the structural comparison *produces* the content verdict.
  @non_content_keys ["hashes", "span", "property_spans"]

  @manifest_version AshAgentTools.SemanticManifest.manifest_version()

  @doc """
  Diffs the symbols of two semantic-manifest JSON documents.

  Returns a plain, JSON-encodable report:

    * `summary` — counts of `added`, `removed`, `changed`, `unchanged` symbols
    * `added` / `removed` — `%{id, kind, name}` references, sorted by id
    * `changed` — `%{id, kind, name, changed_fields}` entries, sorted by id,
      where `changed_fields` lists `%{field, old, new}` for every field that
      differs after ignoring `hashes`, `span`, and `property_spans`
      (a field missing on one side reports `nil` there)

  Raises `ArgumentError` when a file cannot be read, is not valid JSON, is
  not a semantic manifest (no `symbols` array, or a `manifest_version` other
  than `"0"`), or contains a symbol without a string `id` (RFC §4.3) — or
  duplicate ids.

  ## Examples

      iex> report = AshAgentTools.diff_manifest("test/fixtures/manifest_v1.json", "test/fixtures/manifest_v2.json")
      iex> report.summary
      %{added: 1, removed: 1, changed: 1, unchanged: 2}

      iex> report = AshAgentTools.diff_manifest("test/fixtures/manifest_v1.json", "test/fixtures/manifest_v2.json")
      iex> Enum.map(report.added, & &1.id)
      ["ash:v0:Example.Post#actions/publish"]

      iex> report = AshAgentTools.diff_manifest("test/fixtures/manifest_v1.json", "test/fixtures/manifest_v2.json")
      iex> changed = hd(report.changed)
      iex> {changed.id, Enum.map(changed.changed_fields, & &1.field)}
      {"ash:v0:Example.Post#attributes/title", ["constraints"]}

  """
  @spec diff_manifest(String.t(), String.t()) :: map()
  def diff_manifest(old_path, new_path) do
    old_path
    |> load_symbols!()
    |> diff_symbols(load_symbols!(new_path))
    |> Map.merge(%{old_file: old_path, new_file: new_path})
  end

  @doc """
  Diffs two symbol maps (id => symbol, as `load_symbols!/1` reads them): the
  report of `diff_manifest/2` without the file names.
  """
  @spec diff_symbols(map(), map()) :: map()
  def diff_symbols(old_symbols, new_symbols) do
    old_ids = MapSet.new(Map.keys(old_symbols))
    new_ids = MapSet.new(Map.keys(new_symbols))

    added_ids = new_ids |> MapSet.difference(old_ids) |> MapSet.to_list() |> Enum.sort()
    removed_ids = old_ids |> MapSet.difference(new_ids) |> MapSet.to_list() |> Enum.sort()
    common_ids = old_ids |> MapSet.intersection(new_ids) |> MapSet.to_list() |> Enum.sort()

    added = Enum.map(added_ids, &symbol_ref(Map.fetch!(new_symbols, &1)))
    removed = Enum.map(removed_ids, &symbol_ref(Map.fetch!(old_symbols, &1)))

    changed =
      for id <- common_ids,
          changes = content_changes(Map.fetch!(old_symbols, id), Map.fetch!(new_symbols, id)),
          changes != [] do
        new_symbols |> Map.fetch!(id) |> symbol_ref() |> Map.put(:changed_fields, changes)
      end

    %{
      summary: %{
        added: length(added),
        removed: length(removed),
        changed: length(changed),
        unchanged: length(common_ids) - length(changed)
      },
      added: added,
      removed: removed,
      changed: changed
    }
  end

  # -- document loading ---------------------------------------------------

  @doc """
  The symbols of the semantic manifest at `path`, by id. Raises
  `ArgumentError` as `diff_manifest/2` does.
  """
  @spec load_symbols!(String.t()) :: %{String.t() => map()}
  def load_symbols!(path) do
    case File.read(path) do
      {:ok, contents} ->
        case Jason.decode(contents) do
          {:ok, document} ->
            symbols!(document, path)

          {:error, reason} ->
            raise ArgumentError,
                  "#{inspect(path)} is not valid JSON: #{Exception.message(reason)}"
        end

      {:error, reason} ->
        raise ArgumentError,
              "cannot read semantic manifest #{inspect(path)}: #{:file.format_error(reason)}"
    end
  end

  @doc """
  The symbols of a decoded semantic manifest, by id; `label` names it in
  errors. Raises `ArgumentError` as `load_symbols!/1` does.
  """
  @spec symbols!(term(), String.t()) :: %{String.t() => map()}
  def symbols!(%{"manifest_version" => @manifest_version, "symbols" => symbols}, label)
      when is_list(symbols) do
    Enum.reduce(symbols, %{}, fn symbol, acc ->
      ensure_symbol!(label, symbol)
      id = Map.fetch!(symbol, "id")

      if Map.has_key?(acc, id) do
        raise ArgumentError, "#{label}: duplicate symbol id #{inspect(id)}"
      end

      Map.put(acc, id, symbol)
    end)
  end

  def symbols!(%{"symbols" => symbols} = document, label) when is_list(symbols) do
    raise ArgumentError,
          "#{inspect(label)} is a semantic manifest of an unknown version " <>
            "(manifest_version #{inspect(document["manifest_version"])}; " <>
            "this tool reads #{inspect(@manifest_version)})"
  end

  def symbols!(_document, label) do
    raise ArgumentError,
          "#{inspect(label)} is not a semantic manifest: no \"symbols\" array" <>
            " (see the RFC's manifest shape, §4.1)"
  end

  defp ensure_symbol!(_path, %{"id" => id}) when is_binary(id), do: :ok

  defp ensure_symbol!(path, other) do
    raise ArgumentError,
          "#{inspect(path)}: symbol without a string \"id\" (RFC §4.3 id grammar): #{inspect(other)}"
  end

  # -- content comparison ---------------------------------------------------

  defp symbol_ref(symbol) do
    %{id: symbol["id"], kind: symbol["kind"], name: symbol["name"]}
  end

  defp content_changes(old_symbol, new_symbol) do
    old_content = Map.drop(old_symbol, @non_content_keys)
    new_content = Map.drop(new_symbol, @non_content_keys)

    fields =
      (Map.keys(old_content) ++ Map.keys(new_content))
      |> Enum.uniq()
      |> Enum.sort()

    Enum.flat_map(fields, fn field ->
      old_value = Map.get(old_content, field)
      new_value = Map.get(new_content, field)

      if old_value == new_value do
        []
      else
        [%{field: field, old: old_value, new: new_value}]
      end
    end)
  end
end
