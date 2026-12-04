# SPDX-FileCopyrightText: 2026 ash_agent_tools contributors <https://github.com/lukegalea/ash_agent_tools>
#
# SPDX-License-Identifier: MIT

defmodule AshAgentTools.Test.References.LegacyWidgets do
  @moduledoc "Fixture: the legacy relation `StrangledWidget` maps onto (a strangler twin)."

  use Ash.Resource,
    domain: AshAgentTools.Test.References.Domain,
    data_layer: AshPostgres.DataLayer,
    extensions: [AshStrangler.Twin]

  postgres do
    table "widgets"
    schema("legacy")
    repo(AshAgentTools.TestRepo)
    migrate?(false)
  end

  attributes do
    attribute :id, :integer, primary_key?: true, allow_nil?: false, public?: true
    attribute :title, :string, public?: true
  end
end

defmodule AshAgentTools.Test.References.StrangledWidget do
  @moduledoc "Fixture: a resource whose `name` is a strangler mapping over a legacy column."

  use Ash.Resource,
    domain: AshAgentTools.Test.References.Domain,
    data_layer: AshPostgres.DataLayer,
    extensions: [AshStrangler.Resource]

  postgres do
    table "widgets"
    schema("strangler")
    repo(AshAgentTools.TestRepo)
    migrate?(false)
  end

  attributes do
    attribute :id, :uuid, primary_key?: true, allow_nil?: false, public?: true
    attribute :name, :string, public?: true
  end

  actions do
    defaults [:read]
  end

  strangler do
    phase :dual_write

    source AshAgentTools.Test.References.LegacyWidgets do
      key(:id, from: :id, strategy: {:uuid_v5, namespace: "0f6c2a1e-4b7d-4c1a-9e3f-2d8b5a6c7e90"})
      map(:name, from: :title)
    end
  end
end
