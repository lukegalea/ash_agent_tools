# SPDX-FileCopyrightText: 2026 ash_agent_tools contributors <https://github.com/lukegalea/ash_agent_tools>
#
# SPDX-License-Identifier: MIT

defmodule AshAgentTools.Test.Journeys.Member do
  @moduledoc "Fixture: people on one A2UI table with two row actions, one of them walked by a journey."

  use Ash.Resource,
    domain: AshAgentTools.Test.Journeys.Domain,
    data_layer: Ash.DataLayer.Ets,
    extensions: [AshA2ui]

  ets do
    private? true
  end

  attributes do
    uuid_primary_key :id
    attribute :email, :string, public?: true, allow_nil?: false

    attribute :status, :atom,
      public?: true,
      constraints: [one_of: [:active, :inactive]],
      default: :active
  end

  actions do
    defaults [:read, create: [:email]]

    update :deactivate do
      accept []
      change set_attribute(:status, :inactive)
    end

    update :activate do
      accept []
      change set_attribute(:status, :active)
    end
  end

  a2ui do
    surface_id("people")
    title("People")

    component :table, :people do
      fields [:email, :status]
      row_actions([:deactivate, :activate])
    end

    action :deactivate do
      label("Deactivate")
      visible_when(status: :active)
    end

    action :activate do
      visible_when(status: :inactive)
    end
  end
end
