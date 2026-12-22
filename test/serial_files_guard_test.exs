# SPDX-FileCopyrightText: 2026 ash_agent_tools contributors <https://github.com/lukegalea/ash_agent_tools>
#
# SPDX-License-Identifier: MIT

defmodule AshAgentTools.SerialFilesGuardTest do
  # The checks are ScopedEnv.Guard.Case's (plain file reads, no database). Every list only
  # shrinks: make a file async, or move its write to ScopedEnv.Test, then delete its line.
  use ScopedEnv.Guard.Case,
    # Serial test files when the guard went in.
    serial_seed: ~w(
      test/availability_off_test.exs
      test/edit_create_test.exs
      test/edit_test.exs
      test/gate_hooks_test.exs
      test/journeys_test.exs
      test/kaizen_test.exs
      test/mix_task_test.exs
      test/project_laws_test.exs
      test/references_test.exs
      test/rules_atoms_test.exs
      test/safe_delete_gate_test.exs
      test/task_output_test.exs
    ),
    # Async files that still write node-global state.
    global_write_allow: ~w(
      test/ash_ai_adapter_test.exs
      test/daemon_runtime_test.exs
      test/daemon_watcher_test.exs
    ),
    # Writing helpers an async file may call, and why that is safe.
    helper_write_allow: %{
      {AshAgentTools.KaizenProbe, :forward_gaps_to_self} =>
        "a telemetry handler with a unique id that forwards only to the calling test, detached on exit"
    }
end
