<!-- SPDX-FileCopyrightText: 2026 ash_agent_tools contributors <https://github.com/lukegalea/ash_agent_tools> -->
<!-- SPDX-License-Identifier: MIT -->

# Pre-flight gate

Back to the [README](../../README.md).

`AshAgentTools.Gate` checks an agent's tool call before it runs, against
the repository's own rules written as DMN decision tables, and answers
`allow`, `ask`, `deny` or `defer` with the rule and its reason. The
generic seed (`priv/gate/agent_gate_rules.dmn`) refuses force pushes,
pushes from a community fork, `--no-verify` and killing processes by
pattern, asks before a push from a repository it cannot classify, and
asks before an MCP tool that evaluates code (shell and file-writing MCP
tools meet the same rules as `Bash` and `Edit`). A
host adds its own rules in `priv/decisions/agent_gate_rules.dmn`, which is
asked first. The gate needs the optional `ash_decisions` dependency; it uses its dry
evaluation (no `Evaluation` row); the tables pass its verifier (`mix ash_agent.gate
--verify`).

The daemon serves it as `POST /gate` and the MCP tool `ash_gate`, and logs
every decision to `.agents/logs/gate.jsonl`. Two thin adapters post to it:

- Claude Code: `priv/hooks/claude_pretooluse.sh`, a `PreToolUse` hook.
  ```json
  {"hooks": {"PreToolUse": [{"hooks": [{"type": "command", "timeout": 5,
    "command": "ASH_AGENT_GATE_URL=http://127.0.0.1:4100/gate deps/ash_agent_tools/priv/hooks/claude_pretooluse.sh"}]}]}}
  ```
- opencode: `priv/hooks/opencode-gate.ts`, a `tool.execute.before` plugin
  (copy it into `.opencode/plugins/`).

When the daemon does not answer, both ask a person instead of allowing
(read-only tools pass). Debug a rule with `mix ash_agent.gate --explain
'{"tool":"bash","command":"git push -f origin main","cwd":"."}'`.

A host can put the calls no rule speaks to (`defer`) to a model as well:
`config :ash_agent_tools, :gate, system_one: MyApp.Rung` names a module
whose `judge/2` asks the host's declared questions and returns readings,
which the host's `priv/decisions/agent_gate.dmn` bands into `allow`, `ask`
or `deny`. The gate only lets this rung make a call stricter: an `allow`
needs certified band tables, a `deny` becomes an `ask`, and an error or a
timeout is an `ask`. See `AshAgentTools.Gate`.

**The gate is a guardrail, not a security boundary.** Its patterns see
only what they anticipate, and an agent can phrase a command none of them
match. Sandboxes and the harness's own permissions remain the security
controls.
