export class GodotConnectionError extends Error {
  constructor(message: string) {
    super(message);
    this.name = "GodotConnectionError";
  }
}

/** The connection ended while commands were waiting for their answers. */
export class ConnectionLostError extends GodotConnectionError {
  constructor(why: string) {
    super(why);
    this.name = "ConnectionLostError";
  }

  /** The same for one of the commands: what may have become of it, and what to do. */
  about(method: string, onlyReads: boolean, begun: "no" | "unknown"): ConnectionLostError {
    const end = onlyReads
      ? "It only reads, so call it again when the editor is back."
      : begun === "no"
        ? "The editor was busy with something else and had not begun with it. Look at the state before you call it again."
        : "It is not known what became of it: it may still be running, be carried out later, or be done. " +
          "Wait until the editor is back and look at the state before you call it again, or it may be done twice.";
    return new ConnectionLostError(`${this.message} before '${method}' was answered. ${end}`);
  }
}

export class GodotCommandError extends Error {
  public code: number;
  public data?: Record<string, unknown>;

  constructor(code: number, message: string, data?: Record<string, unknown>) {
    super(message);
    this.name = "GodotCommandError";
    this.code = code;
    this.data = data;
  }
}

export class TimeoutError extends Error {
  constructor(method: string, timeoutMs: number) {
    super(`Command '${method}' timed out after ${timeoutMs}ms`);
    this.name = "TimeoutError";
  }
}

export function formatErrorForMcp(error: unknown): string {
  if (error instanceof GodotCommandError) {
    let msg = `Godot error (${error.code}): ${error.message}`;
    // Surface runtime errors captured at timeout so the agent sees the actual
    // cause (a script error that paused the scene) instead of assuming the
    // game/connection is dead.
    const runtimeErrors = error.data?.runtime_errors;
    if (Array.isArray(runtimeErrors) && runtimeErrors.length > 0) {
      msg += `\nRuntime errors:\n${runtimeErrors
        .map((e) => `  - ${String(e)}`)
        .join("\n")}`;
    }
    if (error.data?.suggestion) {
      msg += `\nSuggestion: ${error.data.suggestion}`;
    }
    // The router lists what it knows; tools that need a newer Godot use the
    // same code without that.
    if (error.code === -32601 && error.data?.available_methods) {
      msg +=
        "\nThe plugin in this project is older than the server. Update it with " +
        "`setup.cmd repair --project <project folder>` (Windows) or `sh setup.sh repair --project <project folder>` from the Godot MCP Pro folder, then reopen the project in Godot.";
    }
    return msg;
  }
  if (error instanceof ConnectionLostError) {
    return `Connection error: ${error.message}`;
  }
  if (error instanceof GodotConnectionError) {
    // Only where it helps: the message may say so itself, or be about
    // something else than the plugin.
    const message = error.message.replace(/[.\s]+$/, "");
    const hint = /plugin is enabled|could not bind|could not serialize|nothing was sent/i.test(message) ? "" : " Make sure the Godot MCP Pro plugin is enabled in your Godot editor.";
    return `Connection error: ${message}.${hint}`;
  }
  if (error instanceof TimeoutError) {
    return error.message;
  }
  if (error instanceof Error) {
    return error.message;
  }
  return String(error);
}
