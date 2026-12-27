import { McpServer } from "@modelcontextprotocol/sdk/server/mcp.js";
import { z } from "zod";
import { GodotConnection } from "../godot-connection.js";
import { formatErrorForMcp } from "../utils/errors.js";
import { coerceNumber } from "../utils/zod-coerce.js";

/**
 * How long to wait for a sequence: what the add-on allows it (its frames at 10
 * per second plus 30 s, at most 600 s; see input_commands.gd) and 30 s more,
 * because it may first wait for its turn behind other input.
 */
export function sequenceTimeoutMs(params: {
  events: Array<{ type: string; frames?: number; text?: string }>;
  frame_delay?: number;
}): number {
  const delay = params.frame_delay ?? 1;
  let frames = 0;
  if (delay > 0) {
    for (const e of params.events) frames += delay * (e.type === "text" ? [...(e.text ?? "")].length * 2 : 1) + (e.type === "wait" ? Math.max(e.frames ?? 30, 0) : 0);
  }
  return (Math.min(30 + frames / 10, 600) + 30) * 1000;
}

type KeyAnswer = { hold_supported?: boolean; event?: { meta?: boolean } };

/** An add-on before 1.32 does not know Cmd, and presses the key alone. */
function withoutCmd(meta: boolean | undefined, known: unknown): { note?: string } {
  if (!meta || known === true) return {};
  return { note: "The key was sent without Cmd: the add-on in this project is older than the server. Update the add-on, then start Godot again." };
}

