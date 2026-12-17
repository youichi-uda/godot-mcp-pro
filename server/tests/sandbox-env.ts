import { afterAll } from "vitest";
import { mkdirSync, mkdtempSync, realpathSync, rmSync } from "fs";
import { tmpdir } from "os";
import { join } from "path";

// Servers started by the tests write port-registry entries under the home and
// temp folders (src/utils/port-registry.ts). Point both at a throwaway folder
// so a test run never leaves a real ~/.godot-mcp-pro/ports behind, which would
// put the Godot plugin on this machine into registry-only mode. Child
// processes (the CLI tests) inherit the same environment.
const sandbox = realpathSync(mkdtempSync(join(tmpdir(), "godot-mcp-test-")));
const home = join(sandbox, "home");
const temp = join(sandbox, "tmp");
mkdirSync(home);
mkdirSync(temp);
process.env.GODOT_MCP_TEST_SANDBOX = sandbox;
process.env.HOME = home;
process.env.USERPROFILE = home;
process.env.TMPDIR = temp;
process.env.TEMP = temp;
process.env.TMP = temp;

afterAll(() => {
  rmSync(sandbox, { recursive: true, force: true });
});
