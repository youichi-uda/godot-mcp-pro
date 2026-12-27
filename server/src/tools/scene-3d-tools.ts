import { McpServer } from "@modelcontextprotocol/sdk/server/mcp.js";
import { z } from "zod";
import { GodotConnection } from "../godot-connection.js";
import { formatErrorForMcp } from "../utils/errors.js";

export function registerScene3DTools(
  server: McpServer,
  godot: GodotConnection
): void {

  // ─── 3. set_material_3d ────────────────────────────────────────────────

  server.tool(
    "set_material_3d",
    "Create and apply a StandardMaterial3D to a MeshInstance3D. Each call makes a new one: not_kept lists what the material before had and this one has not. Configure PBR properties: albedo color/texture, metallic, roughness, ambient occlusion, emission, transparency, normal maps. orm_texture assigns a packed occlusion/roughness/metallic map (glTF/Substance convention R=AO, G=roughness, B=metallic) to all three slots with the right channels. Can save the material as a .tres (save_path) and apply it as material_override for every surface (target='override'). Textures that cannot be loaded are listed in missing_textures.",
    {
      node_path: z
        .string()
        .describe("Path to the MeshInstance3D node"),
      surface_index: z
        .number()
        .optional()
        .describe("Surface index to apply material to (default: 0)"),
      albedo_color: z
        .any()
        .optional()
        .describe(
          "Albedo color as Color string 'Color(r,g,b,a)', hex '#ff0000', or object {r,g,b,a}. An alpha below 1 needs transparency"
        ),
      albedo_texture: z
        .string()
        .optional()
        .describe("Path to albedo texture (res://path/to/texture.png)"),
      metallic: z
        .number()
        .optional()
        .describe("Metallic value 0.0-1.0; Godot multiplies it by the metallic map (default: 1.0 when metallic_texture or orm_texture is given, else 0.0)"),
      roughness: z
        .number()
        .optional()
        .describe("Roughness value 0.0-1.0 (default: 1.0)"),
      metallic_texture: z
        .string()
        .optional()
        .describe("Path to metallic texture"),
      roughness_texture: z
        .string()
        .optional()
        .describe("Path to roughness texture"),
      normal_texture: z
        .string()
        .optional()
        .describe("Path to normal map texture (auto-enables normal mapping). Godot expects OpenGL-style (Y+) normal maps."),
      normal_scale: z
        .number()
        .optional()
        .describe("Normal map strength (default: 1.0)"),
      orm_texture: z
        .string()
        .optional()
        .describe("Packed ORM texture: R = ambient occlusion, G = roughness, B = metallic. Sets ao_texture/roughness_texture/metallic_texture to it with channels RED/GREEN/BLUE and enables AO. Separate *_texture / *_channel params override individual slots."),
      ao_texture: z
        .string()
        .optional()
        .describe("Path to an ambient occlusion texture (enables AO)"),
      ao_texture_channel: z
        .enum(["RED", "GREEN", "BLUE", "ALPHA", "GRAYSCALE"])
        .optional()
        .describe("Channel of ao_texture to read (default: RED)"),
      ao_light_affect: z
        .number()
        .optional()
        .describe("How much AO also darkens direct light, 0.0-1.0 (default: 0.0)"),
      metallic_texture_channel: z
        .enum(["RED", "GREEN", "BLUE", "ALPHA", "GRAYSCALE"])
        .optional()
        .describe("Channel of metallic_texture to read (default: RED; BLUE with orm_texture)"),
      roughness_texture_channel: z
        .enum(["RED", "GREEN", "BLUE", "ALPHA", "GRAYSCALE"])
        .optional()
        .describe("Channel of roughness_texture to read (default: RED; GREEN with orm_texture)"),
      emission: z
        .any()
        .optional()
        .describe(
          "Emission color (auto-enables emission). Color string or hex"
        ),
      emission_color: z
        .any()
        .optional()
        .describe("Alias for emission"),
      emission_energy: z
        .number()
        .optional()
        .describe("Emission energy multiplier (default: 1.0)"),
      emission_texture: z
        .string()
        .optional()
        .describe("Path to emission texture"),
      transparency: z
        .string()
        .optional()
        .describe(
          "Transparency mode: DISABLED, ALPHA, ALPHA_SCISSOR, ALPHA_HASH, ALPHA_DEPTH_PRE_PASS"
        ),
      cull_mode: z
        .string()
        .optional()
        .describe("Cull mode: BACK, FRONT, DISABLED"),
      target: z
        .enum(["surface", "override"])
        .optional()
        .describe("'surface' (default) sets the surface override material at surface_index; 'override' sets material_override, covering every surface"),
      save_path: z
        .string()
        .optional()
        .describe("Also save the material to this new res:// path (.tres/.res/.material; a file that exists is refused, change it with edit_resource) and reference it from the node instead of embedding it in the scene"),
    },
    async (params) => {
      try {
        const result = await godot.sendCommand("set_material_3d", params);
        return {
          content: [{ type: "text", text: JSON.stringify(result) }],
        };
      } catch (e) {
        return {
          content: [{ type: "text", text: formatErrorForMcp(e) }],
          isError: true,
        };
      }
    }
  );
}
