<!-- SPDX-FileCopyrightText: 2026 ash_agent_tools contributors <https://github.com/lukegalea/ash_agent_tools> -->
<!-- SPDX-License-Identifier: MIT -->

# Using it with ash_ai

Back to the [README](../../README.md).

`AshAgentTools.AshAi` is an ash_ai tool domain. Its resource,
`AshAgentTools.AshAi.Tools`, has one generic action per tool. Each action
calls the daemon's dispatch, so names, descriptions, input schemas, results
and errors match the daemon. It compiles only when `ash_ai` is in your deps.

```elixir
def deps do
  [
    {:ash_ai, "~> 1.1"},
    {:ash_agent_tools, github: "lukegalea/ash_agent_tools", only: :dev, runtime: false}
  ]
end
```

**Mounting it today (ash_ai 1.1 and later).** ash_ai's dev plug,
`AshAi.Mcp.Dev`, serves a fixed tool list, so mount `AshAi.Mcp.Router`
on its own path in your router's dev-only block:

```elixir
if Application.compile_env(:my_app, :dev_routes) do
  scope "/" do
    forward "/ash_agent/mcp", AshAi.Mcp.Router,
      otp_app: :my_app,
      protocol_version_statement: "2024-11-05",
      actions: [{AshAgentTools.AshAi.Tools, :*}],
      tools: [:ash_describe, :ash_validate, :ash_can, :ash_forbidden, :ash_context,
              :ash_search, :ash_laws, :ash_journeys, :ash_journeys_touched]
  end
end
```

Then add `http://localhost:4000/ash_agent/mcp` to your MCP client config.
ash_ai's MCP server wraps each tool's arguments in an `input` object
(`{"input": {"resource": "MyApp.Post", "action": "create"}}`).

**Proposed upstream: one dev server.** A change proposed to ash_ai would
let its dev plug take extra tool domains, so the tools appear next to
ash_ai's own dev tools on `/ash_ai/mcp`. It is not available in ash_ai yet.
If it lands as proposed, the endpoint would read:

```elixir
plug AshAi.Mcp.Dev,
  otp_app: :my_app,
  dev_tool_domains: [AshAgentTools.AshAi]
```

What runs where: inside the app the tools run in your app's VM.
`ash_describe`, `ash_validate`, `ash_forbidden`, `ash_context` and
`ash_search` read compiled DSL only. `ash_can` reads the actor record (and,
for update/destroy, the target record) with an unauthorized `Ash.get`, so
it reads your dev data; it never runs the action. `ash_journeys` reads the
journeys lock and approved runs under the project root, and
`ash_journeys_touched` reads manifest files there. Every action refuses
when `Mix` is not loaded, as in a release. The daemon-only tools
(`ash_daemon_status`, `ash_reload`) and the optional concept tools are not
part of the adapter, and the adapter's own domain and resource are left
out of discovery.
