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
