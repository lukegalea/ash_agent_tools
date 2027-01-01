# SPDX-FileCopyrightText: 2026 ash_agent_tools contributors <https://github.com/lukegalea/ash_agent_tools>
#
# SPDX-License-Identifier: MIT

defmodule AshAgentTools.GateColdEngineTest do
  # The engine bounds each FEEL parse at 250 ms. Loading its own code under that
  # bound made a busy VM's first decision `ask`/`gate_error` instead of `deny`.
  use ExUnit.Case, async: true

  test "a slow first load of the engine does not turn a deny into a gate error" do
    args = Enum.flat_map(:code.get_path(), &[~c"-pa", &1])
    {:ok, peer, _node} = :peer.start_link(%{connection: :standard_io, args: args})
    {:ok, _} = :peer.call(peer, :application, :ensure_all_started, [:elixir])

    assert {"deny", "gate_force_push", _reason} =
             :peer.call(peer, AshAgentTools.Test.ColdGate, :decide, [File.cwd!()], 60_000)

    :peer.stop(peer)
  end
end
