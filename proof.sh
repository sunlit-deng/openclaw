#!/usr/bin/env bash
set -euo pipefail
cat > /tmp/openclaw-pnpm-frontend-proof.ts <<'TS'
import fs from "node:fs/promises";
import os from "node:os";
import path from "node:path";
import { GIT_RELEASE_LAUNCHER } from "/work/repo/src/infra/git-release-paths.js";
import { resolveServingPackageFrontend } from "/work/repo/src/infra/update-npm-frontend.js";
import { resolveNpmGlobalPrefixLayoutFromPrefix } from "/work/repo/src/infra/update-npm-prefix.js";

const side = process.env.PROOF_SIDE;
if (side !== "base" && side !== "candidate") throw new Error("PROOF_SIDE must be base or candidate");
const base = await fs.mkdtemp(path.join(os.tmpdir(), "openclaw-pnpm-frontend-proof-"));
const stateDir = path.join(base, "state");
const pnpmGlobalRoot = path.join(base, "pnpm", "global", "v11", "node_modules");
const npmPrefix = path.join(base, "npm-prefix");
const bunInstall = path.join(base, "bun");
const roots = {
  npm: path.join(resolveNpmGlobalPrefixLayoutFromPrefix(npmPrefix).globalRoot, "openclaw"),
  pnpm: path.join(pnpmGlobalRoot, "openclaw"),
  bun: path.join(bunInstall, "install", "global", "node_modules", "openclaw"),
};
const gitInstall = path.join(stateDir, "git-install");
const releaseRoot = path.join(gitInstall, "releases", "2026.12.11", "openclaw");
await fs.mkdir(releaseRoot, { recursive: true });
await fs.symlink(path.join("releases", "2026.12.11", "openclaw"), path.join(gitInstall, "openclaw"));
const launcher = path.join(gitInstall, GIT_RELEASE_LAUNCHER);
await fs.writeFile(launcher, "");
for (const root of Object.values(roots)) await fs.mkdir(root, { recursive: true });
await fs.writeFile(path.join(roots.pnpm, ".openclaw-launcher"), launcher + "\n");
const previous = { state: process.env.OPENCLAW_STATE_DIR, bun: process.env.BUN_INSTALL, bunGlobal: process.env.BUN_INSTALL_GLOBAL_DIR };
process.env.OPENCLAW_STATE_DIR = stateDir;
process.env.BUN_INSTALL = bunInstall;
delete process.env.BUN_INSTALL_GLOBAL_DIR;
try {
  const run = async (argv: string[]) => ({ code: 0, stdout: argv.includes("pnpm") ? pnpmGlobalRoot + "\n" : npmPrefix + "\n", stderr: "" });
  const pnpmOnly = await resolveServingPackageFrontend(releaseRoot, 1000, run);
  if (side === "base" && pnpmOnly !== undefined) throw new Error("base unexpectedly identified pnpm frontend");
  if (side === "candidate" && (pnpmOnly?.manager !== "pnpm" || pnpmOnly.frontend !== roots.pnpm)) throw new Error("candidate failed to identify pnpm frontend");
  await fs.writeFile(path.join(roots.npm, ".openclaw-launcher"), launcher + "\n");
  const precedence = await resolveServingPackageFrontend(releaseRoot, 1000, run);
  if (precedence?.manager !== "npm" || precedence.frontend !== roots.npm) throw new Error("npm precedence changed");
  console.log("production-entrypoint: resolveServingPackageFrontend");
  console.log("pnpm-only: " + (pnpmOnly?.manager ?? "unidentified"));
  console.log("negative-control: npm precedence preserved");
} finally {
  if (previous.state === undefined) delete process.env.OPENCLAW_STATE_DIR; else process.env.OPENCLAW_STATE_DIR = previous.state;
  if (previous.bun === undefined) delete process.env.BUN_INSTALL; else process.env.BUN_INSTALL = previous.bun;
  if (previous.bunGlobal === undefined) delete process.env.BUN_INSTALL_GLOBAL_DIR; else process.env.BUN_INSTALL_GLOBAL_DIR = previous.bunGlobal;
  await fs.rm(base, { recursive: true, force: true });
}
TS
pnpm exec tsx /tmp/openclaw-pnpm-frontend-proof.ts
