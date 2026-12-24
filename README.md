# RouteHub

A native macOS app that connects to your MCPs once and shares them with every coding agent.
Set up an MCP and sign in to it here. Claude Code, Codex and OpenCode then use that same connection.

Free, with no paid plan, no account and no telemetry.

This is an early version. It has automated tests, but little use with real MCPs so far.

![The Control Center: Claude Code and Codex on the left, the hub in the middle, and four MCPs on the right](screenshots/control-center.png)

## Requirements

- macOS 15 or later, with room for a window of 1280 by 720
- Xcode 26.2 or later to build. Tested with 27.3

## Build

```bash
git clone https://github.com/1ucas/route-hub.git
cd route-hub
```

Then open `RouteHub.xcodeproj` and run the `RouteHub` scheme, or:

```bash
xcodebuild -project RouteHub.xcodeproj -scheme RouteHub -configuration Release -derivedDataPath .build/app build
```

The app is then in `.build/app/Build/Products/Release`. Move it to `/Applications` before you turn
on an agent: agents store the path of the app.

### Signing

macOS gives the Keychain only to apps signed with a team. Without one, the app works, says so, and
keeps sign-ins and API keys in memory until it quits.

To sign, copy `Config/Signing.example.xcconfig` to `Config/Signing.local.xcconfig` and enter your
team ID. Git ignores the copy. Xcode creates the provisioning profile the first time: with an
account in Xcode, build from it, or add `-allowProvisioningUpdates` to the command above.

### Tests

```bash
swift test --package-path RouteHubCore
```

The tests use temporary folders, memory in place of the Keychain, and servers on this Mac. They do
not read or change your agents' configs.

### Development runs

`ROUTEHUB_HOME` replaces the home folder for the app and the connector. The app then has its own
data, edits only the configs under that folder, and does not use the Keychain:

```bash
open -n --env ROUTEHUB_HOME=/tmp/routehub .build/app/Build/Products/Release/RouteHub.app
```

Keep the path short. macOS limits the path of a socket to 103 bytes.

## Use

- **Control Center** shows the agents, the hub and the MCPs, and has the switch of each agent. You
  see the change to the agent's config before it is made. Open sessions of the agent need a restart.
- **MCPs** is where you add an MCP, sign in to it, edit it, and see its tools.

![The change to the config of Codex, shown before it is applied](screenshots/turn-on-agent.png)

![The MCPs page, with the tools of one MCP](screenshots/mcps.png)

### Other agents

The Control Center sets up Claude Code, Codex and OpenCode. Any other agent that can start a local
(stdio) MCP can use the hub too: add one MCP to its config, with the connector as the command and no
arguments. Many agents write it like this:

```json
{
  "mcpServers": {
    "routehub": {
      "command": "/Applications/RouteHub.app/Contents/MacOS/routehub-connector"
    }
  }
}
```

The agent then has the tools of every MCP in RouteHub.

## How it works

```
agent ──stdio──▶ routehub-connector ──Unix socket──▶ RouteHub.app ──▶ remote MCP (HTTP) or local MCP (stdio)
```

- **The app is the hub.** It keeps running in the menu bar when you close the window. It has no
  HTTP port.
- **The connector** is the MCP that agents start. It copies bytes between its stdio and the socket,
  and opens the app in the background if it is closed.
- **Each agent gets an MCP server of its own**, and all of them share one connection to each MCP.
- **Tools** appear as `<mcp>__<tool>`, such as `linear__list_issues`. Only tools are relayed: not
  resources, prompts, elicitation or progress.
- **An MCP that is down** does not affect the others. The app tries again after 1 second, then
  after longer pauses, up to a minute.
- **A tool call that fails is never repeated**, because it may have had an effect. The agent gets
  an error that says what to do.
- **The browser opens only when you click Connect.** In the background the app renews tokens, and
  marks an MCP that needs a sign-in.

| Folder | Contents |
| --- | --- |
| `App/` | The SwiftUI app. `AppIcon.icon` is the app icon: open it in Icon Composer, which comes with Xcode |
| `Connector/` | The entry point of `routehub-connector`, which ships inside the app |
| `RouteHubCore/` | Swift package: `RouteHubCore` has the hub, sign-in and agent configs, `RouteHubIPC` has the socket and connector |
| `Config/` | Build settings, entitlements and `Info.plist` |

The only direct dependency is the official
[MCP Swift SDK](https://github.com/modelcontextprotocol/swift-sdk).

### Adding an agent

Add an entry to `AgentDefinition.all` in
`RouteHubCore/Sources/RouteHubCore/Agents/AgentDefinition.swift`: where its config is, the keys that
lead to its MCPs, and the shape of an entry. This covers agents with a JSON, JSONC or TOML config.

## What it stores

| Where | What |
| --- | --- |
| `~/.routehub/config.json` | Your MCPs: URLs, commands, and the names of headers and variables. Never a secret value |
| `~/.routehub/backups/` | The last 10 versions of each agent config, from before each change |
| `~/.routehub/hub.sock`, `hub.lock` | The socket agents connect to, and the lock that keeps a second copy of the app out |
| Keychain | OAuth tokens, header values and environment values |
| `~/.claude.json` | One entry, `mcpServers.routehub`, when Claude Code is on |
| `~/.codex/config.toml` | One entry, `[mcp_servers.routehub]`, when Codex is on |
| `~/.config/opencode/opencode.json` or `.jsonc` | One entry, `mcp.servers.routehub`, when OpenCode is on |

Only your user can read the data folder. A backup is a full copy of the agent's config, so it
holds whatever secrets that file had.

The arguments of a local command are stored as text. Put tokens in environment variables, not in
the command.

## Network access

The app connects only to:

- the URLs of the MCPs you add
- the sign-in servers those MCPs name
- `127.0.0.1:47823`, on this Mac, which receives the browser after a sign-in and listens only while
  one is in progress

It checks for no updates and sends no usage data. Local MCPs are programs of their own, with their
own network access.

## Known limits

- A remote MCP that goes down while idle shows as connected until the next call.
- Servers that neither register apps by themselves nor accept a public client ID are not supported.
- Agents that set `CLAUDE_CONFIG_DIR`, `CODEX_HOME` or another config location are not detected.

See [ROADMAP.md](ROADMAP.md) for what comes next.

## License

Copyright 2026 Lucas Maciel. Licensed under the [Apache License 2.0](LICENSE).

The icons and logos have their own terms: see [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).
