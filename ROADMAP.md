# Roadmap

<!-- The website shows the same ideas in docs/roadmap.html. Change both together. -->

Ideas for future versions, with no dates set.

## Connection setup

Add MCPs, migrate existing connections and configure model endpoints.

### Catalog of approved MCPs

A list of MCPs the company has approved, to add with one click instead of typing a URL or a
command.

- Each entry has a name, a description, the connection, and the names of the secrets it needs.
  Never a secret value.
- The app keeps its rule of no accounts and no telemetry.

To decide:

- Where the list lives: a file the user imports, or an internal URL. A URL would be a new network
  access, besides the MCPs and their sign-in servers.
- Whether the catalog only suggests, or also blocks MCPs that are not in it.
- Who maintains it, and how the app learns that an approval was withdrawn.

### Import from agents

Control Center can already migrate one direct MCP at a time. A batch review could handle several connections from Claude Code, Codex, OpenCode, Hermes and Cursor together.

- The user picks which ones to import.
- Header and environment values go to the Keychain, never to RouteHub's config.
- Sign-ins are not copied. An MCP that uses one needs a new sign-in, once.
- Removing the originals is a separate choice, with the same preview and backup as today. While
  they stay, the agent has those tools twice.

To decide:

- What to do when two agents have the same MCP with different settings.
- Whether to read the configs of projects too, such as `.mcp.json`.
- Whether an unsigned build may remove the originals. It loses secrets when it quits.

### Model endpoints

Set the URL that an agent uses for its models, such as a company's gateway, from the same place as
its MCPs.

- The app writes the setting to the agent's own config, with the same preview and backup as today.
- Prompts and answers go straight from the agent to the endpoint. They do not pass through the app.

To decide: which agents and settings, where the key for an endpoint is kept, and whether routing
between endpoints is ever worth having the traffic pass through the app.

## Profiles and accounts

Keep work and personal tools separate across agents.

- **Profiles** — Save a set of MCPs and agent permissions as Work or Personal. Preview what changes before switching.
- **Project routing** — When an agent reliably identifies its project, apply the matching profile to that session. Otherwise let the user choose.
- **Multiple accounts** — Keep separate sign-ins for the same service and show which account each profile uses.
- **Tool aliases** — Give tools distinct names so an agent can tell two issue trackers apart.
- **Favorites** — Pin frequently adjusted tools at the top of Advanced.

## Usage and context

Track calls on this Mac and see how much context tools use.

- **Context budget** — Estimate how many tokens tool definitions take per MCP and agent. Flag clients that load tools on demand and preview savings before hiding unused or overlapping tools.
- **Dynamic tool discovery** — Let agents search, inspect and call tools on demand through RouteHub. Enforce the same permissions and compare latency and token use with native discovery.
- **Local activity timeline** — Show the time, agent, MCP, tool and outcome of recent calls on this Mac. Leave out arguments and results and let users clear the history.

### Usage

Show how the connections are doing: calls, errors and response times for each MCP, and later
tokens for each model endpoint.

- Numbers only, never the content of a call, a prompt or an answer.
- Kept on this Mac. The app still sends nothing about its use to anyone.

To decide: how long the numbers are kept, and how agents hand over the ones about models.

## Access controls

These controls would cover calls through RouteHub. Direct connections bypass them.

- **Approval prompts** — Ask before an agent runs a sensitive tool. Show the agent and target, then offer to deny, allow once or remember the choice.
- **Temporary access** — Grant access to an MCP for 15 minutes, an hour or until RouteHub quits. Restore the previous permissions when the grant ends.
- **Read-only mode** — Hide and block tools unless the MCP marks them read-only. Explain that the server supplies this label and may be wrong.
- **Tool change review** — Show added and removed tools and changes to descriptions or input schemas. Offer to hold new or changed tools for review.
- **Pause all calls** — Block new calls across all agents with one switch while preserving their settings. Calls already sent may finish.

### Tool switches per agent

RouteHub already lets you choose agents for a whole MCP. A future option could let you share
a tool like issue search with everyone while reserving issue creation for one agent.

An open question is how to show per-agent exceptions alongside the shared switches in Advanced.

## Testing and recovery

Check a connection and fix problems without starting an agent.

- **MCP Playground** — Build an input form from a tool’s schema, run a test and inspect the result and timing. Confirm calls that could change data.
- **Connection Doctor** — Check configuration, sign-in and tool listing in sequence. Show the failed step and a suggested fix.
- **Connection health** — Show the last successful connection, response time and any sign-in needed beside each MCP.
- **Automatic reconnect** — Retry disconnected MCPs after sleep or network changes, spacing out attempts and prompting when a new sign-in is needed.
- **Duplicate detection** — Flag direct connections that overlap with hub routes and compare accounts and settings before suggesting migration.
- **Restore backups** — Preview the difference between an agent’s current config and a saved backup before restoring it.

## Shortcuts and sharing

Make common changes quickly and reuse a setup on another Mac.

- **Menu bar controls** — Check connection status, switch profiles or pause calls without opening Control Center.
- **Keyboard shortcuts** — Assign shortcuts to frequent actions such as switching profiles or toggling an MCP.
- **Command-line interface** — Check status, select a profile or disable an MCP from a terminal or script.
- **Portable configurations** — Export selected MCP definitions and profile settings for a teammate. Omit credentials, preview changes on import and ask for secrets locally.
