# Roadmap

<!-- The website shows the same ideas in docs/roadmap.html. Change both together. -->

Ideas for future versions, with no dates set.

## Catalog of approved MCPs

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

## Model endpoints

Set the URL that an agent uses for its models, such as a company's gateway, from the same place as
its MCPs.

- The app writes the setting to the agent's own config, with the same preview and backup as today.
- Prompts and answers go straight from the agent to the endpoint. They do not pass through the app.

To decide: which agents and settings, where the key for an endpoint is kept, and whether routing
between endpoints is ever worth having the traffic pass through the app.

## Usage

Show how the connections are doing: calls, errors and response times for each MCP, and later
tokens for each model endpoint.

- Numbers only, never the content of a call, a prompt or an answer.
- Kept on this Mac. The app still sends nothing about its use to anyone.

To decide: how long the numbers are kept, and how agents hand over the ones about models.

## Import from agents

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

## Tool switches per agent

RouteHub already lets you choose agents for a whole MCP. A future option could let you share
a tool like issue search with everyone while reserving issue creation for one agent.

An open question is how to show per-agent exceptions alongside the shared switches in Advanced.
