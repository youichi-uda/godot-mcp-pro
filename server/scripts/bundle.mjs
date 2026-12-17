#!/usr/bin/env node
// Builds the server: every dependency compiled into index.js and setup.js, so
// it needs Node.js and nothing else (no npm install, no network).
//
// Usage: node scripts/bundle.mjs [out dir]     (default: this server folder)
//
// Writes <out>/build/{index,setup}.js and <out>/THIRD_PARTY_LICENSES.txt.
import { build } from "esbuild";
import { existsSync, mkdirSync, readdirSync, readFileSync, writeFileSync } from "node:fs";
import { dirname, join, resolve } from "node:path";
import { fileURLToPath } from "node:url";

const SERVER = resolve(dirname(fileURLToPath(import.meta.url)), "..");
const out = resolve(process.argv[2] ?? SERVER);

const result = await build({
  absWorkingDir: SERVER,
  entryPoints: ["src/index.ts", "src/setup.ts"],
  outdir: join(out, "build"),
  bundle: true,
  platform: "node",
  format: "esm",
  target: "node18",
  charset: "utf8",
  legalComments: "none", // the full texts are in THIRD_PARTY_LICENSES.txt
  // jsonc-parser's "main" is a UMD file esbuild cannot follow.
  mainFields: ["module", "main"],
  external: ["bufferutil", "utf-8-validate"], // optional native add-ons of ws
  define: { __GMP_BUNDLED__: "true" },
  // CommonJS dependencies call require() for Node's own modules.
  banner: {
    js: 'import { createRequire as __gmpRequire } from "node:module";\nconst require = __gmpRequire(import.meta.url);',
  },
  metafile: true,
  logLevel: "warning",
});

const packages = new Map();
for (const input of Object.keys(result.metafile.inputs)) {
  const m = /^(.*node_modules\/((?:@[^/]+\/)?[^/]+))\//.exec(input);
  if (m) packages.set(m[1], m[2]);
}
const texts = [];
for (const [dir, name] of [...packages].sort((a, b) => a[1].localeCompare(b[1]))) {
  const full = join(SERVER, dir);
  const pkg = JSON.parse(readFileSync(join(full, "package.json"), "utf8"));
  // @hono/node-server ships no license file; it belongs to the hono project.
  const from = name.startsWith("@hono/") ? join(SERVER, "node_modules", "hono") : full;
  const file = readdirSync(from).find((f) => /^(licen[cs]e|copying)/i.test(f));
  if (!file || !pkg.license) throw new Error(`no license text for ${name}`);
  const text = readFileSync(join(from, file), "utf8").trim();
  texts.push(`${name} ${pkg.version} (${pkg.license})\n${"-".repeat(72)}\n${text}\n`);
}
mkdirSync(out, { recursive: true });
writeFileSync(
  join(out, "THIRD_PARTY_LICENSES.txt"),
  `The files in build/ include these packages:\n\n${texts.join(`\n${"=".repeat(72)}\n\n`)}`
);
if (out !== SERVER) writeFileSync(join(out, "package.json"), readFileSync(join(SERVER, "package.json")));

for (const f of ["index.js", "setup.js"]) {
  if (!existsSync(join(out, "build", f))) throw new Error(`${f} was not written`);
}
console.log(`  bundle: 2 files, ${packages.size} packages included`);
