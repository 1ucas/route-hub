<p align="center">
  <img src=".github/banner.svg" width="100%" alt="RouteHub. Your MCPs just became amazing. Sign in once. Use them in every coding agent.">
</p>

<p align="center">
  <img alt="macOS 15+" src="https://img.shields.io/badge/macOS-15%2B-8B7CFF?style=flat-square&labelColor=14162B&logo=apple&logoColor=white">
  <img alt="Swift 6" src="https://img.shields.io/badge/Swift-6-6A8CFF?style=flat-square&labelColor=14162B&logo=swift&logoColor=white">
  <a href="LICENSE"><img alt="license Apache 2.0" src="https://img.shields.io/badge/license-Apache%202.0-47A8FF?style=flat-square&labelColor=14162B"></a>
  <img alt="price free, always" src="https://img.shields.io/badge/price-free,%20always-36C6D8?style=flat-square&labelColor=14162B">
  <img alt="telemetry none" src="https://img.shields.io/badge/telemetry-none-2FCFA5?style=flat-square&labelColor=14162B">
</p>

<p align="center">
  <a href="#build">Build it</a> ·
  <a href="#use">Use it</a> ·
  <a href="#usage--activity">Usage &amp; Activity</a> ·
  <a href="#how-it-works">How it works</a> ·
  <a href="ROADMAP.md">Roadmap</a>
</p>

RouteHub is a native macOS app that shares one connection to each MCP across Claude Code,
Codex, OpenCode, Hermes and Cursor. Sign in once, choose which agents can use each MCP,
and see which tools they call, how long each call takes and where errors occur.

