# Installing Godot MCP Pro (Free Edition): steps for an AI agent

These steps are for an AI agent (Cline, Claude Code, Codex and others) that a user asked to set up Godot MCP Pro. They install the **Free Edition**: the MCP server with 63 tools and the Godot editor plugin. A person can follow the same steps; the [README](README.md) has the short version.

What the user needs: a Godot 4.4 or later project, and Windows, macOS or Linux. Node.js does not have to be installed first: the Windows download includes it, and on macOS and Linux the setup can fetch the official copy into its own folder.

## 1. Ask the user two things

- **The Godot project folder**: the folder that has `project.godot` in it. Do not guess it.
- **Where the server should stay**, for example `~/godot-mcp-pro-free` or `C:\Tools\godot-mcp-pro-free`. The AI client starts the server from this folder every time, so it must not be a temporary folder.

Ask the user to close this project in the Godot editor while the setup runs. With `--yes` the setup stops without changes when the project is open in an editor, or when an editor is open and it cannot tell which project that editor has.

## 2. Download the release zip

Use the zip named `godot-mcp-pro-free-v<version>.zip` from the latest release:

- Page: https://github.com/youichi-uda/godot-mcp-pro/releases/latest
- To find the file without a browser: `https://api.github.com/repos/youichi-uda/godot-mcp-pro/releases/latest` lists it under `assets`; take the `browser_download_url` of the asset whose `name` starts with `godot-mcp-pro-free-v` and ends with `.zip`. The same entry has its SHA-256 in `digest`.

Do **not** use *Code > Download ZIP* or the *Source code* files of the release: they have no built server.

## 3. Extract all of it

Extract the whole zip into the folder from step 1. Then this file must exist:

```
<server folder>/server/build/setup.js
```

The folder also holds `setup.cmd`, `setup.sh`, `addons/godot_mcp/` and, on Windows, `runtime/win-x64/node.exe`.

## 4. Run the setup without questions

Run it in the server folder. `<client>` is the AI client to set up: `cline`, `claude-code`, `codex`, `claude-desktop`, `cursor`, `vscode`, `antigravity`, `gemini`, `windsurf`, `junie` or `opencode`; several are separated by commas.

Windows (Command Prompt or PowerShell):

```
.\setup.cmd setup --project "<project folder>" --client <client> --yes
```

macOS / Linux:

```
sh setup.sh setup --project "<project folder>" --client <client> --yes
```

- Add `--dry-run` first to see what it would change without changing anything.
- On macOS and Linux without Node.js 18 or later, `--yes` also agrees to download the official Node.js (about 60 MB from nodejs.org) into `runtime/` of the server folder. Ask the user before you run it that way.

The setup copies the plugin to `addons/godot_mcp` in the project, enables it in `project.godot`, adds the server as `godot-mcp-pro` to the configuration of the client (other entries stay), backs up every file first and then checks the result. Each check line starts with `✓` when it passed. It ends with `Next:` and the path of the server folder.

**Cline:** the setup writes `~/.cline/data/settings/cline_mcp_settings.json`. If your MCP settings are in another file, set the environment variable `CLINE_MCP_SETTINGS_PATH` to that file before you run the setup, or add the entry by hand (step 6).

If the full version of Godot MCP Pro is set up already, the setup changes nothing and says so. Tell the user; do not add `--force` unless the user wants the Free Edition instead of the full version.

## 5. Restart and check

1. The user opens the project in the Godot editor. The *MCP Pro* panel appears at the bottom.
2. Restart the AI client, or reload its MCP servers, so that it starts the new server.
3. Call the tool `check_connection`. It says whether the editor is connected, and if not, why and how to fix it.

Without an AI client: `.\setup.cmd doctor --project "<project folder>"` (Windows) or `sh setup.sh doctor --project "<project folder>"` finds the cause and changes nothing. `repair` fixes what it found.

To take the setup back: `.\setup.cmd undo` (or `sh setup.sh undo`) puts back every file the last run changed.

## 6. By hand, if the setup cannot write the client's configuration

1. Copy `addons/godot_mcp` from the server folder into the project, so that the project has `addons/godot_mcp/plugin.cfg`.
2. Enable it in the Godot editor under *Project > Project Settings > Plugins*.
3. Add this to the MCP configuration of the client, with the absolute path of the server folder:

```json
{
  "mcpServers": {
    "godot-mcp-pro": {
      "command": "node",
      "args": ["<server folder>/server/build/index.js"]
    }
  }
}
```

`node` must be Node.js 18 or later. On Windows without Node.js, use the copy in the package: `"command": "<server folder>/runtime/win-x64/node.exe"`.

When the user has several Godot projects open at the same time, add `"env": { "GODOT_MCP_PROJECT": "<project folder>" }` to the entry, so that the server talks only to the editor of that project.

## Good to know

- The server runs on the user's computer. It listens on the first free port from 6505 to 6509 on 127.0.0.1, and the plugin connects to it. No account, no telemetry.
- The server can run code in the project. See [server/SECURITY.md](server/SECURITY.md).
- Updating: extract the new zip over the same folder and run the setup again.
- A paid full version with 209 tools uses the same plugin; see the [README](README.md#the-full-version). This file installs the Free Edition only.
