import { McpServer } from "@modelcontextprotocol/sdk/server/mcp.js";
import { GodotConnection } from "../godot-connection.js";
import { createAnnotatingServer } from "../utils/read-only.js";
import { registerAnimationTools } from "./animation-tools.js";
import { registerConnectionTools } from "./connection-tools.js";
import { registerEditorTools } from "./editor-tools.js";
import { registerInputMapTools } from "./input-map-tools.js";
import { registerInputTools } from "./input-tools.js";
import { registerNodeTools } from "./node-tools.js";
import { registerPhysicsTools } from "./physics-tools.js";
import { registerProjectTools } from "./project-tools.js";
import { registerResourceTools } from "./resource-tools.js";
import { registerRuntimeTools } from "./runtime-tools.js";
import { registerScene3DTools } from "./scene-3d-tools.js";
import { registerSceneTools } from "./scene-tools.js";
import { registerScriptTools } from "./script-tools.js";
import { registerThemeTools } from "./theme-tools.js";
import { registerTilemapTools } from "./tilemap-tools.js";
import { registerCheckConnection } from "./check-connection.js";
import { registerEditionInfo } from "./edition-info.js";

/** Registers every tool and returns their number. */
export function registerTools(server: McpServer, godot: GodotConnection): number {
  let count = 0;
  const counting = new Proxy(server, {
    get(target, prop, receiver) {
      if (prop !== "tool") return Reflect.get(target, prop, receiver);
      return (...args: unknown[]) => {
        count++;
        return (target.tool as Function).apply(target, args);
      };
    },
  });
  const target = createAnnotatingServer(counting);
  registerAnimationTools(target, godot);
  registerConnectionTools(target, godot);
  registerEditorTools(target, godot);
  registerInputMapTools(target, godot);
  registerInputTools(target, godot);
  registerNodeTools(target, godot);
  registerPhysicsTools(target, godot);
  registerProjectTools(target, godot);
  registerResourceTools(target, godot);
  registerRuntimeTools(target, godot);
  registerScene3DTools(target, godot);
  registerSceneTools(target, godot);
  registerScriptTools(target, godot);
  registerThemeTools(target, godot);
  registerTilemapTools(target, godot);
  registerCheckConnection(target, godot);
  registerEditionInfo(target);
  return count;
}
