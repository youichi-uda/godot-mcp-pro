# Godot MCP Pro - Installation

日本語: [INSTALL.ja.md](INSTALL.ja.md)

This page is about the full version (the paid package). For the Free Edition see the [README](README.md#quick-start).

You need **Godot 4.4 or later**. The server runs on Node.js:

- **Windows:** included. Nothing else to install or download.
- **macOS and Linux:** if there is no Node.js 18 or later, the setup offers to fetch the official one (about 60 MB from nodejs.org) into this folder. It checks the SHA-256, needs no password and leaves the rest of the system as it is.

A Node.js 18 or later that is already installed is used instead, except 26.0.0 to 26.15.0, which have a critical vulnerability (CVE-2026-143945). Please update such a version to 26.15.1 or later.

## Install

1. Extract the whole zip to a place where it can stay (the AI client starts the server from there).
2. Start the setup:
   - **Windows:** double-click `setup.cmd`. Windows may say that the publisher could not be verified, because the file has no digital signature. If the zip is the one you downloaded from the shop where you bought it, choose **Run**.
   - **macOS / Linux:** `sh setup.sh` in a terminal
3. Answer two questions: which Godot project, and which AI clients.
4. Open the project in Godot, then start your AI client in the project folder. The MCP Pro panel at the bottom of the editor shows a green dot once they are connected.

The setup copies the plugin into `addons/godot_mcp`, switches it on, adds the server to the configuration of your AI clients, and then checks the result by starting the server as the client would. Other servers and settings in those files stay as they are. Every file it changes is kept first.

Without questions:

```bash
sh setup.sh setup --project ~/games/mygame --client claude-code,codex --yes
```

(Windows: `setup.cmd setup …`.) On macOS and Linux `--yes` also agrees to fetching Node.js when it is missing.

Without `--client` it writes `.mcp.json` and the config files of other clients it finds in the project, such as `.cursor/mcp.json`. Clients set up for the whole computer (Codex, Claude Desktop, Cline) are only changed when named, or when the server is already in their config.

Clients: `claude-code`, `codex`, `claude-desktop`, `cursor`, `vscode`, `antigravity`, `gemini`, `windsurf`, `junie`, `opencode`, `cline`, or `all`. Add `--dry-run` to see what would change.

**Claude Desktop** without the setup: double-click `godot-mcp-pro.mcpb`. It only brings the server; install the plugin with `setup.cmd`, or copy `addons/godot_mcp` into the project and switch it on under *Project > Project Settings > Plugins*.

## When something does not work

| Command (`setup.cmd` / `sh setup.sh`) | What it does |
|---|---|
| `setup.cmd doctor --project <dir>` | Finds out what is wrong: Node.js, server, plugin, client configuration, ports, and whether the open editor answers, and other projects that are open. Changes nothing |
| `setup.cmd repair --project <dir>` | Fixes what doctor found |
| `setup.cmd undo` | Puts back every file the last run changed. `undo --list` shows all runs |

`undo` refuses a file that was edited after the setup, so your own changes are not lost.

**Node.js could not be fetched or does not start** (no connection, a proxy, an antivirus program, an old system): install Node.js 18 or later yourself (of 26 only 26.15.1 or later), the LTS version from [nodejs.org](https://nodejs.org) or with your package manager, and run the setup again. An interrupted download leaves nothing behind. Behind a proxy, set `https_proxy` before `sh setup.sh`; `GMP_NODE_MIRROR` names another address with the layout of `https://nodejs.org/dist`.

## Update

1. Close Godot and your AI client (Windows cannot replace the server's Node.js while it runs), then extract the new zip **over the old folder**, or next to it.
2. Run the setup again (or `repair`). It updates the plugin and keeps your mode, port and other settings. Then start Godot.

If Godot was open while the files of the plugin were replaced, close it and start it again. Until then the editor can go on with parts of the old version.

Existing configurations keep working as they are, with one exception in 1.24: if you start the server with `--http` and connect to it **from WSL, Docker or another computer**, add `--http-host` (see [HTTP](#http)). `setup.cmd check-update` tells you whether there is a newer version.

## Modes

Clients limit the number of tools or the size of their definitions in different ways. `--mode` chooses; without it the setup takes what fits the client.

| Mode | Tools | For |
|---|---|---|
| `full` (default) | 209 | Claude Code, Codex, Cursor, VS Code, Cline: they load tool definitions only when needed, or have room for them |
| `code` | 3 | Clients that put every definition into the context. The AI writes short JavaScript that calls the 209 tools |
| `3d` | 100 | Clients with a limit of 100 tools, for 3D work |
| `lite` | 94 | Clients with a limit of 100 tools (Windsurf, Junie, Gemini CLI) |
| `minimal` | 35 | OpenCode, local models with a small context |

`setup.cmd setup --project <dir> --client cursor --mode code` switches; the same with `--mode full` switches back.

## By hand

1. Copy `addons/godot_mcp` into the `addons` folder of your project and switch the plugin on under *Project > Project Settings > Plugins*.
2. Add the server to the MCP configuration of your client, for Claude Code `.mcp.json` in the project folder:

```json
{
  "mcpServers": {
    "godot-mcp-pro": {
      "command": "node",
      "args": ["/path/to/godot-mcp-pro/server/build/index.js"]
    }
  }
}
```

Without an installed Node.js, `command` is the full path of the copy in the package: `C:/…/runtime/win-x64/node.exe` on Windows, `/…/runtime/<system>/node` elsewhere once the setup has fetched it. The same goes for every `node …` command in these documents.

A mode goes behind the path: `"args": ["/path/to/…/index.js", "--code"]`.

Do not set `GODOT_MCP_PORT` unless you have a reason: the server takes a free port from 6505 to 6509 and the plugin finds it. For a port of your own choice per project (any number; needed for more than five AI sessions at a time), put the same number into `GODOT_MCP_PORT` and into the project setting `godot_mcp_pro/allowed_ports`: see "A port for each project" in [README.md](README.md#environment-variables). All variables are in [README.md](README.md#environment-variables).

**Several projects open in Godot?** Add `"env": { "GODOT_MCP_PROJECT": "C:/games/my-game" }` to the entry. The server then sends nothing to any other project. Without it, it uses the editor that connects first, which may not be the one you mean. `GODOT_MCP_PORT` and the project setting `godot_mcp_pro/allowed_ports` do not protect against that. The folder has to be right: since 1.25 a wrong one is refused in every case, and the error names both folders.

## HTTP

Only for clients that connect by URL. Start the server yourself and leave it running:

```bash
node /path/to/godot-mcp-pro/server/build/index.js --http
```

The address is `http://127.0.0.1:8001/mcp` (write `127.0.0.1`, not `localhost`); `--http-port <port>` changes the port. Several clients can use it at once, and a client that closes can connect again.

**Since 1.24 only this computer can connect.** From WSL, Docker or another computer, add `--http-host` with the address of this computer that they use, e.g. `--http --http-host 192.168.1.20`, and put the same address into the URL. `0.0.0.0` opens it on every network.

There is no authentication: whoever can reach that address can control the open editor, which includes running any GDScript on your computer. Use it only where you trust every device on the network.

## Tested on

| Platform | Status |
|---|---|
| Ubuntu 22.04 x64, Godot 4.4.1 and 4.8 stable | Verified for this version: the regression run without C#, in a container with a virtual X11 display and software rendering, and upgrading from 1.28.0 |
| Ubuntu 22.04 x64, Godot 4.5.1, 4.6.2 and 4.7.2 stable | Verified for this version: the tests of scenes, nodes, resource files and saving, in the same container. Not the whole regression run |
| macOS 27 on Apple silicon, Godot 4.4.1 and 4.8 stable | Verified for this version: the regression run without C# |
| Windows 11 x64, Godot 4.4.1 and 4.8 stable | Verified for this version: the regression run, and upgrading from 1.28.0. 4.6.2 with v1.27.0, 4.5.1 and 4.7.2 .NET with v1.26.0, not repeated for this version |
| C# with Godot .NET 4.4.1 and 4.8, Windows 11 | Verified for this version. **Not tried** on macOS and Linux |
| Setup without Node.js in the PATH: Windows 11 | Verified for this version: setup, doctor, undo, server start. Not with Godot |
| Setup without Node.js: macOS on Apple silicon, Ubuntu x64 | Verified for 1.30.3: fetching Node.js 26.15.1, setup, doctor, repair, undo, server start |
| Setup without Node.js: macOS on Intel, Linux arm64 | **Not tried** |
| Windows on ARM | **Not tried**. The included Node.js is the x64 one, which Windows 11 emulates |

Other distributions, Flatpak and Steam builds of Godot and Wayland sessions are untested. Claude Desktop has no Linux version.

## Help

abyo.software@gmail.com or [Discord](https://discord.gg/zJ2u5zNUBZ). Please add the output of `setup.cmd doctor`.
