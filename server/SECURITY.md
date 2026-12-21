# Security

**Whoever can reach the server or the plugin can run code as you.** `execute_game_script` runs GDScript in your game, scripts written by the AI run when the game is started, and there is no sandbox around them. Keep the project in Git and look at what the AI changes.

- The server listens on `127.0.0.1` only, on one port from 6505 to 6509 or the one in `GODOT_MCP_PORT`. Nothing is reachable from the network.
- `--http` (off by default, port 8001) also listens on `127.0.0.1`, and refuses requests whose `Host` or `Origin` is not this computer, so a web site in your browser cannot use it. Pages that this computer itself serves (`http://localhost:…`) can. **`--http-host <address>` opens it to the network, without a password.** Use it only where you trust every device; `Host` and `Origin` are not checked on an address that others can reach.
- The plugin connects to the ports 6505 to 6514 on your computer, or only to those in the project setting `godot_mcp_pro/allowed_ports`. Another program of yours that takes one of them first could give commands to the editor. Programs that run as you could change your files anyway.
- **Connection token** (optional): *Project Settings > Godot MCP Pro > require_connection_token*, or `GODOT_MCP_REQUIRE_TOKEN=1` for the editor. The plugin then writes a token to `user://mcp_auth_token`, and a server has to know it (it reads that file, or takes `GODOT_MCP_TOKEN`). This keeps out other users of the computer, not programs that run as you.
- Single tools can be switched off in the MCP Server panel of the editor.
- `runtime/win-x64/node.exe` in the zip is the unmodified file from nodejs.org, signed by the OpenJS Foundation. `setup.sh` downloads Node.js only when there is none and you agree, and uses it only if its SHA-256 is the one written in the script.
- The packages inside `build/` are listed in `THIRD_PARTY_LICENSES.txt`.

To report a problem that should not be public yet, open an issue that says only that you found one, or write to y1uda on [Discord](https://discord.gg/zJ2u5zNUBZ). Give the details after the answer.
