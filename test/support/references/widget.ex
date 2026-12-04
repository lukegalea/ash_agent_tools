# SPDX-FileCopyrightText: 2026 ash_agent_tools contributors <https://github.com/lukegalea/ash_agent_tools>
#
# SPDX-License-Identifier: MIT

defmodule AshAgentTools.Test.References.Widget do
  @moduledoc """
  Fixture: a resource whose fields and actions are referenced from JSON:API,
  GraphQL and ash_ai declarations, on the resource and on its domain.
  """

  use Ash.Resource,
    domain: AshAgentTools.Test.References.Domain,
    data_layer: Ash.DataLayer.Ets,
    extensions: [AshJsonApi.Resource, AshGraphql.Resource]

  ets do
    private? true
  end

  json_api do
    type "widget"
    default_fields([:name, :label])

    routes do
      base("/widget")
      post(:create)
    end
  end

  graphql do
    type :widget
    hide_fields([:secret])

    mutations do
      create :create_widget, :create
    end
  end

  attributes do
    uuid_primary_key :id
    attribute :name, :string, public?: true
    attribute :label, :string, public?: true
    attribute :secret, :string, public?: true
    attribute :unreferenced, :string, public?: true
  end

  actions do
    defaults [:read, create: [:name, :label]]

    update :rename do
      accept [:name]
    end

    # Shares its name with an attribute, for the task's --kind check.
    update :secret do
      accept []
    end
  end
end
