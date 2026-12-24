# Roadmap

Planned for after the first version. Nothing here has code yet, and the first version has no
hooks for it.

## Response cache

Answer a repeated tool call from memory, for any agent, without asking the MCP again.

- Off by default, and turned on per tool. The user's choice decides; annotations such as
  `readOnlyHint` only suggest.
- In memory only, with a time limit per entry. Gone when the app quits.
- Two identical calls at the same time become one request.
- Errors are never cached.
- The user can see what is cached and clear it.

To decide: one time limit for all tools or one per tool, and a limit on memory use.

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

Add the MCPs that Claude Code, Codex and OpenCode already have, instead of typing them again.

- The user picks which ones to import.
- Header and environment values go to the Keychain, never to RouteHub's config.
- Sign-ins are not copied. An MCP that uses one needs a new sign-in, once.
- Removing the originals is a separate choice, with the same preview and backup as today. While
  they stay, the agent has those tools twice.

To decide:

- What to do when two agents have the same MCP with different settings.
- Whether to read the configs of projects too, such as `.mcp.json`.
- Whether an unsigned build may remove the originals. It loses secrets when it quits.

## Tool switches

Turn single tools on or off, so that agents load only the ones they need.

- Every tool is on by default, as today.
- First one switch for all agents, then one per agent.
- A tool that is off is not listed, and a call to it is refused.
- Open sessions are told that the list changed.

To decide: whether tools that an MCP adds later start on or off, and how to tell agents apart. The
name an agent gives itself is enough for convenience, not for protection.

## Sign-in notifications

Tell the user when an MCP needs a sign-in. Today only the app, its menu bar icon and the error that
the agent gets say so.

- A macOS notification with a Connect button. The browser still opens only after a click.
- One per MCP, until it connects again.

To decide: when to ask for the permission macOS requires, and whether an MCP that is down also gets
a notification.
