#!/usr/bin/env bash
set -euo pipefail
proof_file="$(mktemp "$PWD/.openclaw-bun-proof.XXXXXX")"
mv "$proof_file" "$proof_file.ts"
proof_file="$proof_file.ts"
trap 'rm -f "$proof_file"' EXIT
cat > "$proof_file" <<'TYPESCRIPT'
import fs from "node:fs/promises";
import os from "node:os";
import path from "node:path";
import { checkUpdateStatus } from "./src/infra/update-check.js";
import { detectGlobalInstallManagerForRoot } from "./src/infra/update-global.js";
import {
  GIT_RELEASE_LAUNCHER,
  gitReleaseSlot,
  resolveGitReleasePrefix,
} from "./src/infra/git-release-paths.js";
import { resolveServingNpmFrontend } from "./src/infra/update-npm-frontend.js";
import type { CommandRunner } from "./src/infra/update-global-command-runner.js";

const side = process.env.PROOF_SIDE;
if (side !== "base" && side !== "candidate") {
  throw new Error("PROOF_SIDE must be base or candidate");
}
if (process.platform !== "darwin" && process.platform !== "linux") {
  throw new Error("This proof covers the documented macOS/Linux Bun-only global install route");
}

const tempRoot = await fs.mkdtemp(path.join(os.tmpdir(), "openclaw-bun-update-proof-"));
const envKeys = ["OPENCLAW_STATE_DIR", "BUN_INSTALL", "NPM_CONFIG_PREFIX"] as const;
const previousEnv = new Map(envKeys.map((key) => [key, process.env[key]]));
try {
  process.env.OPENCLAW_STATE_DIR = path.join(tempRoot, "state");
  process.env.BUN_INSTALL = path.join(tempRoot, "bun");
  process.env.NPM_CONFIG_PREFIX = path.join(tempRoot, "npm");

  const prefix = resolveGitReleasePrefix();
  const slot = gitReleaseSlot(prefix);
  const releaseRoot = path.join(prefix, "releases", "proof", "openclaw");
  const launcher = path.join(prefix, GIT_RELEASE_LAUNCHER);
  const bunFrontend = path.join(
    process.env.BUN_INSTALL,
    "install",
    "global",
    "node_modules",
    "openclaw",
  );
  const npmGlobalRoot = path.join(process.env.NPM_CONFIG_PREFIX, "lib", "node_modules");
  await fs.mkdir(releaseRoot, { recursive: true });
  await fs.mkdir(path.dirname(slot), { recursive: true });
  await fs.mkdir(bunFrontend, { recursive: true });
  await fs.mkdir(npmGlobalRoot, { recursive: true });
  await fs.writeFile(path.join(releaseRoot, "package.json"), JSON.stringify({ name: "openclaw" }));
  await fs.writeFile(launcher, "// forwarding launcher fixture\n");
  await fs.symlink(releaseRoot, slot, "dir");
  await fs.writeFile(path.join(bunFrontend, ".openclaw-launcher"), launcher);

  const npmProbe: CommandRunner = async (argv) => {
    if (argv.includes("prefix") && argv.includes("-g")) {
      return { code: 0, stdout: process.env.NPM_CONFIG_PREFIX!, stderr: "" };
    }
    return { code: 1, stdout: "", stderr: "unexpected probe" };
  };
  const frontend = await resolveServingNpmFrontend(slot, 2000, npmProbe);
  const status = await checkUpdateStatus({
    root: slot,
    timeoutMs: 3000,
    fetchGit: false,
    includeRegistry: false,
  });
  const previewManager = frontend
    ? await detectGlobalInstallManagerForRoot(npmProbe, frontend, 2000)
    : null;

  const expectedManager = side === "candidate" ? "bun" : "unknown";
  if (status.packageManager !== expectedManager) {
    throw new Error(`Expected update status manager ${expectedManager}; got ${status.packageManager}`);
  }
  if ((side === "candidate" && frontend !== bunFrontend) || (side === "base" && frontend)) {
    throw new Error(`Unexpected serving frontend selection for ${side}`);
  }
  if ((side === "candidate" && previewManager !== "bun") || (side === "base" && previewManager)) {
    throw new Error(`Unexpected preview owner ${String(previewManager)} for ${side}`);
  }

  await fs.writeFile(path.join(bunFrontend, ".openclaw-launcher"), path.join(tempRoot, "wrong-launcher"));
  const negativeControl = await resolveServingNpmFrontend(slot, 2000, npmProbe);
  if (negativeControl) {
    throw new Error("A mismatched Bun launcher marker was incorrectly accepted");
  }

  console.log(
    `side=${side} updateStatus=${status.packageManager} previewOwner=${previewManager ?? "unknown"} negativeControl=mismatched-marker-rejected`,
  );
} finally {
  for (const [key, value] of previousEnv) {
    if (value === undefined) {
      delete process.env[key];
    } else {
      process.env[key] = value;
    }
  }
  await fs.rm(tempRoot, { recursive: true, force: true });
}
TYPESCRIPT

pnpm exec tsx "$proof_file"
