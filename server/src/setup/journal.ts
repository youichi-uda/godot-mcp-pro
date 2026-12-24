import { createHash } from "crypto";
import {
  chmodSync,
  copyFileSync,
  cpSync,
  existsSync,
  lstatSync,
  mkdirSync,
  readdirSync,
  readFileSync,
  readlinkSync,
  realpathSync,
  renameSync,
  rmdirSync,
  rmSync,
  statSync,
  symlinkSync,
  unlinkSync,
  writeFileSync,
} from "fs";
import { homedir } from "os";
import { dirname, join, relative, resolve } from "path";

/**
 * Change journal for the setup commands.
 *
 * Every file or folder the setup is about to change is copied here first, and
 * `setup.js undo` puts it back. One run of setup/configure/repair is one
 * journal: <home>/.godot-mcp-pro/backups/<id>/manifest.json plus the saved
 * originals. The manifest is written before the change it describes, so a run
 * that dies half way can still be undone.
 *
 * Client config files can hold other servers' API keys, so the folder is
 * created readable by its owner only (no effect on Windows, where the user
 * profile is already private).
 */

export interface JournalEntry {
  path: string;
  kind: "file" | "dir";
  /** Did the target exist before the change? If not, undo deletes it. */
  existed: boolean;
  /** Name of the saved original inside the journal folder. */
  saved?: string;
  /** Fingerprint of what setup wrote; undo refuses when it no longer matches. */
  after?: string;
  undone?: boolean;
}

export interface JournalManifest {
  id: string;
  created: string;
  command: string;
  version: string;
  /** The Godot project of this run. */
  project?: string;
  entries: JournalEntry[];
  undone?: string;
}

const WINDOWS = process.platform === "win32";

/** A folder, not a link to one. (On Windows, readdir can call files and folders of OneDrive links.) */
export function isFolder(path: string): boolean {
  return lstatSync(path, { throwIfNoEntry: false })?.isDirectory() ?? false;
}

const linkTarget = (path: string) => resolve(dirname(path), readlinkSync(path));

/**
 * Copies a file or a folder. Not with cpSync on Windows: that of some Node.js versions
 * (22.17 to 24.14, 25.2) ends the program without a word, or writes to another place, when
 * a folder has letters such as "é" or "ゲ" in its name.
 */
export function copyPath(from: string, to: string, wanted: (path: string) => boolean = () => true): void {
  if (!statSync(from).isDirectory()) {
    copyFileSync(from, to);
    return;
  }
  if (!WINDOWS) {
    cpSync(from, to, { recursive: true, filter: (path) => path === from || wanted(path) });
    return;
  }
  mkdirSync(to, { recursive: true });
  for (const name of readdirSync(from)) {
    const src = join(from, name);
    const dst = join(to, name);
    if (!wanted(src)) continue;
    if (lstatSync(src).isSymbolicLink()) {
      const folder = statSync(src, { throwIfNoEntry: false })?.isDirectory();
      symlinkSync(linkTarget(src), dst, folder ? "junction" : "file");
    } else {
      copyPath(src, dst, wanted);
    }
  }
}

/**
 * Removes a file or a folder, if it is there. A link goes, not what it points to. Not with
 * rmSync on Windows: that of some Node.js versions (24.0 to 24.13, 25.2) ends the program,
 * or removes nothing and says nothing, when a folder has such letters in its name.
 */
export function removePath(path: string): void {
  if (!WINDOWS) {
    rmSync(path, { recursive: true, force: true });
    return;
  }
  const stat = lstatSync(path, { throwIfNoEntry: false });
  if (!stat) return;
  if (stat.isDirectory()) {
    for (const name of readdirSync(path)) removePath(join(path, name));
    rmdirSync(path);
  } else {
    if (stat.isFile()) chmodSync(path, 0o600); // Windows does not remove a read-only file
    unlinkSync(path);
  }
}

export function backupsRoot(): string {
  return join(homedir(), ".godot-mcp-pro", "backups-free");
}

/** What a file manager or Git leaves in a folder; neither copied nor compared. */
export const NOT_CONTENT = /^(\.git|\.DS_Store|Thumbs\.db|desktop\.ini)$/i;

