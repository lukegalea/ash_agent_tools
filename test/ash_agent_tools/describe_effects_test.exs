# SPDX-FileCopyrightText: 2026 ash_agent_tools contributors <https://github.com/lukegalea/ash_agent_tools>
#
# SPDX-License-Identifier: MIT

defmodule AshAgentTools.DescribeEffectsTest do
  @moduledoc false
  use ExUnit.Case, async: true

  alias AshAgentTools.Test.Shipment

  # Nothing else in the suite may have touched the domain yet, and a beam on
  # disk is not a loaded module: load the fixture before describing it.
  setup_all do
    Code.ensure_loaded!(Shipment)
    :ok
  end

  describe "describe_action/2 effects" do
    test "carries the effects declaration with needs and fails" do
      effects = Shipment |> AshAgentTools.describe_action(:ship) |> Map.fetch!(:effects)

      assert effects["needs"] == ["clock", "http"]
      assert effects["fails"] == ["Elixir.AshAgentTools.Test.Boom"]
    end

    test "an action with no declaration answers effects: nil" do
      effects =
        Shipment |> AshAgentTools.describe_action(:inspect_shipment) |> Map.fetch!(:effects)

      assert is_map(effects)
      refute Map.has_key?(effects, "needs")
    end

    test "a resource without the extension answers effects: nil" do
      effects =
        AshAgentTools.describe_action(AshAgentTools.Test.Post, :create) |> Map.fetch!(:effects)

      assert effects == nil
    end

    test "the legend explains the effects keys" do
      legend = Shipment |> AshAgentTools.describe_action(:ship) |> Map.fetch!(:"~legend")

      assert Map.has_key?(legend, "effects")
      assert legend["effects.needs"] =~ "closed set"
      assert legend["effects.fails"] =~ "exception modules"
    end
  end
end
