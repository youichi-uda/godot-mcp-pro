export class GodotConnectionError extends Error {
  constructor(message: string) {
    super(message);
    this.name = "GodotConnectionError";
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
