# SPDX-FileCopyrightText: 2026 ash_agent_tools contributors <https://github.com/lukegalea/ash_agent_tools>
#
# SPDX-License-Identifier: MIT

defmodule AshAgentTools.Test.Journeys.Teams do
  @moduledoc "Fixture: a journey that submits a form and takes no row action."

  use AshJourneys.Journeys,
    surfaces: AshAgentTools.Test.Journeys.Surfaces,
    personas: AshAgentTools.Test.Journeys.Personas,
    world: AshAgentTools.Test.Journeys.World

  journey :set_up_a_team do
    version(1)
    kind :how_to
    title("Set up a team")
    goal("A new team exists.")
    outcome("The team is listed.")
    locales([:en])

    persona(:admin, :tenant_admin)
    world(bind: [admin: {:user, :admin}])

    step :create, as: :admin do
      open(:teams)
      fill("form.create", name: "Platform")
      submit("form.create", as: :team)
      say("Create a team.")
    end
  end
end
