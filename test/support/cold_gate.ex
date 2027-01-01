# SPDX-FileCopyrightText: 2026 ash_agent_tools contributors <https://github.com/lukegalea/ash_agent_tools>
#
# SPDX-License-Identifier: MIT

defmodule AshAgentTools.Test.ColdGate do
  @moduledoc """
  One gate decision in a VM that has not loaded the decision engine, with the
  code server answering nothing for 600 ms from the first FEEL parse: what a
  busy interactive-mode VM's load queue does to it, without the chance.

  It suspends the code server, so it runs in a VM of its own (`:peer`), never in
  the test VM.
  """

  @hold_ms 600

  def decide(cwd) do
    {:ok, _} = Application.ensure_all_started(:ash_agent_tools)
    _ = Application.load(:ash_decisions)
    # ash_decisions is loaded; the engine under it (Boxic) is left to load on use.
    _ = :code.ensure_modules_loaded(Application.spec(:ash_decisions, :modules))

    server = Process.whereis(:code_server)

    holder =
      spawn(fn ->
        Process.flag(:priority, :max)

        receive do
          {:trace, _, :call, _} ->
            :erlang.suspend_process(server)
            Process.sleep(@hold_ms)
            :erlang.resume_process(server)
        end
      end)

    :erlang.trace_pattern({AshDecisions.Feel, :parse, :_}, true, [:global])
    :erlang.trace(self(), true, [:call, {:tracer, holder}])

    result =
      AshAgentTools.Gate.explain(%{
        "tool" => "Bash",
        "command" => "git push -f origin main",
        "cwd" => cwd
      })

    {result.decision, result.rule_id, result.reason}
  end
end
