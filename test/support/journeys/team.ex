# SPDX-FileCopyrightText: 2026 ash_agent_tools contributors <https://github.com/lukegalea/ash_agent_tools>
#
# SPDX-License-Identifier: MIT

defmodule AshAgentTools.Test.Journeys.Team do
  @moduledoc "Fixture: teams on an A2UI table with a create form and no row actions."

  use Ash.Resource,
    domain: AshAgentTools.Test.Journeys.Domain,
    data_layer: Ash.DataLayer.Ets,
    extensions: [AshA2ui]

  ets do
    private? true
  end

  attributes do
    uuid_primary_key :id
    attribute :name, :string, public?: true, allow_nil?: false
  end

  actions do
    defaults [:read]

    create :create do
      primary? true
      accept [:name]
    end

    update :update do
      primary? true
      accept [:name]
    end
  end

  a2ui do
    surface_id("teams")
    title("Teams")

    component :table, :teams do
      fields [:name]
    end

    component :form do
      fields [:name]
      create_action(:create)
      update_action(:update)
    end
  end
end
