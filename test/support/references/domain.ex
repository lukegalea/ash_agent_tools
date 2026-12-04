# SPDX-FileCopyrightText: 2026 ash_agent_tools contributors <https://github.com/lukegalea/ash_agent_tools>
#
# SPDX-License-Identifier: MIT

defmodule AshAgentTools.Test.References.Domain do
  @moduledoc """
  Fixture: a domain declaring an ash_ai tool, a JSON:API route and a GraphQL
  query over `AshAgentTools.Test.References.Widget`, the domain-side half of
  the extension references `AshAgentTools.Context.references_for/3` reads.
  """

  use Ash.Domain,
    validate_config_inclusion?: false,
    extensions: [AshAi, AshJsonApi.Domain, AshGraphql.Domain]

  tools do
    tool(:list_widgets, AshAgentTools.Test.References.Widget, :read, load: [:label])
  end

  json_api do
    routes do
      base_route "/widgets", AshAgentTools.Test.References.Widget do
        index(:read)
      end
    end
  end

  graphql do
    queries do
      list AshAgentTools.Test.References.Widget, :list_widgets, :read
    end
  end

  resources do
    resource AshAgentTools.Test.References.Widget
    resource AshAgentTools.Test.References.StrangledWidget
    resource AshAgentTools.Test.References.LegacyWidgets
  end
end
