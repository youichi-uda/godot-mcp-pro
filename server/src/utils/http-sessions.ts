import type { McpServer } from "@modelcontextprotocol/sdk/server/mcp.js";
import { StreamableHTTPServerTransport } from "@modelcontextprotocol/sdk/server/streamableHttp.js";
import { randomUUID } from "node:crypto";
import type { RequestListener, ServerResponse } from "node:http";
import { isLocalUrl } from "./http-host.js";

/** Clients that went away without saying so are forgotten when more than this many are there. */
const MAX_SESSIONS = 50;

/**
 * Answers /mcp. Every client that connects gets a session with a server of its
 * own (`create`), so it can come back and others can join. `lost` is called when
 * the connection broke before an answer was through.
 * `onlyHere`: whether only programs on this computer may connect.
 */
export function httpHandler(create: () => { server: McpServer; lost: () => void }, onlyHere: () => boolean): RequestListener {
  const sessions = new Map<string, { transport: StreamableHTTPServerTransport; open: number; lost: () => void }>();
  /** Makes room, but never at the cost of a client that waits for an answer or listens. */
  const forget = () => {
    for (const { transport, open } of sessions.values()) {
      if (sessions.size <= MAX_SESSIONS) return;
      if (open === 0) void transport.close();
    }
  };
  const refuse = (res: ServerResponse, status: number, message: string) =>
    res.writeHead(status, { "content-type": "application/json" }).end(JSON.stringify({ jsonrpc: "2.0", error: { code: -32000, message }, id: null }));
  return async (req, res) => {
    try {
      if (new URL(req.url || "/", "http://localhost").pathname !== "/mcp") return void res.writeHead(404).end("Not Found");
      // A web page in the browser of this computer reaches this address, too.
      const names = [`http://${req.headers.host}`, req.headers.origin].filter((h) => h !== undefined);
      const strange = onlyHere() ? names.find((name) => !isLocalUrl(name)) : undefined;
      if (strange !== undefined) {
        return void refuse(res, 403, `Only programs on this computer may connect, under http://127.0.0.1 or http://localhost; this request came for or from ${strange}. For other addresses start the server with --http-host`);
      }
      const id = req.headers["mcp-session-id"];
      if (typeof id === "string") {
        const known = sessions.get(id);
        if (!known) return void refuse(res, 404, "Session not found"); // the client starts a new one
        sessions.delete(id); // to the end: the first one is the one not used for longest
        sessions.set(id, known);
        known.open++;
        res.once("close", () => {
          known.open--;
          if (req.method === "POST" && !res.writableFinished) known.lost();
        });
        return void (await known.transport.handleRequest(req, res));
      }
      const { server, lost } = create();
      const transport: StreamableHTTPServerTransport = new StreamableHTTPServerTransport({
        sessionIdGenerator: () => randomUUID(),
        onsessioninitialized: (sid) => {
          const session = { transport, open: 1, lost };
          res.once("close", () => session.open--);
          sessions.set(sid, session);
          forget();
        },
      });
      transport.onclose = () => void (transport.sessionId && sessions.delete(transport.sessionId));
      await server.connect(transport);
      await transport.handleRequest(req, res);
    } catch (err) {
      console.error(`[MCP] ${(err as Error).message}`);
      if (!res.headersSent) refuse(res, 500, "Internal error");
    }
  };
}
