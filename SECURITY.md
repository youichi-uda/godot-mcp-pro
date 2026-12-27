# Security

This page is about the full version and the plugin. For the server of the Free
Edition see [server/SECURITY.md](server/SECURITY.md).

This document describes what Godot MCP Pro does and does not protect against. It
is deliberately specific about the weak points, because a vague assurance is
worse than none.

## Trust model

**The trust boundary is any process running as your user on your machine.**
Inside it there is no further protection. Outside it there is no exposure,
unless you open the server to a network yourself with `--http-host` (see below).

- Both port ranges bind to `127.0.0.1` only — `6505–6509` for MCP servers,
  `6510–6514` for `godot-cli`. Nothing is reachable from the network.
- `--http` (off by default, port 8001) also listens on `127.0.0.1` only.
  **Up to 1.23 it was open on every network interface**, although it printed
  `127.0.0.1`: update if you use it.
  A web page in your browser can send requests to `127.0.0.1`, too. **Up to
  1.24 a page that led its own name there (DNS rebinding) could use the tools.**
  Now the server refuses every request whose `Host` or `Origin` is not this
  computer.
- **The exception is `--http-host <address>`.** It opens that HTTP port on the
  address you name, and there is no authentication: whoever can reach it can
  control the open editor, which includes running any GDScript on your
  computer. The server says so when it starts. Use it only on a network where
  you trust every device, and name one address instead of `0.0.0.0` (all of them).
  `Host` and `Origin` are not checked then, because the server cannot know under
  which names it is reached.
- The MCP server is a local Node process your client launches. Its only runtime
  dependencies are `@modelcontextprotocol/sdk` and `ws`.
- `runtime/win-x64/node.exe` in the zip is the unmodified file from nodejs.org,
  signed by the OpenJS Foundation; its SHA-256 is in the `SHASUMS256.txt` of that
  version. `setup.sh` downloads Node.js only when there is none and you agree,
  and does not use a file whose SHA-256 differs from the one written in it.
  Either copy is used only to run this server. It is updated with new releases
  of Godot MCP Pro; a Node.js 18 or later installed by yourself comes first,
  except 26.0.0 to 26.15.0 (CVE-2026-143945), which the setup does not use.
- The addon is plain GDScript, shipped in the release and mirrored in the public
  repository, so it can be read without being run.

A local process capable of attacking this could already edit your project files
directly. The addon does not widen that boundary much — but it does make
crossing it more convenient, which is the part worth understanding.

## Dependencies

`server/build` in the zip holds every package the server needs; none is
downloaded when you install it. What is inside is listed in
`server/THIRD_PARTY_LICENSES.txt`. `npm audit` in the source folder covers more:
packages the MCP SDK brings along and the server never loads, and the tools it
is built and tested with.

State on 17 December 2026, for 1.25 (the packages are the same as in 1.24;
`npm audit` lists nothing new):

- Updated in 1.24 because they are in the server: the MCP SDK (no limit on the size of a
  request, relevant with `--http`), `ws` (a local program could exhaust the
  memory of the server), `zod`, `fast-uri` and `@hono/node-server`.
- The two critical entries (`cross-spawn`, `proxy-addr`) were never in it. They
  are updated as well.
- **Still listed, moderate:** [GHSA-rmxm-3fg6-px4f](https://github.com/advisories/GHSA-rmxm-3fg6-px4f)
  in `@hono/node-server`, which the MCP SDK depends on. It is about
  serving static files, which this server does not do; that code is not in the
  build. The version without it needs Node.js 20, and the server supports 18.

## The editor dials out

This is the least obvious property and the one most worth knowing.

Each MCP server **listens** on a port in its range, and the Godot plugin
**connects out** to every port in that range. The plugin is the client; the
server is not.

The consequence: a process that binds one of those ports before the real server
does will receive the editor's connection, and can then issue any command the
plugin accepts — including `execute_editor_script`, which runs arbitrary
GDScript inside the editor process.

By default there is **no authentication on that connection**. See
[Connection token](#connection-token-optional) for an opt-in mitigation, and note
its limits: a process running as *you* can read the token file, so the token
does not defend against a same-user attacker. It defends against other users on
a shared machine and against cross-project mix-ups.

## `execute_editor_script` is not sandboxed

The tool refuses code whose text contains `ResourceSaver.save(`,
`ProjectSettings.save(`, `ConfigFile.save(`, `DirAccess` mutations, or
`FileAccess.open` in a write mode. `allow_unsafe_editor_io=true` overrides it.

**This is an accident guard, not a security control.** It is a string match on
the submitted source. Code that assembles such a call dynamically walks past it,
and many destructive APIs are not on the list at all. Its purpose is to stop an
agent from clobbering an open resource by mistake.

If you need the editing tools without arbitrary execution, disable
`execute_editor_script` — see below.

## Code mode is not a sandbox against an attacker

With `--code`, the AI writes JavaScript that runs in a worker thread of the
server with a time limit, without access to files, the network or modules. That
keeps mistakes contained. It is built on Node's `vm` module, which Node itself
does not call a security boundary, and the code can call every tool, including
`execute_editor_script`.

## Recordings hold what was typed

`repro_record` keeps every key, click and picture of the recorded game in
`res://.godot_mcp/repros/`. Do not type real passwords into a game while
recording. Recordings are not ignored by Git, so that a team can share them
(only the results of replays are): look at one before you commit it.

## Reducing the surface

- **Per-tool disabling.** The MCP Server status panel in the editor lets you
  switch individual tools off; the router then refuses them with `-32603`. This
  is the lever for running without `execute_editor_script`, or without the
  runtime tools.
- **Smaller modes.** Starting the server with `--minimal` or `--lite` registers
  a reduced tool set, which lowers the surface as a side effect.
- **Write guards.** Tools refuse to overwrite scenes and scripts that are open in
  the editor unless `force=true`, and refuse to write to a path whose extension
  does not match the kind of file they produce. These exist for correctness, but
  they also blunt accidental damage.

## Connection token (optional)

Disabled by default; enabling it changes nothing for clients that do not use it.

When enabled, the plugin generates a random token at startup, writes it to
`user://mcp_auth_token`, and requires a connecting server to prove it knows the
token before any command is accepted. A server presents it via the
`GODOT_MCP_TOKEN` environment variable or by reading the same file.

Enable it in the editor: **Project → Project Settings → Godot MCP Pro →
`require_connection_token`**, or set the environment variable
`GODOT_MCP_REQUIRE_TOKEN=1` before launching the editor.

What it protects against:

- Another user on a shared machine binding the port range first.
- A server belonging to a different project connecting by accident.

What it does **not** protect against:

- A process running as you. It can read `user://mcp_auth_token` exactly as the
  legitimate server does.

## Reporting a vulnerability

Open a GitHub issue for anything already public, or contact the author directly
for something that should be handled quietly first. Please include the version
(`plugin.cfg` and the server's `package.json`), your OS, and the smallest
reproduction you can manage.