[Download RouteHub for macOS 15+](https://github.com/1ucas/route-hub/releases/latest) · [Build from source](#build)

## Why

| | Without RouteHub | With RouteHub |
| --- | --- | --- |
| **Sign in** | To every MCP, again in every agent | Once per MCP |
| **Set up** | A different config file for each agent | One switch per agent. You see the change first, and a backup is kept |
| **Connect** | Each session opens its own connections and starts its own local MCPs | Every session shares one connection to each MCP |
| **Choose tools** | Manage each agent separately | Choose agents per MCP, then adjust individual tools under Advanced |
| **Investigate calls** | Check each agent’s logs separately | Filter one timeline by agent, MCP or outcome |
| **Compare usage** | Gather metrics from each client | See which tools run most often, take the longest or return the most tokens |
| **Keep secrets** | Often in text files | In the Keychain, with a [signed build](#signing) |

No paid plan, no account, no telemetry. It connects only to your MCPs and their sign-in servers.

## The app

Your agents on the left, your MCPs on the right, and one hub in between.

![The Control Center with Claude Code, Codex, OpenCode, Hermes and Cursor on the left, the hub in the middle, and four MCPs on the right](screenshots/control-center.png)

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
- **MCPs** is where you add an MCP, sign in, and [choose which agents can use it](#agent-access).
  Expand **Advanced** to manage tools and [cache](#cache) settings.
- **[Usage & Activity](#usage--activity)** (⌘3) shows calls that go through RouteHub.
  Compare tools in **Usage** or look up individual calls in **Activity**.

Direct MCPs in each agent’s user config appear as pills below its card. Click a pill to migrate that connection or reuse a matching hub connection under another name. Review the account and enabled tools when choosing an existing connection. New connections start with all agents allowed. To reuse an existing connection, make sure it allows the agent you’re migrating.

RouteHub checks that the hub can list tools before backing up the agent config and removing the selected direct entry. Uncheck the removal option to keep both routes. Project configs and entries with unsupported settings require manual setup.

![Direct MCPs below the Claude Code, Codex and Cursor cards](screenshots/direct-mcps.png)

![Reviewing a direct MCP migration to an existing hub connection](screenshots/migrate-connection.png)

![The change to Cursor’s global MCP config, shown before it is applied](screenshots/turn-on-agent.png)

### Agent access

Select an MCP under **MCPs**. In **Agent access**, turn off OpenCode to hide that MCP from
OpenCode while keeping it available to Claude Code, Codex, Hermes and Cursor. Each choice applies to all sessions
of that agent. You can set it before connecting an agent in Control Center.

![Linear allowed for Claude Code, Codex, Hermes and Cursor, with OpenCode switched off and Advanced collapsed](screenshots/mcps.png)

- **The switch in the header** disconnects the MCP for everyone. Turning it back on restores your
  agent choices. Switching off all five cards leaves the shared connection running.
- **Open sessions** receive a tool list change notification. RouteHub also rejects calls to hidden
  tools before looking in the cache, even if a client still shows an old list. Calls already sent
  to the MCP can finish. Other agents keep the same connection, credentials and cached answers.
- **Upgrading from 0.1.0** keeps your tool switches and cache durations. All agents start
  allowed. In Control Center, click **Review & update** for each outdated connector, review the
  agent ID in the diff, apply the change and restart that agent. Later access changes take effect
  without another config edit.
- **Direct connections** bypass RouteHub. Remove or migrate an agent’s separate entry for the
  same MCP if you want these switches to cover all of its calls.

### Tool switches

Expand **Advanced** on the MCP page to search tools, turn individual tools off or change their
cache durations. The section starts closed each time you open an MCP.

![Advanced expanded with shared tool switches, read-only labels and cache durations](screenshots/advanced.png)

- **A tool switch applies to every agent with access.** A tool that is off is not in the list agents get, and a call to it
  is refused with an error that says you turned it off.
- **Open sessions are told** that the list changed, and the MCP stays connected.
- **Tools are on until you turn them off**, also the ones an MCP adds later.
- **The cache setting of a tool stays** while it is off. Its cached answers do not.

### Cache

Agents often ask for the same thing again. With the cache on for a tool, a repeated call gets the
answer RouteHub already has, without asking the MCP. A call is repeated when the tool and its
arguments are the same, whichever agent makes it.

Under **MCPs → Advanced**, open the **Cache** menu of a tool and choose 1 minute, 5 minutes, 1 hour or 1 day.
It is off until you do. The page then shows the answers in the cache, and **Clear** forgets them.

- **Choose tools that only read.** When a cached tool changes something, a repeated call does not run
  again. The menu warns you about tools that the MCP does not mark read-only.
- **Agents see their own changes.** A call to a tool that is neither cached nor marked read-only
  clears the answers of its MCP. Changes made elsewhere, such as in the browser, show when the time
  ends or after **Clear**.
- **An MCP that is down** still has its answers in the cache, until their time ends.
- **Errors are never cached.** Identical calls at the same time become one request.
- **Agents know that an answer can be old.** RouteHub adds it to the description of the tool. When you
  need a fresh answer, click **Clear**.
- **When the cache stays empty**, the page says why: a tool that cleared it, an error, or an answer
  that was too large.
- **Answers are in memory only**, up to 64 MB or 500 answers for all MCPs together. The ones not used
  for longest go first, and an answer over 8 MB is not kept. All are gone when the app quits.

### Connection health (on main, unreleased)

After reconnecting your VPN, choose **Recheck connections** in the menu bar or MCPs page.
**⌘R** also refreshes agent settings. For one MCP, open its details and click **Recheck** or
**Retry connection**. The details show the last successful connection, the most recent successful
tool listing and how long that listing took. These measurements stay in memory.

RouteHub checks live sessions by asking for the tool list. It never runs a tool for a check.
It can renew an OAuth token silently. If the server requires you to sign in again, click **Connect**.
A server that checks authorization only on a tool call may still ask for sign-in on first use.

After wake or a network path change, RouteHub waits three seconds for changes to settle and
checks remote MCPs. It skips disabled MCPs, sign-ins and known credential or setup failures.
There is no VPN polling. Some VPNs change only internal routes, so use the manual check if
macOS reports no path change.

### Sign-in notifications

Now and then an MCP needs a new sign-in, such as when its token can no longer be renewed. RouteHub
often runs with no window, so a macOS notification names the MCP.

- **Connect** opens the browser to sign in. A click on the notification itself opens the window on
  that MCP.
- **There is one per MCP**, until it connects again. It goes away when the MCP connects, is turned
  off or is removed. After a restart of the app, an MCP that still needs a sign-in can get another.
- **None is shown** while the window is in front, for a sign-in that you cancelled or that failed, or
  for an MCP that is down. The app keeps trying to reach that one by itself.
- **macOS asks for your permission** after you sign in to an MCP. **Settings** in RouteHub shows
  whether notifications are allowed. If they are not, it has a button to allow them, or to open System
  Settings when the permission was denied.
- **Without the permission**, the window and the menu bar still show which MCP needs a sign-in. When
  you allow notifications, you get the ones you missed for MCPs that still need it.
- **It stays on your Mac.** No server is involved.

### Hermes

Open Hermes once to set up its default profile. In **Control Center**, turn on **Hermes**, review
the change to `~/.hermes/config.yaml`, and apply it. Start a new Hermes session or run
`/reload mcp` in chat. Use `hermes mcp test routehub` to check the connector.

For an app installed in Applications, the new entry looks like this.

```yaml
mcp_servers:
  routehub:
    command: "/Applications/RouteHub.app/Contents/MacOS/routehub-connector"
    args: ["--agent", "hermes"]
```

RouteHub edits the default profile. For a separate profile or custom `HERMES_HOME`, add the
`routehub` entry inside its existing `mcp_servers` mapping. All profiles using this ID share
the Hermes switch. RouteHub leaves unsupported YAML such as merged server mappings alone.
Keep entries with secret references or custom tool filters in Hermes until you can migrate
them manually. See the [Hermes MCP guide](https://hermesagent.com/docs/user-guide/features/mcp).

### Cursor

Open Cursor once, then turn on **Cursor** in **Control Center**. Review the change to
`~/.cursor/mcp.json`, apply it and restart open Cursor sessions. With RouteHub in Applications,
a new config looks like this.

```json
{
  "mcpServers": {
    "routehub": {
      "command": "/Applications/RouteHub.app/Contents/MacOS/routehub-connector",
      "args": ["--agent", "cursor"]
    }
  }
}
```

RouteHub reads and edits only [Cursor’s global MCP config](https://cursor.com/docs/context/mcp).
Project files such as `my-project/.cursor/mcp.json` stay separate. A server configured there
can still be available directly in that project even if you turn it off in RouteHub.

### Other agents

The Control Center sets up Claude Code, Codex, OpenCode, Hermes and Cursor. Any other agent that can start a local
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

Without an explicit ID, RouteHub tries to recognize the MCP client name and then its display
title. Unrecognized clients keep access to globally enabled MCPs and tools. For a manual entry
that should follow one of the five switches, pass `--agent` and `claude-code`, `codex`,
`opencode`, `hermes` or `cursor` as two arguments. An invalid argument stops the connector.

These switches manage tool availability for cooperating clients. They do not authenticate local
processes. Software running as your Mac user can choose a different connector ID.

### Usage & Activity

Press **⌘3** to open **Usage & Activity**. Both views share the same agent and MCP filters.
Direct connections bypass RouteHub, so their calls don’t appear here.

**Usage** groups calls by MCP, agent or tool. To find a slow tool, select an MCP, group by
**Tool** and compare average durations. Each completed attempt counts once, including blocked
and cancelled calls. Only errors count toward the error rate. The average includes cache hits
and time spent waiting for tool discovery.

![Usage grouped by MCP with sample calls](screenshots/usage.jpg)

**Activity** lists the newest calls first. Select **Error** in the outcome filter to see which
agent called which tool and when it failed. Select **Blocked** to find calls RouteHub stopped
before they reached the MCP. A cyan **Cache hit** means RouteHub reused an answer or shared
an identical call already in progress.

![Activity timeline with sample calls](screenshots/activity.jpg)

Each MCP has room for its latest 1,000 calls across all agents. For example, four MCPs can keep
4,000 calls. The next call to a full MCP replaces only its oldest record. There is no time limit.
History follows the MCP ID across restarts, even if you remove the connection and reuse its ID.

The trash button deletes saved history for every MCP, including calls hidden by filters. It leaves
cached answers and the counters on the MCP page intact.

#### How RouteHub counts tokens

**Request tokens** count the tool name (including the MCP prefix) and arguments sent by the agent.
**Response tokens** count the result returned to the agent, including structured data and error
messages. Each agent receives its own response, so a cache hit counts in both directions.
RouteHub reuses the counts for identical cached replies.

RouteHub uses the bundled [cl100k_base tokenizer](https://github.com/openai/tiktoken) on this Mac.
It counts compact JSON with sorted keys and skips the JSON-RPC envelope and top-level `_meta`.
Binary attachments count as their base64 text in JSON. History stores only the counts for these
measurements. No requests go to a token counting service.

These numbers measure MCP traffic. An agent may shorten a result or use a model with a different
tokenizer, so the totals can differ from the provider’s bill. Hover over an abbreviated count
such as **20.0K** for the exact number. A dash means no measurement is available. Older calls
remain in history without token counts, since RouteHub never saved their payloads there.

#### When many calls finish together

RouteHub loads the tokenizer at startup. Agents receive tool results without waiting for token
counting or history writes. Two background workers count tokens, so a call can appear in
**Activity** before its tokens appear in **Usage**. Check **Measured on** to see how many calls
contributed to each total.

If the queue fills up or a call is too large, RouteHub skips its token count. The agent still
receives the result, and the call, duration and outcome still appear in history. Counting resumes
automatically as space opens up.

The queue holds up to 1,024 calls including work in progress. RouteHub can compress large replies
in memory. The queue limits payloads to 128 MiB of stored data and 192 MiB before compression.
Each request and response together can use up to 8 MiB before compression.

RouteHub saves activity in batches and updates the original rows when counts arrive. On quit,
it allows up to two seconds for token counting and saves the history even if some counts are
missing. Clearing history discards queued measurements for the deleted calls.

## How it works

```
agent ──stdio──▶ routehub-connector ──Unix socket──▶ RouteHub.app ──▶ remote MCP (HTTP) or local MCP (stdio)
```

- **The app is the hub.** It keeps running in the menu bar when you close the window. It has no
  HTTP port.
- **The connector** is the MCP that agents start. It copies bytes between its stdio and the socket,
  and opens the app in the background if it is closed.
- **Each session gets an MCP server of its own.** The connector ID selects a local socket, so
  changing a client’s display name cannot change its access. All sessions share one upstream
  connection and sign-in per MCP, including a single child process for a local MCP.
- **Tools** appear as `<mcp>__<tool>`, such as `linear__list_issues`. Only tools are relayed: not
  resources, prompts, elicitation or progress.
- **An MCP that is down** does not affect the others. After a temporary remote failure, the app
  retries after 1, 2 and 4 seconds, then waits for a wake, network change or manual check.
  Local processes keep retrying with pauses of up to a minute.
- **A tool call that fails is never repeated**, because it may have had an effect. The agent gets
  an error that says what to do.
- **A repeated call to a cached tool** stops at the app, which answers it from memory. See
  [Cache](#cache).
- **The browser opens only when you click Connect.** In the background the app renews tokens. When
  an MCP needs a sign-in, it says so. See [Sign-in notifications](#sign-in-notifications).

| Folder | Contents |
| --- | --- |
| `App/` | The SwiftUI app. `AppIcon.icon` is the app icon: open it in Icon Composer, which comes with Xcode |
| `Connector/` | The entry point of `routehub-connector`, which ships inside the app |
| `RouteHubCore/` | Swift package: `RouteHubCore` has the hub, sign-in and agent configs, `RouteHubIPC` has the socket and connector |
| `Config/` | Build settings, entitlements and `Info.plist` |

RouteHub uses the official [MCP Swift SDK](https://github.com/modelcontextprotocol/swift-sdk)
and [Yams](https://github.com/jpsim/Yams) to read YAML.

### Adding an agent

Give the agent a stable ID and socket in `ConnectorAgent` in `RouteHubIPC/HubPaths.swift`. Add an entry to `AgentDefinition.all` in
`RouteHubCore/Sources/RouteHubCore/Agents/AgentDefinition.swift`: where its config is, the keys that
lead to its MCPs, and the shape of an entry. This covers agents with a JSON, JSONC, TOML or YAML config.

## What it stores

| Where | What |
| --- | --- |
| `~/.routehub/config.json` | Your MCPs: URLs, commands, the names of headers and variables, excluded agent IDs in `disabledAgents`, and which tools are off or cached. Never a secret value |
| `~/.routehub/activity.sqlite` | Local Usage & Activity history, up to 1,000 completed calls per MCP ID |
| `~/.routehub/backups/` | The last 10 versions of each agent config, from before each change |
| `~/.routehub/{cc,cx,oc,hm,cu,hub}.sock`, `hub.lock` | Sockets for Claude Code, Codex, OpenCode, Hermes, Cursor and manual clients, and the lock that keeps a second copy of the app out |
| Keychain | OAuth tokens, header values and environment values |
| `~/.claude.json` | One entry, `mcpServers.routehub`, when Claude Code is on |
| `~/.codex/config.toml` | One entry, `[mcp_servers.routehub]`, when Codex is on |
| `~/.config/opencode/opencode.json` or `.jsonc` | One entry, `mcp.servers.routehub`, when OpenCode is on |
| `~/.hermes/config.yaml` | One entry, `mcp_servers.routehub`, when Hermes is on |
| `~/.cursor/mcp.json` | One entry, `mcpServers.routehub`, when Cursor is on |

Usage & Activity records completion time, agent, MCP, tool name, outcome, duration, cache status and local
token counts. History excludes arguments, results and error messages.

Cached answers are in memory only, and are gone when the app quits.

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

- A remote MCP that goes down while idle shows as connected until the next call or connection check.
- Servers that neither register apps by themselves nor accept a public client ID are not supported.
- Agents that set `CLAUDE_CONFIG_DIR`, `CODEX_HOME` or another config location are not detected.

See [ROADMAP.md](ROADMAP.md) for what comes next.

## License

Copyright 2026 Lucas Maciel. Licensed under the [Apache License 2.0](LICENSE).

For the terms covering icons, logos and the tokenizer, see [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).
