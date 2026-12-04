# SPDX-FileCopyrightText: 2026 ash_agent_tools contributors <https://github.com/lukegalea/ash_agent_tools>
#
# SPDX-License-Identifier: MIT

defmodule AshAgentTools.SemanticManifest do
  @moduledoc """
  The semantic manifest of a compiled application: one JSON document whose
  symbols are its Ash resources, actions and policies, its A2UI surfaces and
  their row actions, and its declared journeys with what each references.

  Symbols follow the *Spark/Ash Semantic Manifest, v0* RFC: ids use its
  grammar (`ash:v0:<Module>#<dsl_path>/<name>`, §4.3), and each symbol carries
  its three digests (`identity`, `shape`, `content`, §4.4), each the
  truncated SHA-256 of the canonical JSON (keys sorted, no whitespace) of what
  it covers. The document is app-scoped, which is the merge of per-module
  documents §3.4 describes, and has no spans: two builds of the same compiled
  code are byte-identical. `hashes.manifest` is the digest of the document
  without its `hashes`.

  `AshAgentTools.diff_manifest/2` diffs two of them, and
  `AshAgentTools.JourneyImpact.touched/2` names the journeys a change between
  two of them touches.

  ## Symbols

    * `resource` (`ash:v0:M#resource`): `module`, `domain`, `data_layer`,
      `authorizers`, `primary_key`.
    * `action` (`ash:v0:M#actions/NAME`; a second action of the same name is
      `NAME:1`, with `id_stability: "ordinal"`): `action_type`, `primary`, `accept`,
      `arguments` (name, type, constraints, allow_nil), `steps` (the modules
      of its changes, validations and preparations, in order) and `run` (a
      generic or manual action's implementation module).
    * `policy` (`ash:v0:M#policies/N`, `id_stability: "ordinal"`): its shape,
      not its evaluation: `bypass`, `description`, `access_type`,
      `condition` and `checks`, each check as its type, module and
      description. A policy group nests its `policies`.
    * `attribute` (`ash:v0:M#attributes/NAME`): `type`, `constraints`,
      `allow_nil`, `public`, `writable`, `primary_key`, `sensitive`,
      `generated`, and `has_default` (whether there is a default, never its
      value).
    * `relationship` (`ash:v0:M#relationships/NAME`): `type`, `destination`,
      `source_attribute`, `destination_attribute`, `through`, `public`,
      `allow_nil`.
    * `calculation` (`ash:v0:M#calculations/NAME`): `type`, `constraints`,
      `calculation` (its expression, or its module), `arguments` (names),
      `public`.
    * `aggregate` (`ash:v0:M#aggregates/NAME`): `aggregate_kind`, `relationship_path`,
      `field`, `filter`, `public`.
    * `a2ui_surface` (`ash:v0:UI#a2ui/SURFACE_ID`): the surface's
      `AshA2ui.Manifest`, with its row actions by id, and `references`: the
      read actions whose records its tables show. Present when ash_a2ui is
      loaded.
    * `a2ui_row_action` (`ash:v0:UI#a2ui/SURFACE_ID/row_actions/ID`): the row
      action's manifest entry, and `references`: the action it runs.
    * `journey` (`ash:v0:J#journeys/ID`): `version`, `kind`, `locales`, the
      declaration's hash, the `surfaces` it opens, lands on or acts on (with
      the UI module and surface symbol of each A2UI one), and `references`:
      the surface, row action, action and resource symbols it depends on.
      Those are the surfaces it walks; every row action of a table it shows
      (a figure frames it, or it takes a row action on it), since each
      draws a button there; and for each row action it takes and each form
      it submits, the Ash action and resource that run it.
      Present when ash_journeys is loaded and journeys are configured.

  Building raises `ArgumentError` when something a symbol depends on cannot be
  read (a journey whose row action is gone, an ash_journeys too old to index
  journeys): a manifest that leaves a thing out would read as "no impact".
  """

  @compile {:no_warn_undefined,
            [
              AshA2ui.Manifest,
              AshJourneys.Index,
              AshJourneys.Info,
              AshJourneys.Lock
            ]}

  @manifest_version "0"

  @doc "The version of the manifest layer this module emits (RFC §3.3)."
  @spec manifest_version() :: String.t()
  def manifest_version, do: @manifest_version

  @doc """
  The semantic manifest of `otp_app`, as JSON data (string keys). Its symbols
  are sorted by id.
  """
  @spec build(atom()) :: map()
  def build(otp_app) when is_atom(otp_app) do
    _ = Application.load(otp_app)
    modules = app_modules(otp_app)

    surfaces = surfaces(otp_app)
    journeys = journeys()

    resources =
      (Enum.filter(modules, &resource?/1) ++
         domain_resources(otp_app) ++ referenced_resources(surfaces, journeys))
      |> Enum.uniq()
      |> Enum.sort()

    symbols =
      Enum.flat_map(resources, &resource_symbols/1) ++
        Enum.flat_map(surfaces, &surface_symbols/1) ++
        Enum.map(journeys, &journey_symbol(&1, surfaces))

    duplicates = symbols |> Enum.frequencies_by(& &1["id"]) |> Enum.filter(&(elem(&1, 1) > 1))

    if duplicates != [] do
      raise ArgumentError,
            "two symbols share an id: #{Enum.map_join(duplicates, ", ", &elem(&1, 0))}"
    end

    document = %{
      "manifest_version" => @manifest_version,
      "ash_schema_version" => Ash.Info.Manifest.schema_version(),
      "emitter" => %{"name" => "ash_agent_tools", "version" => emitter_version()},
      "scope" => "app",
      "app" => Atom.to_string(otp_app),
      "symbols" => Enum.sort_by(symbols, & &1["id"])
    }

    Map.put(document, "hashes", %{"manifest" => digest(document)})
  end

  @doc """
  The canonical JSON of a manifest (or any JSON data): object keys sorted, no
  insignificant whitespace (RFC §7.2). The digests are taken over it, and
  `mix ash_agent.manifest` writes it.
  """
  @spec canonical_json(term()) :: String.t()
  def canonical_json(data), do: data |> ordered() |> Jason.encode!()

  @doc """
  The RFC §4.4 digest of JSON data: `"sha256:"` and the first 32 hex digits of
  the SHA-256 of its canonical JSON.
  """
  @spec digest(term()) :: String.t()
  def digest(data) do
    hex = :crypto.hash(:sha256, canonical_json(data)) |> Base.encode16(case: :lower)
    "sha256:" <> binary_part(hex, 0, 32)
  end

  defp ordered(map) when is_map(map) do
    map
    |> Enum.sort_by(&elem(&1, 0))
    |> Enum.map(fn {key, value} -> {key, ordered(value)} end)
    |> Jason.OrderedObject.new()
  end

  defp ordered(list) when is_list(list), do: Enum.map(list, &ordered/1)
  defp ordered(value), do: value

  defp emitter_version do
    case Application.spec(:ash_agent_tools, :vsn) do
      nil -> "0.0.0"
      vsn -> List.to_string(vsn)
    end
  end

  # -- discovery -------------------------------------------------------------

  defp app_modules(otp_app) do
    case :application.get_key(otp_app, :modules) do
      {:ok, modules} -> Enum.sort(modules)
      :undefined -> raise ArgumentError, "#{inspect(otp_app)} is not a loaded application"
    end
  end

  defp resource?(module) do
    Code.ensure_loaded?(module) and function_exported?(module, :spark_is, 0) and
      module.spark_is() == Ash.Resource
  end

  defp domain_resources(otp_app) do
    for domain <- Application.get_env(otp_app, :ash_domains, []),
        Code.ensure_loaded?(domain),
        resource <- Ash.Domain.Info.resources(domain),
        do: resource
  end

  defp referenced_resources(surfaces, journeys) do
    for(surface <- surfaces, {resource, _read} <- surface_reads(surface), do: resource) ++
      for(surface <- surfaces, row <- surface.row_actions, do: row.resource) ++
      for({_journey, refs} <- journeys, row <- refs.row_actions, do: row.resource) ++
      for {_journey, refs} <- journeys, form <- refs.forms, do: form.resource
  end

  # -- resources, actions, policies -----------------------------------------

  defp resource_symbols(resource) do
    name = module_name(resource)

    resource_symbol =
      symbol("ash:v0:#{name}#resource", name, [], short_name(resource), "resource", %{
        "module" => name,
        "domain" => json(Ash.Resource.Info.domain(resource)),
        "data_layer" => json(Ash.DataLayer.data_layer(resource)),
        "authorizers" => json(Ash.Resource.Info.authorizers(resource)),
        "primary_key" => json(Ash.Resource.Info.primary_key(resource))
      })

    # Ash allows two actions of one name (an extension's and the resource's
    # own); the first keeps the plain id, later ones take an ordinal
    # discriminator (RFC §4.3).
    actions =
      resource
      |> Ash.Resource.Info.actions()
      |> Enum.group_by(& &1.name)
      |> Enum.sort()
      |> Enum.flat_map(fn {action_name, same_name} ->
        same_name
        |> Enum.with_index()
        |> Enum.map(fn
          {action, 0} ->
            named(name, ["actions"], Atom.to_string(action_name), "action", action_body(action))

          {action, n} ->
            name
            |> named(["actions"], "#{action_name}:#{n}", "action", action_body(action))
            |> Map.put("id_stability", "ordinal")
        end)
      end)

    policies =
      resource
      |> policies()
      |> Enum.with_index()
      |> Enum.map(fn {policy, n} ->
        named(name, ["policies"], Integer.to_string(n), "policy", policy_body(policy))
        |> Map.put("id_stability", "ordinal")
      end)

    [resource_symbol | actions ++ policies ++ field_symbols(resource, name)]
  end

  # -- fields -----------------------------------------------------------------

  defp field_symbols(resource, name) do
    Enum.map(Ash.Resource.Info.attributes(resource), &attribute_symbol(name, &1)) ++
      Enum.map(Ash.Resource.Info.relationships(resource), &relationship_symbol(name, &1)) ++
      Enum.map(Ash.Resource.Info.calculations(resource), &calculation_symbol(name, &1)) ++
      Enum.map(Ash.Resource.Info.aggregates(resource), &aggregate_symbol(name, &1))
  end

  defp attribute_symbol(module_name, attribute) do
    named(module_name, ["attributes"], Atom.to_string(attribute.name), "attribute", %{
      "type" => json(attribute.type),
      "constraints" => json(attribute.constraints),
      "allow_nil" => attribute.allow_nil?,
      "public" => attribute.public?,
      "writable" => attribute.writable?,
      "primary_key" => attribute.primary_key?,
      "sensitive" => attribute.sensitive?,
      "generated" => attribute.generated?,
      # Whether there is a default, never its value: a default can be a function
      # or a literal that says nothing about the declaration's shape.
      "has_default" => not is_nil(attribute.default)
    })
  end

  defp relationship_symbol(module_name, relationship) do
    named(module_name, ["relationships"], Atom.to_string(relationship.name), "relationship", %{
      "type" => json(relationship.type),
      "destination" => json(relationship.destination),
      "source_attribute" => json(relationship.source_attribute),
      "destination_attribute" => json(relationship.destination_attribute),
      "through" => json(Map.get(relationship, :through)),
      "public" => relationship.public?,
      "allow_nil" => Map.get(relationship, :allow_nil?)
    })
  end

  defp calculation_symbol(module_name, calculation) do
    named(module_name, ["calculations"], Atom.to_string(calculation.name), "calculation", %{
      "type" => json(calculation.type),
      "constraints" => json(calculation.constraints),
      "calculation" => calculation_body(calculation.calculation),
      "arguments" => Enum.map(calculation.arguments, &json(&1.name)),
      "public" => calculation.public?
    })
  end

  defp calculation_body({Ash.Resource.Calculation.Expression, opts}),
    do: %{"expr" => inspect(opts[:expr], limit: :infinity, printable_limit: :infinity)}

  defp calculation_body({module, _opts}), do: %{"module" => json(module)}

  defp aggregate_symbol(module_name, aggregate) do
    named(module_name, ["aggregates"], Atom.to_string(aggregate.name), "aggregate", %{
      "aggregate_kind" => json(aggregate.kind),
      "relationship_path" => json(aggregate.relationship_path),
      "field" => json(aggregate.field),
      "filter" => inspect(aggregate.filter, limit: :infinity, printable_limit: :infinity),
      "public" => aggregate.public?
    })
  end

  defp action_body(action) do
    %{
      "action_type" => json(action.type),
      "primary" => Map.get(action, :primary?, false),
      "accept" => json(Map.get(action, :accept)),
      "arguments" =>
        Enum.map(action.arguments, fn argument ->
          %{
            "name" => json(argument.name),
            "type" => json(argument.type),
            "constraints" => json(argument.constraints),
            "allow_nil" => argument.allow_nil?
          }
        end),
      "steps" =>
        Enum.map(Map.get(action, :changes, []) ++ Map.get(action, :preparations, []), &step/1),
      "run" => implementation(action)
    }
  end

  defp step(%{change: {module, _opts}}), do: module_name(module)
  defp step(%{validation: {module, _opts}}), do: module_name(module)
  defp step(%{preparation: {module, _opts}}), do: module_name(module)
  defp step(other), do: json(other)

  defp implementation(action) do
    case Map.get(action, :run) || Map.get(action, :manual) do
      {module, _opts} when is_atom(module) -> module_name(module)
      nil -> nil
      other -> json(other)
    end
  end

  defp policies(resource) do
    if Ash.Policy.Authorizer in Ash.Resource.Info.authorizers(resource),
      do: Ash.Policy.Info.policies(resource),
      else: []
  end

  defp policy_body(%Ash.Policy.PolicyGroup{} = group) do
    %{
      "group" => true,
      "condition" => Enum.map(List.wrap(group.condition), &describe_check/1),
      "policies" => Enum.map(group.policies, &policy_body/1)
    }
  end

  defp policy_body(%Ash.Policy.Policy{} = policy) do
    %{
      "bypass" => policy.bypass? == true,
      "description" => policy.description,
      "access_type" => json(policy.access_type),
      "condition" => Enum.map(List.wrap(policy.condition), &describe_check/1),
      "checks" =>
        Enum.map(policy.policies, fn
          %Ash.Policy.Check{} = check ->
            %{"type" => json(check.type)}
            |> Map.merge(describe_check({check.check_module, check.check_opts}))

          nested ->
            policy_body(nested)
        end)
    }
  end

  defp describe_check({module, opts}) do
    %{"module" => module_name(module), "check" => describe(module, opts)}
  end

  defp describe(module, opts) do
    module.describe(opts)
  rescue
    _ -> module_name(module)
  end

  # -- A2UI surfaces ----------------------------------------------------------

  defp surfaces(otp_app) do
    if Code.ensure_loaded?(AshA2ui.Manifest) do
      journey_uis =
        for {_id, journey} <- declared_journeys(),
            {_surface, ui} <- journey_uis(journey),
            ui != nil,
            do: ui

      (AshA2ui.Manifest.surfaces(otp_app) ++ journey_uis)
      |> Enum.uniq()
      |> Enum.sort()
      |> Enum.map(&AshA2ui.Manifest.for_surface/1)
    else
      []
    end
  end

  defp surface_symbols(manifest) do
    ui = module_name(manifest.module)
    surface_id = manifest.surface_id
    row_action_ids = Enum.map(manifest.row_actions, & &1.id)

    surface =
      named(ui, ["a2ui"], surface_id, "a2ui_surface", %{
        "manifest" =>
          manifest
          |> Map.drop([:module, :row_actions])
          |> Map.put(:row_actions, row_action_ids)
          |> json(),
        "references" =>
          manifest |> surface_reads() |> Enum.map(&action_id/1) |> Enum.uniq() |> Enum.sort()
      })

    row_actions =
      for row_action <- manifest.row_actions do
        named(ui, ["a2ui", surface_id, "row_actions"], row_action.id, "a2ui_row_action", %{
          "manifest" => json(row_action),
          "references" => [action_id({row_action.resource, row_action.ash_action})]
        })
      end

    [surface | row_actions]
  end

  # The {resource, read action} pairs whose records a surface's tables show.
  defp surface_reads(manifest) do
    for table <- manifest.tables,
        read <- [table.read_action | Enum.map(Map.get(table, :presets, []), & &1.read_action)],
        read != nil,
        do: {table.resource, read}
  end

  defp surface_symbol_id(manifest),
    do: "ash:v0:#{module_name(manifest.module)}#a2ui/#{manifest.surface_id}"

  # -- journeys ----------------------------------------------------------------

  defp declared_journeys do
    cond do
      not Code.ensure_loaded?(AshJourneys.Lock) ->
        []

      Application.get_env(:ash_journeys, :journeys, []) == [] ->
        []

      not Code.ensure_loaded?(AshJourneys.Index) ->
        raise ArgumentError,
              "the configured journeys cannot be indexed: this ash_journeys has no " <>
                "AshJourneys.Index; update it to a version that has"

      true ->
        case AshJourneys.Lock.declared() do
          {:ok, declared} -> Enum.sort(declared)
          {:error, problems} -> raise ArgumentError, Enum.join(problems, "; ")
        end
    end
  end

  defp journeys do
    for {id, journey} <- declared_journeys() do
      case AshJourneys.Index.references(journey) do
        {:ok, refs} ->
          {Map.put(journey, :id, id), refs}

        {:error, problems} ->
          raise ArgumentError, "journey #{id}: " <> Enum.join(problems, "; ")
      end
    end
  end

  # Each surface id the journey's IR names, with the UI module its registry
  # gives (nil for a surface that is not an A2UI one).
  defp journey_uis(%{module: module, ir: ir}) do
    registry = AshJourneys.Info.surface_registry(module)

    for surface <- AshJourneys.Index.surfaces(ir) do
      ui =
        case registry.surface(String.to_existing_atom(surface)) do
          %{ui: ui} -> ui
          nil -> nil
        end

      {surface, ui}
    end
  end

  defp journey_symbol({%{id: id, module: module, ir: ir, hash: hash} = journey, refs}, surfaces) do
    by_ui = Map.new(surfaces, &{&1.module, &1})
    uis = journey_uis(journey)

    surface_symbols =
      Map.new(uis, fn {surface, ui} -> {surface, by_ui[ui] && surface_symbol_id(by_ui[ui])} end)

    # A table the journey shows (a figure frames it, or it takes a row action
    # on it) draws every row action's button: each of them is in its figures.
    table_refs =
      for %{surface: surface, table: table} <- refs.tables,
          manifest = by_ui[Map.new(uis)[surface]],
          manifest != nil,
          row <- manifest.row_actions,
          row.table == table,
          do: "#{surface_symbols[surface]}/row_actions/#{row.id}"

    # A form a step submits runs its Ash action, on its resource (whose
    # policies the submit is checked against).
    form_refs =
      for form <- refs.forms,
          ref <- [
            action_id({form.resource, form.action}),
            "ash:v0:#{module_name(form.resource)}#resource"
          ],
          do: ref

    row_action_refs =
      for row <- refs.row_actions,
          ref <- [
            surface_symbols[row.surface] &&
              "#{surface_symbols[row.surface]}/row_actions/#{row.id}",
            action_id({row.resource, row.action}),
            "ash:v0:#{module_name(row.resource)}#resource"
          ],
          ref != nil,
          do: ref

    named(module_name(module), ["journeys"], id, "journey", %{
      "version" => ir["version"],
      "journey_kind" => ir["kind"],
      "locales" => ir["locales"],
      "declaration_hash" => hash,
      "surfaces" =>
        for {surface, ui} <- uis do
          %{"id" => surface, "ui" => json(ui), "symbol" => surface_symbols[surface]}
        end,
      "references" =>
        (Map.values(surface_symbols) ++ table_refs ++ row_action_refs ++ form_refs)
        |> Enum.reject(&is_nil/1)
        |> Enum.uniq()
        |> Enum.sort()
    })
  end

  # -- symbols and JSON -------------------------------------------------------

  defp named(module_name, dsl_path, name, kind, body) do
    id = "ash:v0:#{module_name}#" <> Enum.join(dsl_path ++ [name], "/")
    symbol(id, module_name, dsl_path, name, kind, body)
  end

  defp symbol(id, module_name, dsl_path, name, kind, body) do
    symbol =
      Map.merge(body, %{"id" => id, "kind" => kind, "name" => name, "dsl_path" => dsl_path})

    hashes = %{
      "identity" =>
        digest(%{"module" => module_name, "dsl_path" => dsl_path, "name" => name, "kind" => kind}),
      "shape" => digest(Map.drop(symbol, ["id", "name"])),
      "content" => digest(symbol)
    }

    Map.put(symbol, "hashes", hashes)
  end

  defp action_id({resource, action}), do: "ash:v0:#{module_name(resource)}#actions/#{action}"

  defp module_name(module), do: module |> Module.split() |> Enum.join(".")

  defp short_name(module), do: module |> Module.split() |> List.last()

  @doc false
  # JSON data for a DSL value: atoms as strings (modules without "Elixir."),
  # tuples as lists, structs by their inspected form (an expression, a regex),
  # functions by their inspected form. A pid, port or reference has no stable
  # form and raises.
  @spec json(term()) :: term()
  def json(nil), do: nil
  def json(value) when is_boolean(value) or is_binary(value) or is_number(value), do: value

  def json(atom) when is_atom(atom) do
    case Atom.to_string(atom) do
      "Elixir." <> name -> name
      name -> name
    end
  end

  def json(list) when is_list(list), do: Enum.map(list, &json/1)
  def json(tuple) when is_tuple(tuple), do: tuple |> Tuple.to_list() |> json()
  def json(%_{} = struct), do: inspect(struct, limit: :infinity, printable_limit: :infinity)

  def json(map) when is_map(map),
    do: Map.new(map, fn {key, value} -> {to_string(json(key)), json(value)} end)

  def json(fun) when is_function(fun), do: inspect(fun)

  def json(other),
    do: raise(ArgumentError, "#{inspect(other)} has no stable form in a semantic manifest")
end
