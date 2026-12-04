# SPDX-FileCopyrightText: 2026 ash_agent_tools contributors <https://github.com/lukegalea/ash_agent_tools>
#
# SPDX-License-Identifier: MIT

defmodule AshAgentTools.ExtensionReferences do
  @moduledoc false
  # The references to a resource's field or action that other Spark
  # extensions declare: A2UI surfaces, JSON:API, GraphQL, ash_ai tools and
  # strangler mappings. Backs the `extensions` and `unreadable` groups of
  # `AshAgentTools.Context.references_for/3`.
  #
  # Each extension is detected by its module being in a resource's or
  # domain's `Spark.extensions/1`, and read through Spark's DSL state (A2UI
  # through `AshA2ui.Manifest`, the projection its own tooling uses). None of
  # the extension packages is called at compile time, so a host without one
  # simply gets no entries for it. A reader that raises is not dropped: it is
  # reported in `unreadable`, so a partial answer never reads as "nothing
  # refers to this".

  alias AshAgentTools.Registry
  alias AshAgentTools.Source
  alias Spark.Dsl.Extension

  @compile {:no_warn_undefined, [AshA2ui.Manifest]}

  @field_kinds [:attribute, :relationship, :calculation, :aggregate]

  # The extension modules, by the name a reference reports. Atoms only: a
  # missing package means the module is simply never in an extensions list.
  @json_api_resource AshJsonApi.Resource
  @json_api_domain AshJsonApi.Domain
  @graphql_resource AshGraphql.Resource
  @graphql_domain AshGraphql.Domain
  @ash_ai AshAi
  @strangler AshStrangler.Resource
  @a2ui AshA2ui
  @a2ui_standalone AshA2ui.Standalone

  # Resource options that name fields, per extension.
  @json_api_field_options [
    {[:json_api], :default_fields},
    {[:json_api], :includes},
    {[:json_api], :paginated_includes},
    {[:json_api], :always_include_linkage},
    {[:json_api], :hide_fields},
    {[:json_api], :show_fields},
    {[:json_api], :field_names},
    {[:json_api, :primary_key], :keys}
  ]

  @graphql_field_options [
    {[:graphql], :hide_fields},
    {[:graphql], :show_fields},
    {[:graphql], :filterable_fields},
    {[:graphql], :sortable_fields},
    {[:graphql], :nullable_fields},
    {[:graphql], :field_names},
    {[:graphql], :attribute_types},
    {[:graphql], :attribute_input_types}
  ]

  @doc false
  @spec field_kinds() :: [atom()]
  def field_kinds, do: @field_kinds

  @doc false
  # %{extensions: [reference], unreadable: [failure]} for one symbol.
  @spec references(module(), atom(), atom()) :: %{extensions: [map()], unreadable: [map()]}
  def references(resource, kind, name) when kind in @field_kinds or kind == :action do
    target = if kind == :action, do: :action, else: :field

    {readers, discovery_failures} = readers(resource)

    results =
      Enum.map(readers, fn {extension, module, reader} ->
        guarded(extension, module, fn -> reader.(target, name) end)
      end)

    %{
      extensions:
        results |> Enum.flat_map(&ok_entries/1) |> Enum.uniq() |> Enum.sort_by(&order/1),
      unreadable: discovery_failures ++ for({:error, failure} <- results, do: failure)
    }
  end

  def references(_resource, _kind, _name), do: %{extensions: [], unreadable: []}

  # {:ok, result} or {:error, unreadable entry}: whatever a reader raises or
  # throws becomes an entry, never a silent gap.
  defp guarded(extension, module, fun) do
    {:ok, fun.()}
  rescue
    error -> {:error, unreadable(extension, module, Exception.message(error))}
  catch
    kind, reason -> {:error, unreadable(extension, module, Exception.format(kind, reason))}
  end

  defp discover(extension, fun) do
    case guarded(extension, nil, fun) do
      {:ok, modules} -> {modules, []}
      {:error, failure} -> {[], [failure]}
    end
  end

  defp ok_entries({:ok, entries}), do: entries
  defp ok_entries({:error, _}), do: []

  defp unreadable(extension, module, message),
    do: %{extension: extension, module: module, error: message}

  defp order(entry) do
    {entry.kind, Registry.module_name(entry.module), to_string(entry.name),
     (entry.source && entry.source[:line]) || 0}
  end

  # One reader per (extension, declaring module) that can refer to the
  # resource: the resource itself, every loaded domain, every A2UI surface.
  # Returns {readers, failures}: a discovery that raised is a failure too.
  defp readers(resource) do
    {domains, domain_failures} = discover(:domains, fn -> domains(resource) end)
    {surfaces, surface_failures} = discover(:a2ui, fn -> surfaces(resource) end)

    resource_readers =
      [
        {@json_api_resource, :json_api, &json_api_resource(resource, &1, &2)},
        {@graphql_resource, :graphql, &graphql_resource(resource, &1, &2)},
        {@strangler, :strangler, &strangler(resource, &1, &2)}
      ]
      |> Enum.filter(fn {extension, _, _} -> extension?(resource, extension) end)
      |> Enum.map(fn {_, name, reader} -> {name, resource, reader} end)

    domain_readers =
      for domain <- domains,
          {extension, name, reader} <- [
            {@json_api_domain, :json_api, &json_api_domain/4},
            {@graphql_domain, :graphql, &graphql_domain/4},
            {@ash_ai, :ash_ai, &ash_ai/4}
          ],
          extension?(domain, extension) do
        {name, domain, &reader.(domain, resource, &1, &2)}
      end

    surface_readers =
      for surface <- surfaces do
        {:a2ui, surface, &a2ui(surface, resource, &1, &2)}
      end

    {resource_readers ++ domain_readers ++ surface_readers, domain_failures ++ surface_failures}
  end

  defp extension?(module, extension), do: extension in Spark.extensions(module)

  # Every loaded domain, plus the resource's own (which may not be loaded
  # yet when the caller only loaded the resource).
  defp domains(resource) do
    own =
      case Ash.Resource.Info.domain(resource) do
        nil -> []
        domain -> if Code.ensure_loaded?(domain), do: [domain], else: []
      end

    Enum.uniq(own ++ Registry.list_domains())
  end

  # -- JSON:API ---------------------------------------------------------------

  defp json_api_resource(resource, :action, name) do
    resource
    |> Extension.get_entities([:json_api, :routes])
    |> routes_for(resource, name)
  end

  defp json_api_resource(resource, :field, name),
    do: option_references(resource, :json_api_field, @json_api_field_options, name)

  defp json_api_domain(domain, resource, :action, name) do
    domain
    |> Extension.get_entities([:json_api, :routes])
    |> flatten_routes()
    |> Enum.filter(&(Map.get(&1, :resource) == resource))
    |> routes_for(domain, name)
  end

  defp json_api_domain(_domain, _resource, :field, _name), do: []

  # A domain's base_route nests its routes; flatten whichever shape is stored.
  defp flatten_routes(entities) do
    Enum.flat_map(entities, fn entity ->
      case Map.get(entity, :routes) do
        routes when is_list(routes) -> flatten_routes(routes)
        _ -> [entity]
      end
    end)
  end

  defp routes_for(routes, module, name) do
    for route <- routes, name in [Map.get(route, :action), Map.get(route, :read_action)] do
      reference(:json_api_route, module, Map.get(route, :name) || Map.get(route, :type), route)
    end
  end

  # -- GraphQL ------------------------------------------------------------------

  defp graphql_resource(resource, :action, name) do
    graphql_operations(resource, resource, name)
  end

  defp graphql_resource(resource, :field, name),
    do: option_references(resource, :graphql_field, @graphql_field_options, name)

  defp graphql_domain(domain, resource, :action, name) do
    domain
    |> graphql_operations(resource, name)
    |> Enum.filter(& &1.for_resource?)
    |> Enum.map(&Map.delete(&1, :for_resource?))
  end

  defp graphql_domain(_domain, _resource, :field, _name), do: []

  # Resource-declared operations carry no `resource`; domain-declared ones
  # name theirs, and only those over this resource count.
  defp graphql_operations(module, resource, name) do
    for {path, kind} <- [
          {[:graphql, :queries], :graphql_query},
          {[:graphql, :mutations], :graphql_mutation}
        ],
        operation <- Extension.get_entities(module, path),
        name in [Map.get(operation, :action), Map.get(operation, :read_action)] do
      entry = reference(kind, module, Map.get(operation, :name), operation)

      if module == resource,
        do: entry,
        else: Map.put(entry, :for_resource?, Map.get(operation, :resource) == resource)
    end
  end

  # -- ash_ai ---------------------------------------------------------------------

  defp ash_ai(domain, resource, target, name) do
    for tool <- Extension.get_entities(domain, [:tools]),
        Map.get(tool, :resource) == resource,
        tool_references?(tool, target, name) do
      reference(:ash_ai_tool, domain, Map.get(tool, :name), tool)
    end
  end

  defp tool_references?(tool, :action, name), do: Map.get(tool, :action) == name

  defp tool_references?(tool, :field, name),
    do: name in field_names(Map.get(tool, :load)) or name in field_names(Map.get(tool, :select))

  # -- strangler --------------------------------------------------------------------

  defp strangler(_resource, :action, _name), do: []

  defp strangler(resource, :field, name) do
    for source <- Extension.get_entities(resource, [:strangler]),
        {group, kind} <- [mappings: :strangler_mapping, keys: :strangler_key],
        entity <- List.wrap(Map.get(source, group)),
        Map.get(entity, :attribute) == name do
      reference(kind, resource, name, entity)
    end
  end

  # -- A2UI ---------------------------------------------------------------------------

  # The surfaces that may show the resource: those of the resource's own
  # application (loading them), and any other loaded surface module.
  defp surfaces(resource) do
    if Code.ensure_loaded?(AshA2ui.Manifest) do
      own =
        case Application.get_application(resource) do
          nil -> []
          app -> AshA2ui.Manifest.surfaces(app)
        end

      loaded = Registry.loaded_modules_matching(&surface?/1)

      Enum.uniq(own ++ loaded)
    else
      []
    end
  end

  defp surface?(module) do
    function_exported?(module, :spark_dsl_config, 0) and
      (Spark.Dsl.is?(module, @a2ui_standalone) or
         (Spark.Dsl.is?(module, Ash.Resource) and extension?(module, @a2ui)))
  end

  defp a2ui(surface, resource, target, name) do
    manifest = AshA2ui.Manifest.for_surface(surface)
    source = section_source(surface, [:a2ui])

    entries =
      case target do
        :field ->
          for table <- manifest.tables,
              table.resource == resource,
              name in Enum.map(table.columns, & &1.name),
              do: {:a2ui_column, table.id}

        :action ->
          tables =
            for table <- manifest.tables,
                table.resource == resource,
                name in table_reads(table),
                do: {:a2ui_table, table.id}

          row_actions =
            for row_action <- manifest.row_actions,
                row_action.resource == resource,
                row_action.ash_action == name,
                do: {:a2ui_row_action, row_action.id}

          tables ++ row_actions
      end

    for {kind, id} <- entries, do: %{kind: kind, module: surface, name: id, source: source}
  end

  defp table_reads(table),
    do: [table.read_action | Enum.map(Map.get(table, :presets, []), & &1.read_action)]

  # -- shared -----------------------------------------------------------------------------

  defp option_references(module, kind, options, name) do
    for {path, option} <- options,
        name in field_names(Extension.get_opt(module, path, option, nil)) do
      source =
        Source.from_anno(Extension.get_opt_anno(module, path, option)) ||
          section_source(module, path)

      %{kind: kind, module: module, name: option, source: source}
    end
  end

  # The field names an option value mentions: a list of names, or a keyword
  # list or map keyed by name (`includes`, `field_names`). Anything else (a
  # function, or `field_names :camelize`) names no field.
  defp field_names(value) when is_list(value), do: Enum.flat_map(value, &field_name/1)
  defp field_names(value) when is_map(value), do: value |> Map.keys() |> field_names()
  defp field_names(_value), do: []

  defp field_name({name, _}) when is_atom(name), do: [name]
  defp field_name(name) when is_atom(name), do: [name]
  defp field_name(_), do: []

  defp reference(kind, module, name, entity) do
    %{
      kind: kind,
      module: module,
      name: name,
      source: Source.from_entity(entity) || Source.from_module(module)
    }
  end

  defp section_source(module, path) do
    Source.from_anno(Extension.get_section_anno(module, path)) || Source.from_module(module)
  end
end