/** Fingerprint of a file or a folder tree; "" when it does not exist. */
export function fingerprint(path: string): string {
  if (!existsSync(path)) return "";
  const hash = createHash("sha256");
  if (statSync(path).isFile()) {
    hash.update(readFileSync(path));
    return hash.digest("hex");
  }
  const files: string[] = [];
  const walk = (dir: string) => {
    for (const name of readdirSync(dir)) {
      if (NOT_CONTENT.test(name)) continue;
      const full = join(dir, name);
      if (isFolder(full)) walk(full);
      else files.push(full);
    }
  };
  walk(path);
  // Godot writes .uid and .import files next to the sources when the project
  // is opened. They are not a user's edit, so they must not block an undo.
  const own = files.filter((f) => !/\.(uid|import)$/.test(f));
  for (const file of own.sort()) {
    hash.update(relative(path, file).replace(/\\/g, "/"));
    hash.update("\0");
    // A link to a folder, or to nothing, has no content to read.
    const readable = statSync(file, { throwIfNoEntry: false })?.isFile() ?? false;
    hash.update(!readable && lstatSync(file).isSymbolicLink() ? `link ${linkTarget(file)}` : readFileSync(file));
    hash.update("\0");
  }
  return hash.digest("hex");
}

/** Follows a symlinked config file so the link itself survives the write. */
export function realTarget(path: string): string {
  try {
    return lstatSync(path).isSymbolicLink() ? realpathSync(path) : path;
  } catch {
    return path;
  }
}

/** Write through a temp file so a crash never leaves a half-written config. */
export function writeFileAtomic(path: string, content: string): void {
  const target = realTarget(path);
  mkdirSync(dirname(target), { recursive: true });
  const tmp = `${target}.gmp-tmp-${process.pid}`;
  let mode: number | undefined;
  try {
    mode = statSync(target).mode;
  } catch {
    // new file: default permissions
  }
  writeFileSync(tmp, content);
  if (mode !== undefined) {
    try {
      chmodSync(tmp, mode);
    } catch {
      // best effort
    }
  }
  try {
    renameSync(tmp, target);
  } catch (err) {
    removePath(tmp);
    throw err;
  }
}

export class Journal {
  readonly dir: string;
  readonly manifest: JournalManifest;

  constructor(command: string, version: string, project?: string, root: string = backupsRoot()) {
    const now = new Date();
    const stamp = now.toISOString().replace(/[-:]/g, "").replace(/\..*/, "").replace("T", "-");
    let id = stamp;
    for (let n = 2; existsSync(join(root, id)); n++) id = `${stamp}-${n}`;
    this.dir = join(root, id);
    this.manifest = { id, created: now.toISOString(), command, version, project, entries: [] };
  }

  get id(): string {
    return this.manifest.id;
  }

  get isEmpty(): boolean {
    return this.manifest.entries.length === 0;
  }

  private save(): void {
    mkdirSync(this.dir, { recursive: true, mode: 0o700 });
    writeFileSync(join(this.dir, "manifest.json"), JSON.stringify(this.manifest, null, 2) + "\n", {
      mode: 0o600,
    });
  }

  /** Save the original of `path`. Call before changing it. */
  protect(path: string, kind: "file" | "dir"): JournalEntry {
    const target = resolve(kind === "file" ? realTarget(path) : path);
    const known = this.manifest.entries.find((e) => e.path === target);
    if (known) return known;
    const entry: JournalEntry = { path: target, kind, existed: existsSync(target) };
    mkdirSync(this.dir, { recursive: true, mode: 0o700 });
    if (entry.existed) {
      entry.saved = String(this.manifest.entries.length);
      const dest = join(this.dir, entry.saved);
      copyPath(target, dest);
      if (kind === "file") {
        try {
          chmodSync(dest, 0o600);
        } catch {
          // best effort
        }
      }
      if (fingerprint(dest) !== fingerprint(target)) {
        throw new Error(`The backup of ${target} does not match the original; nothing was changed.`);
      }
    }
    this.manifest.entries.push(entry);
    this.save();
    return entry;
  }

  /** Record what the change produced. Call after changing it. */
  settle(entry: JournalEntry): void {
    entry.after = fingerprint(entry.path);
    this.save();
  }