export function registerInputTools(
  server: McpServer,
  godot: GodotConnection
): void {
  server.tool(
    "simulate_key",
    "Simulate a keyboard key press or release in the running game, or type a text with `text`: for a field, click into it first; the answer (focus) names each control that had the focus while the keys were sent, with its text before and after. It does not say whether a control took them: compare the texts, and look at the game when they do not tell. For one key use `keycode`. Use `duration` to hold a key for a set time (auto-releases after). Without duration: keys are NOT auto-released — you must explicitly call with pressed=false to release them. Events carry the device id of real keyboard input (InputEvent.DEVICE_ID_KEYBOARD = 16 on Godot 4.7+, 0 before), so game code that checks event.device treats them as keyboard.",
    {
      keycode: z.string().optional().describe("Key constant (e.g. 'KEY_SPACE', 'KEY_W', 'KEY_ESCAPE'). Required unless text is given"),
      text: z.string().optional().describe("Text to type, instead of keycode: any language, up to 500 characters, a line break is Enter. Presses and releases by itself, and answers with what had the focus, and its text before and after"),
      pressed: z.boolean().optional().describe("true for press, false for release (default: true)"),
      duration: coerceNumber().optional().describe("Hold duration in seconds, more than 0 (e.g. 1.5). Key is pressed, held for this duration, then auto-released. Cannot be used with pressed=false."),
      shift: z.boolean().optional().describe("Shift modifier (default: false)"),
      ctrl: z.boolean().optional().describe("Ctrl modifier (default: false)"),
      alt: z.boolean().optional().describe("Alt modifier (default: false)"),
      meta: z.boolean().optional().describe("Meta/Cmd modifier (default: false)"),
    },
    async (params) => {
      try {
        // Some models fill in every parameter: an empty text next to a keycode is none.
        if (params.keycode && params.text === "") delete params.text;
        if (params.text !== undefined) {
          // An add-on before 1.31 would press the key and leave it down.
          if (params.keycode) throw new Error("Nothing was sent: give either a keycode (one key) or a text, not both");
          if (params.duration !== undefined) throw new Error("Nothing was sent: a text is pressed and released by itself, so it takes no duration");
          const typed = await godot.sendCommand("simulate_key", params, sequenceTimeoutMs({ events: [{ type: "text", text: params.text }] })).catch((e: Error) => {
            // Before 1.31 a keycode was required.
            if (/missing required parameter: keycode/i.test(e.message)) throw new Error("Nothing was sent: the add-on in this project is older than the server and cannot type a text. Update the add-on, then start Godot again.");
            throw e;
          });
          return { content: [{ type: "text", text: JSON.stringify(typed) }] };
        }
        if (params.duration !== undefined) {
          if (!(params.duration > 0)) throw new Error(`Nothing was sent: duration must be more than 0 seconds, not ${params.duration}`);
          if (params.pressed === false) throw new Error("Nothing was sent: duration holds a key down, so it cannot be used with pressed: false");
          const { duration, ...keyParams } = params;
          // The game schedules the release itself, timed from when the press
          // is actually dispatched (it may wait behind a running sequence).
          // A v1.17+ addon answers only once the game confirms the release,
          // so allow the hold plus queueing time (the addon's own grace is 30s,
          // and it waits for its turn behind other input before that).
          const pressResult = (await godot.sendCommand(
            "simulate_key",
            { ...keyParams, pressed: true, hold_sec: duration },
            (duration + 60) * 1000
          )) as KeyAnswer | undefined;
          // An addon older than v1.17.0 ignores hold_sec: hold here, then release.
          if (!pressResult?.hold_supported) {
            await new Promise(resolve => setTimeout(resolve, duration * 1000));
            await godot.sendCommand("simulate_key", { ...keyParams, pressed: false });
          }
          return { content: [{ type: "text", text: JSON.stringify({
            event: { keycode: params.keycode, duration, shift: params.shift, ctrl: params.ctrl, alt: params.alt, meta: params.meta, auto_released: true },
            sent: true,
            ...withoutCmd(params.meta, pressResult?.event?.meta),
          }) }] };
        }
        const result = (await godot.sendCommand("simulate_key", params)) as KeyAnswer;
        return { content: [{ type: "text", text: JSON.stringify({ ...result, ...withoutCmd(params.meta, result?.event?.meta) }) }] };
      } catch (e) {
        return { content: [{ type: "text", text: formatErrorForMcp(e) }], isError: true };
      }
    }
  );

  server.tool(
    "simulate_mouse_click",
    "Simulate a mouse button click at a position in the running game. By default sends both press and release (auto_release) so UI buttons work correctly. Like real mouse input, events use device id InputEvent.DEVICE_ID_MOUSE (32) on Godot 4.7+ and 0 before.",
    {
      x: z.number().optional().describe("X position in viewport (default: 0). A press outside the view is refused"),
      y: z.number().optional().describe("Y position in viewport (default: 0)"),
      button: z.number().optional().describe("Mouse button index: 1=left, 2=right, 3=middle, 4-7=wheel up/down/left/right, 8/9=side buttons (default: 1)"),
      pressed: z.boolean().optional().describe("true for press, false for release (default: true)"),
      double_click: z.boolean().optional().describe("Double click (default: false)"),
      auto_release: z.boolean().optional().describe("Auto-send release after press so buttons fire (default: true). Set false for drag operations."),
    },
    async (params) => {
      try {
        const result = await godot.sendCommand("simulate_mouse_click", params);
        return { content: [{ type: "text", text: JSON.stringify(result) }] };
      } catch (e) {
        return { content: [{ type: "text", text: formatErrorForMcp(e) }], isError: true };
      }
    }
  );

  server.tool(
    "simulate_mouse_move",
    "Simulate mouse movement in the running game. Use x/y for absolute viewport positioning (UI interaction), or relative_x/relative_y for relative motion (camera rotation in 3D games, FPS-style look). For 3D camera rotation: relative_x rotates yaw (negative = look left, positive = look right), relative_y rotates pitch (negative = look up, positive = look down). Typical values: 200-400px for a ~90° turn. The game gets the event; code that asks get_global_mouse_position() instead gets the real pointer's place when the game has a window.",
    {
      x: z.number().optional().describe("Absolute X position in viewport (for UI interaction). Without x and y the pointer stays where it was"),
      y: z.number().optional().describe("Absolute Y position in viewport (for UI interaction)"),
      relative_x: z.number().optional().describe("Relative X movement in pixels. For 3D camera: negative = look left, positive = look right. ~400px ≈ 180° turn"),
      relative_y: z.number().optional().describe("Relative Y movement in pixels. For 3D camera: negative = look up, positive = look down"),
      button_mask: z.number().optional().describe("Mouse button mask to simulate drag. 1=left button held, 2=right button held, 4=middle button held. Required for drag operations like camera pan. (default: 0)"),
      unhandled: z.boolean().optional().describe("Force event to bypass GUI layer and go directly to _unhandled_input(). Auto-enabled when button_mask > 0. Use for camera pan/drag when UI overlays consume mouse events. (default: false)"),
    },
    async (params) => {
      try {
        const result = await godot.sendCommand("simulate_mouse_move", params);
        return { content: [{ type: "text", text: JSON.stringify(result) }] };
      } catch (e) {
        return { content: [{ type: "text", text: formatErrorForMcp(e) }], isError: true };
      }
    }
  );

  server.tool(
    "simulate_action",
    "Simulate a Godot Input Action (e.g. 'jump', 'move_left') in the running game. With `duration` it is pressed, held and released; without it the action STAYS pressed until you send pressed: false, and a second press before that does nothing for games that use Input.is_action_just_pressed().",
    {
      action: z.string().describe("Action name as defined in Input Map (e.g. 'jump', 'move_left')"),
      pressed: z.boolean().optional().describe("true for press, false for release (default: true)"),
      strength: z.number().optional().describe("Action strength 0.0-1.0 (default: 1.0)"),
      duration: coerceNumber().optional().describe("Press, hold for this many seconds, then release, e.g. 0.1 for a jump, 1.5 to walk. Answers after the release."),
    },
    async (params) => {
      try {
        const hold = params.duration;
        const result = (await godot.sendCommand(
          "simulate_action", params, hold !== undefined && hold > 0 ? (hold + 60) * 1000 : undefined
        )) as Record<string, unknown>;
        if (hold !== undefined && result?.released !== true) {
          result.note = "The add-on in this project is older than the server and does not know duration: the action is still pressed. Send pressed: false.";
        }
        return { content: [{ type: "text", text: JSON.stringify(result) }] };
      } catch (e) {
        return { content: [{ type: "text", text: formatErrorForMcp(e) }], isError: true };
      }
    }
  );

  server.tool(
    "simulate_sequence",
    "Simulate a sequence of input events with optional frame delays between them. Useful for complex input patterns like press W → wait 30 frames → press Space → wait → release all; a pause is an event {type: 'wait', frames: 30}, and {type: 'text', text: 'Hello'} types a text into the field that has the focus. " +
      "Returns at once while the game plays the input in the background; pass wait_until_done: true to get the answer after the last event, e.g. before reading the result. " +
      "Frames are drawn frames, not time and not physics ticks: where nothing limits the frame rate to 60 (headless, VSync off, a fast display) the same number of frames is shorter and a character moves less. To hold a key for a time use simulate_key with duration. " +
      "After the sequence, get_game_screenshot and get_game_node_properties show the result.",
    {
      events: z.array(z.object({
        type: z.string().describe("Event type: 'key', 'text', 'mouse_button', 'mouse_motion', 'action', or 'wait' (a pause step; needs frame_delay >= 1)"),
        frames: z.number().optional().describe("For 'wait': extra drawn frames to wait before the next event (default 30)"),
        keycode: z.string().optional().describe("For 'key': key constant (e.g. 'KEY_SPACE')"),
        text: z.string().optional().describe("For 'text': the text to type, up to 500 characters; a line break is Enter. With wait_until_done the answer (focus) names what had the focus, and its text before and after"),
        action: z.string().optional().describe("For 'action': action name"),
        button: z.number().optional().describe("For 'mouse_button': button index"),
        pressed: z.boolean().optional().describe("Press state (default: true)"),
        x: z.number().optional().describe("X position for mouse events (default: where the pointer is)"),
        y: z.number().optional().describe("Y position for mouse events (default: where the pointer is)"),
        relative_x: z.number().optional().describe("Relative X for mouse_motion"),
        relative_y: z.number().optional().describe("Relative Y for mouse_motion"),
        button_mask: z.number().optional().describe("Mouse button mask for mouse_motion drag: 1=left, 2=right, 4=middle"),
        unhandled: z.boolean().optional().describe("Bypass GUI, send directly to _unhandled_input. Auto-enabled for mouse_motion with button_mask > 0"),
        shift: z.boolean().optional(),
        ctrl: z.boolean().optional(),
        alt: z.boolean().optional(),
        meta: z.boolean().optional().describe("For 'key': Cmd on a Mac"),
        strength: z.number().optional(),
        double_click: z.boolean().optional(),
      })).describe("Array of input events to send"),
      frame_delay: z.number().optional().describe("Frames to wait between events (default: 1, 0 = all in one frame)"),
      wait_until_done: z.boolean().optional().describe("Answer only when the game has played the last event and the pause after it (default: false)"),
    },
    async (params) => {
      try {
        const wait = params.wait_until_done === true;
        const result = (await godot.sendCommand(
          "simulate_sequence", params, wait ? sequenceTimeoutMs(params) : undefined
        )) as Record<string, unknown>;
        const { meta, ...sent } = result;
        const answer: Record<string, unknown> = { ...sent, ...withoutCmd(params.events.some((e) => e.meta === true), meta) };
        if (wait && result.completed !== true) {
          answer.note = (answer.note ? `${answer.note} ` : "") +
            "The add-on in this project is older than the server and did not wait; the input may still be playing.";
        }
        return { content: [{ type: "text", text: JSON.stringify(answer) }] };
      } catch (e) {
        return { content: [{ type: "text", text: formatErrorForMcp(e) }], isError: true };
      }
    }
  );
}
