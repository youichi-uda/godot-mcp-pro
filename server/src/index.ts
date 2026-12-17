#!/usr/bin/env node

import { McpServer } from "@modelcontextprotocol/sdk/server/mcp.js";
import { StdioServerTransport } from "@modelcontextprotocol/sdk/server/stdio.js";
import { createServer, type Server } from "node:http";
import type { AddressInfo } from "node:net";
import { GodotConnection } from "./godot-connection.js";
import { VERSION } from "./edition.js";
import { INSTRUCTIONS } from "./instructions.js";
import { registerTools } from "./tools/register-all.js";
import { httpHostFrom, inUrl, isLoopback } from "./utils/http-host.js";
import { httpHandler } from "./utils/http-sessions.js";
import { listSingleTypes } from "./utils/json-schema.js";
import { checkParamNames } from "./utils/unknown-params.js";

const HTTP_MODE = process.argv.includes("--http");
const HTTP_PORT = parseInt(
  process.argv.find((_, i, a) => a[i - 1] === "--http-port") ||
    process.env.GODOT_MCP_HTTP_PORT ||
    "8001"
);

const explicitPort = process.env.GODOT_MCP_PORT;
// Optional: how long a tool call waits for the editor to dial in before
// failing with "not connected" (default 0 = fail at once).
const connectWaitMs = parseInt(process.env.GODOT_MCP_CONNECT_WAIT_MS || "0", 10);
// The first call of an AI client often comes before the editor has found this server.
const startWaitMs = process.env.GODOT_MCP_CONNECT_WAIT_MS ? 0 : 5000;
const godot = new GodotConnection(
  parseInt(explicitPort || "6505"),
  !!explicitPort,
  { connectWaitMs: Number.isFinite(connectWaitMs) ? connectWaitMs : 0, startWaitMs }
);

/** One MCP server for one client; they share the connection to Godot. */
function createMcpServer(): { server: McpServer; toolCount: number; lost: () => void } {
  const server = new McpServer({ name: "godot-mcp-pro-free", version: VERSION }, { instructions: INSTRUCTIONS });
  const connection = godot.forClient();
  const toolCount = registerTools(server, connection);
  listSingleTypes(server);
  checkParamNames(server, connection);
  return { server, toolCount, lost: () => connection.answerLost() };
}

// Start server
async function main() {
  const httpHost = HTTP_MODE ? httpHostFrom(process.argv) : "";
  // Attempt initial connection to Godot (non-blocking).
  // If this fails (all ports occupied, etc.), sendCommand retries the bind on
  // each call, so the session self-heals once a port frees up — no restart.
  godot.connect().catch((err) => {
    console.error(
      `[MCP] Failed to start WebSocket server: ${err.message}`
    );
  });

  if (HTTP_MODE) {
    // Streamable HTTP transport — clients connect via http://host:port/mcp
    const { toolCount } = createMcpServer();
    const httpServer: Server = createServer(httpHandler(createMcpServer, () => isLoopback((httpServer.address() as AddressInfo).address)));

    httpServer.once("error", (err) => {
      console.error(`[MCP] Cannot listen on ${inUrl(httpHost)}:${HTTP_PORT}: ${err.message}`);
      process.exit(1);
    });
    httpServer.listen(HTTP_PORT, httpHost, () => {
      // What it really listens on: a host name may have led elsewhere.
      const { address, port } = httpServer.address() as AddressInfo;
      console.error(
        `[MCP] Godot MCP Pro Free Edition v${VERSION} started (${toolCount} tools, HTTP transport on http://${inUrl(address)}:${port}/mcp)`
      );
      if (!isLoopback(address)) {
        console.error(
          `[MCP] WARNING: ${address} can be reached from other computers and there is no authentication. ` +
            "Whoever reaches it can control the open Godot editor, which includes running any GDScript on this computer. " +
            "Leave out --http-host to accept connections from this computer only."
        );
      }
    });
  } else {
    // Default stdio transport
    const { server, toolCount } = createMcpServer();
    await server.connect(new StdioServerTransport());
    // The MCP client closes stdin when it is done with us. Without this the
    // process lingers, holding its port and its port-registry entry, so the
    // editor keeps a connection to a server nobody can talk to.
    const shutdown = () => {
      godot.disconnect();
      process.exit(0);
    };
    process.stdin.once("end", shutdown);
    process.stdin.once("close", shutdown);
    console.error(`[MCP] Godot MCP Pro Free Edition v${VERSION} started (${toolCount} tools, stdio transport)`);
  }
}

main().catch((err) => {
  console.error("[MCP] Fatal error:", err);
  process.exit(1);
});
