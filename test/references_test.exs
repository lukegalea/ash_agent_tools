# SPDX-FileCopyrightText: 2026 ash_agent_tools contributors <https://github.com/lukegalea/ash_agent_tools>
#
# SPDX-License-Identifier: MIT

defmodule AshAgentTools.ReferencesTest do
  # Not async: the unreadable-surface test loads a module every loaded-module
  # scan would see, and purges it afterwards.
  use ExUnit.Case, async: false

  import ExUnit.CaptureIO

  alias AshAgentTools.Context
  alias AshAgentTools.Test.Journeys.Member
  alias AshAgentTools.Test.References.Domain
  alias AshAgentTools.Test.References.StrangledWidget
  alias AshAgentTools.Test.References.Widget

  doctest AshAgentTools.Context, only: [references_for: 3]

  defp extensions(resource, kind, name) do
    refs = Context.references_for(resource, kind, name)
    assert refs.unreadable == []
    Enum.map(refs.extensions, &{&1.kind, &1.module, &1.name})
  end

  defp line_of(file, fragment) do
    file
    |> File.read!()
    |> String.split("\n")
    |> Enum.find_index(&String.contains?(&1, fragment))
    |> Kernel.+(1)
  end

  describe "existing kinds" do
    test "keep their shape for an attribute" do
      refs = Context.references_for(Widget, :attribute, :name)

      assert refs.actions == [%{name: :create, type: :create}, %{name: :rename, type: :update}]
      assert refs.code_interfaces == []
      assert refs.relationships == []
    end

    test "keep their shape for an action" do
      refs = Context.references_for(AshAgentTools.Test.Post, :action, :create)

      assert refs.actions == []
      assert refs.relationships == []
      assert is_list(refs.code_interfaces)
    end

    test "the safe-delete gate reads the first three groups and the extension references" do
      refs = Context.references_for(Widget, :attribute, :label)
      list = AshAgentTools.Edit.Support.references_list(refs)

      assert %{name: :create, type: :create} in list
      assert Enum.any?(list, &(&1[:kind] == :json_api_field))
    end
  end

  describe "A2UI" do
    test "a table column showing the field" do
      assert extensions(Member, :attribute, :email) == [{:a2ui_column, Member, "people"}]
    end

    test "a table reading the action and a row action running one" do
      assert extensions(Member, :action, :read) == [{:a2ui_table, Member, "people"}]

      assert extensions(Member, :action, :deactivate) ==
               [{:a2ui_row_action, Member, "people.deactivate"}]
    end

    test "carries the surface's source location" do
      [entry] = Context.references_for(Member, :attribute, :status).extensions
      assert entry.source.file =~ "test/support/journeys/member.ex"
      assert entry.source.line == line_of("test/support/journeys/member.ex", "a2ui do")
    end

    test "a surface that cannot be read is reported as unreadable, not as no references" do
      [{module, _}] =
        Code.compile_string("""
        defmodule AshAgentTools.Test.References.BrokenSurface do
          def spark_is, do: AshA2ui.Standalone
          def spark_dsl_config, do: raise("not a surface")
        end
        """)

      on_exit(fn ->
        :code.purge(module)
        :code.delete(module)
      end)

      refs = Context.references_for(Member, :attribute, :email)

      assert {:a2ui_column, Member, "people"} in Enum.map(
               refs.extensions,
               &{&1.kind, &1.module, &1.name}
             )

      assert [%{extension: :a2ui, module: ^module, error: error}] = refs.unreadable
      assert is_binary(error)
    end
  end

  describe "JSON:API" do
    test "a resource option naming the field" do
      assert extensions(Widget, :attribute, :name) == [{:json_api_field, Widget, :default_fields}]
    end

    test "resource and domain routes running the action" do
      assert {:json_api_route, Widget, :post} in extensions(Widget, :action, :create)
      assert {:json_api_route, Domain, :index} in extensions(Widget, :action, :read)
    end

    test "carries the option's source location" do
      [entry] = Context.references_for(Widget, :attribute, :name).extensions
      assert entry.source.line == line_of("test/support/references/widget.ex", "default_fields")
    end
  end

  describe "GraphQL" do
    test "a resource option naming the field" do
      assert extensions(Widget, :attribute, :secret) == [{:graphql_field, Widget, :hide_fields}]
    end

    test "a resource mutation and a domain query running the action" do
      assert {:graphql_mutation, Widget, :create_widget} in extensions(Widget, :action, :create)
      assert {:graphql_query, Domain, :list_widgets} in extensions(Widget, :action, :read)
    end
  end

  describe "ash_ai" do
    test "a domain tool running the action, and loading the field" do
      assert {:ash_ai_tool, Domain, :list_widgets} in extensions(Widget, :action, :read)
      assert {:ash_ai_tool, Domain, :list_widgets} in extensions(Widget, :attribute, :label)
    end

    test "carries the tool's source location" do
      entry =
        Widget
        |> Context.references_for(:action, :read)
        |> Map.fetch!(:extensions)
        |> Enum.find(&(&1.kind == :ash_ai_tool))

      assert entry.source.line ==
               line_of("test/support/references/domain.ex", "tool(:list_widgets")
    end
  end

  describe "strangler" do
    test "a mapping and a key populating the field" do
      assert extensions(StrangledWidget, :attribute, :name) ==
               [{:strangler_mapping, StrangledWidget, :name}]

      assert extensions(StrangledWidget, :attribute, :id) ==
               [{:strangler_key, StrangledWidget, :id}]
    end
  end

  describe "missing extensions and unknown input" do
    test "a resource with none of the extensions gives no entries" do
      assert extensions(AshAgentTools.Test.Post, :attribute, :title) == []
      assert extensions(AshAgentTools.Test.Post, :action, :create) == []
    end

    test "a field nothing refers to gives no entries" do
      assert extensions(Widget, :attribute, :unreferenced) == []
    end

    test "a module that is not a resource gives empty groups, not an error" do
      assert Context.references_for(String, :attribute, :x) == %{
               actions: [],
               code_interfaces: [],
               relationships: [],
               extensions: [],
               unreadable: []
             }
    end

    test "a kind that is neither a field nor an action has no extension entries" do
      assert Context.references_for(Widget, :identity, :name).extensions == []
    end
  end

  describe "mix ash_agent.references" do
    defp run_task(args) do
      Mix.Task.reenable("ash_agent.references")
      capture_io(fn -> Mix.Tasks.AshAgent.References.run(args) end)
    end

    test "prints the references for a field" do
      output = run_task(["AshAgentTools.Test.References.Widget", "secret", "--kind", "attribute"])
      json = Jason.decode!(output)

      assert json["kind"] == "attribute"
      assert json["name"] == "secret"

      assert [%{"kind" => "graphql_field", "name" => "hide_fields", "source" => %{"line" => _}}] =
               json["references"]["extensions"]

      assert json["references"]["unreadable"] == []
    end

    test "an action, with --kind" do
      output = run_task(["AshAgentTools.Test.References.Widget", "rename", "--kind", "action"])
      assert Jason.decode!(output)["kind"] == "action"
    end

    test "an unknown name is an error with suggestions, not an empty answer" do
      assert {:error, %{error: error, did_you_mean: ["label"]}} =
               Mix.Tasks.AshAgent.References.resolve(
                 "AshAgentTools.Test.References.Widget",
                 "lable",
                 nil
               )

      assert error =~ "no field or action named lable"
    end

    test "an unknown resource is an error" do
      assert {:error, %{error: error}} =
               Mix.Tasks.AshAgent.References.resolve(
                 "AshAgentTools.Test.NoSuchThing",
                 "name",
                 nil
               )

      assert error =~ "not a loaded Ash resource"
    end

    test "an unknown kind is an error" do
      assert {:error, %{error: "unknown --kind field"}} =
               Mix.Tasks.AshAgent.References.resolve(
                 "AshAgentTools.Test.References.Widget",
                 "name",
                 "field"
               )
    end

    test "a name of the wrong kind is an error" do
      assert {:error, %{error: error}} =
               Mix.Tasks.AshAgent.References.resolve(
                 "AshAgentTools.Test.References.Widget",
                 "name",
                 "action"
               )

      assert error =~ "no action named name"
    end

    test "a name that is both a field and an action needs --kind" do
      widget = "AshAgentTools.Test.References.Widget"

      assert {:error, %{error: error, kinds: [:attribute, :action]}} =
               Mix.Tasks.AshAgent.References.resolve(widget, "secret", nil)

      assert error =~ "pass --kind"

      assert {:ok, Widget, :action, :secret} =
               Mix.Tasks.AshAgent.References.resolve(widget, "secret", "action")
    end

    test "the task exits non-zero with a JSON error on stdout" do
      output =
        capture_io(fn ->
          Mix.Task.reenable("ash_agent.references")

          assert catch_exit(
                   Mix.Tasks.AshAgent.References.run([
                     "AshAgentTools.Test.References.Widget",
                     "nope"
                   ])
                 ) == {:shutdown, 1}
        end)

      assert %{"is_error?" => true, "error" => _} = Jason.decode!(output)
    end
  end
end