  writeFile(path: string, content: string): void {
    const entry = this.protect(path, "file");
    writeFileAtomic(path, content);
    this.settle(entry);
  }
}

export function listJournals(root: string = backupsRoot()): JournalManifest[] {
  let names: string[];
  try {
    names = readdirSync(root);
  } catch {
    return [];
  }
  const out: JournalManifest[] = [];
  for (const name of names) {
    try {
      out.push(JSON.parse(readFileSync(join(root, name, "manifest.json"), "utf8")) as JournalManifest);
    } catch {
      // not a journal
    }
  }
  const ordinal = (id: string) => parseInt(id.split("-")[2] ?? "1", 10);
  return out.sort(
    (a, b) => a.created.localeCompare(b.created) || ordinal(a.id) - ordinal(b.id)
  );
}

export interface UndoResult {
  path: string;
  action: "restored" | "removed" | "kept" | "unchanged" | "edited";
  reason?: string;
}

/**
 * Put back what one journal saved. A target that was edited after setup wrote
 * it is kept (undoing would lose that edit) unless `force`; even then the
 * current version is first saved to <journal>/replaced-by-undo.
 *
 * `mergeBack` may offer a way out for an edited file: given the path, the
 * current text and the original, the text with only setup's part taken out
 * (null: no safe way). `dryRun` only says what would happen.
 */
export function undoJournal(
  id: string,
  options: {
    force?: boolean;
    dryRun?: boolean;
    root?: string;
    mergeBack?: (path: string, now: string, original: string) => string | null;
  } = {}
): UndoResult[] {
  const dir = join(options.root ?? backupsRoot(), id);
  const file = join(dir, "manifest.json");
  const manifest = JSON.parse(readFileSync(file, "utf8")) as JournalManifest;
  const results: UndoResult[] = [];
  for (const entry of [...manifest.entries].reverse()) {
    if (entry.undone) continue;
    const now = fingerprint(entry.path);
    const original = entry.saved ? fingerprint(join(dir, entry.saved)) : "";
    if (now === original) {
      entry.undone = true;
      results.push({ path: entry.path, action: "unchanged" });
      continue;
    }
    // `after` is missing when setup died between the backup and the write.
    const ours = entry.after === undefined || now === entry.after;
    if (!ours && !options.force) {
      const merged =
        entry.kind === "file" && now !== "" && entry.saved
          ? options.mergeBack?.(
              entry.path,
              readFileSync(entry.path, "utf8"),
              readFileSync(join(dir, entry.saved), "utf8")
            )
          : null;
      if (typeof merged === "string") {
        if (!options.dryRun) writeFileAtomic(entry.path, merged);
        entry.undone = true;
        results.push({ path: entry.path, action: "edited" });
        continue;
      }
      results.push({
        path: entry.path,
        action: "kept",
        reason: "changed since setup wrote it (use --force to restore the backup anyway)",
      });
      continue;
    }
    if (options.dryRun) {
      results.push({ path: entry.path, action: entry.saved ? "restored" : "removed" });
      continue;
    }
    if (now !== "") {
      const first = join(dir, "replaced-by-undo", String(manifest.entries.indexOf(entry)));
      // An undo that stopped half way may have left the only complete copy there.
      let keep = first;
      for (let n = 2; existsSync(keep); n++) keep = `${first}-${n}`;
      mkdirSync(dirname(keep), { recursive: true, mode: 0o700 });
      copyPath(entry.path, keep);
      removePath(entry.path);
    }
    if (entry.saved) {
      mkdirSync(dirname(entry.path), { recursive: true });
      copyPath(join(dir, entry.saved), entry.path);
      results.push({ path: entry.path, action: "restored" });
    } else {
      results.push({ path: entry.path, action: "removed" });
      try {
        rmdirSync(dirname(entry.path)); // addons/, .cursor/ ...: only goes when empty
      } catch {
        // still in use
      }
    }
    entry.undone = true;
  }
  if (options.dryRun) return results;
  if (manifest.entries.every((e) => e.undone)) manifest.undone = new Date().toISOString();
  writeFileSync(file, JSON.stringify(manifest, null, 2) + "\n", { mode: 0o600 });
  return results;
}
