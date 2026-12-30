# SPDX-FileCopyrightText: 2026 ash_agent_tools contributors <https://github.com/lukegalea/ash_agent_tools>
#
# SPDX-License-Identifier: MIT

defmodule AshAgentTools.Test.Shipment do
  @moduledoc """
  A resource with `AshAgent.Effects` declarations, some carrying `needs` and
  `fails`, so the describe tooling has realistic effects input.
  """

  use Ash.Resource, domain: AshAgentTools.Test.Domain, extensions: [AshAgent.Effects]

  effects do
    action :ship, kind: :edit, needs: [:clock, :http], fails: [AshAgentTools.Test.Boom]

    action :inspect_shipment, kind: :read, read_only?: true, open_world?: false, intent: :inspect
  end

  actions do
    defaults [:read]

    read :inspect_shipment

    update :ship
  end

  attributes do
    uuid_primary_key :id
  end
end

defmodule AshAgentTools.Test.Boom do
  @moduledoc false
  defexception [:message]
end
