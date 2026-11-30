# SPDX-FileCopyrightText: 2026 ash_agent_tools contributors <https://github.com/lukegalea/ash_agent_tools>
#
# SPDX-License-Identifier: MIT

defmodule AshAgentTools.Test.Journeys.Offboarding do
  @moduledoc "Fixture: a journey that acts on the people surface, and one that opens home only."

  use AshJourneys.Journeys,
    surfaces: AshAgentTools.Test.Journeys.Surfaces,
    personas: AshAgentTools.Test.Journeys.Personas,
    world: AshAgentTools.Test.Journeys.World

  journey :deactivate_a_person do
    version(1)
    kind :how_to
    title("Deactivate a person")
    goal("They can no longer sign in.")
    outcome("They are inactive.")
    locales([:en, :fr])

    persona(:admin, :tenant_admin)
    world(bind: [leaver: {:user, :leaver}])

    step :deactivate, as: :admin do
      open(:people)
      row_action("people.deactivate", on: :leaver)
      say("Choose %{action}.", action: ui({:row_action, "people.deactivate"}))
      expect(trace: [:handle_event, {:ash_action, :deactivate}])
    end
  end

  journey :open_home do
    version(1)
    kind :tutorial
    title("Open home")
    goal("You see home.")
    outcome("Home is open.")
    locales([:en])

    persona(:member, :member)
    world(bind: [])

    step :open, as: :member do
      open(:home)
      say("Open home.")
    end
  end
end
