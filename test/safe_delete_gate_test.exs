# SPDX-FileCopyrightText: 2026 ash_agent_tools contributors <https://github.com/lukegalea/ash_agent_tools>
#
# SPDX-License-Identifier: MIT

defmodule AshAgentTools.SafeDeleteGateTest do
  # Not async: one test loads a module every loaded-module scan would see,
  # and purges it afterwards.
  use ExUnit.Case, async: false

  alias AshAgentTools.Edit.Support
  alias AshAgentTools.Test.Journeys.Member
  alias AshAgentTools.Test.References.Widget

  defp resolved(module, kind, name),
    do: %{
      module: %{module: module},
      symbol: %{kind: kind, name: name},
      name_path: "#{inspect(module)}/#{kind}/#{name}"
    }

  defp gate(module, kind, name),
    do: Support.check_references(:safe_delete_entity, resolved(module, kind, name))

  test "an attribute only an extension declaration names is referenced" do
    # :secret is named only by the GraphQL hide_fields option
    assert {:error, %{error: "has_references", references: references}} =
             gate(Widget, :attribute, :secret)

    assert Enum.any?(references, &(&1[:kind] == :graphql_field))
  end

  test "an attribute nothing names still passes" do
    assert :ok = gate(Widget, :attribute, :unreferenced)
  end

  test "a declaration that could not be read is unknown, and the delete is refused" do
    [{module, _}] =
      Code.compile_string("""
      defmodule AshAgentTools.Test.SafeDelete.BrokenSurface do
        def spark_is, do: AshA2ui.Standalone
        def spark_dsl_config, do: raise("not a surface")
      end
      """)

    on_exit(fn ->
      :code.purge(module)
      :code.delete(module)
    end)

    assert {:error, %{error: "references_unknown", unreadable: [%{module: ^module}]}} =
             gate(Widget, :attribute, :unreferenced)
  end

  test "a resource whose own declarations cannot be read is refused, never passed" do
    [{module, _}] =
      Code.compile_string("""
      defmodule AshAgentTools.Test.SafeDelete.BrokenResource do
        def spark_is, do: Ash.Resource
        def spark_dsl_config, do: raise("not readable")
      end
      """)

    on_exit(fn ->
      :code.purge(module)
      :code.delete(module)
    end)

    assert {:error, %{error: "references_unknown", unreadable: unreadable}} =
             gate(module, :attribute, :title)

    assert Enum.any?(unreadable, &(&1.extension == :ash and &1.module == module))
  end

  test "the refusals are JSON-encodable" do
    {:error, report} = gate(Member, :attribute, :email)
    assert is_binary(Jason.encode!(report))
  end
end
