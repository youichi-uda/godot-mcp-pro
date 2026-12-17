import { describe, expect, it } from "vitest";
import { McpServer } from "@modelcontextprotocol/sdk/server/mcp.js";
import { registerInputTools, sequenceTimeoutMs } from "../src/tools/input-tools.js";

type Handler = (params: unknown) => Promise<{ content: Array<{ text: string }>; isError?: boolean }>;

/** The simulate_sequence handler, with an editor that gives `answer`. */
function sequence(answer: Record<string, unknown>) {
  const calls: Array<[string, unknown, number | undefined]> = [];
  let handler: Handler;
  const server = {
    tool: (name: string, ...rest: unknown[]) => {
      if (name === "simulate_sequence") handler = rest[rest.length - 1] as Handler;
    },
  } as unknown as McpServer;
  registerInputTools(server, {
    sendCommand: async (method: string, params: unknown, timeout?: number) => {
      calls.push([method, params, timeout]);
      return { ...answer };
    },
  } as never);
  return { run: async (params: object) => JSON.parse((await handler(params)).content[0].text), calls };
}

const events = [{ type: "key" }, { type: "wait", frames: 600 }, { type: "wait" }];

describe("simulate_sequence", () => {
  it("gives a long sequence the time it needs, and no more than ten minutes", () => {
    expect(sequenceTimeoutMs({ events: [{ type: "key" }] })).toBe(60_100);
    expect(sequenceTimeoutMs({ events })).toBe(60_000 + 63_300);
    expect(sequenceTimeoutMs({ events, frame_delay: 0 })).toBe(60_000);
    expect(sequenceTimeoutMs({ events: [{ type: "wait", frames: 1e9 }] })).toBe(630_000);
  });

  it("waits that long only when asked to", async () => {
    const s = sequence({ sent: true, completed: true });
    expect(await s.run({ events, wait_until_done: true })).toEqual({ sent: true, completed: true });
    expect(s.calls[0][2]).toBe(123_300);
    await s.run({ events });
    expect(s.calls[1][2]).toBeUndefined();
  });

  it("says so when an older add-on did not wait", async () => {
    const s = sequence({ sent: true });
    expect((await s.run({ events, wait_until_done: true })).note).toContain("older than the server");
    expect((await s.run({ events })).note).toBeUndefined();
  });
});
