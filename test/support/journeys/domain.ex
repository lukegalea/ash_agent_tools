# SPDX-FileCopyrightText: 2026 ash_agent_tools contributors <https://github.com/lukegalea/ash_agent_tools>
#
# SPDX-License-Identifier: MIT

defmodule AshAgentTools.Test.Journeys.Domain do
  @moduledoc false
  use Ash.Domain, validate_config_inclusion?: false

  resources do
    resource AshAgentTools.Test.Journeys.Member
    resource AshAgentTools.Test.Journeys.Ledger
    resource AshAgentTools.Test.Journeys.Team
  end
end
