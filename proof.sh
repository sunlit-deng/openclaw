#!/usr/bin/env bash
set -euo pipefail

case "${PROOF_SIDE:-}" in
  base|candidate) ;;
  *) echo "PROOF_SIDE must be base or candidate" >&2; exit 2 ;;
esac

work="$(mktemp -d)"
proof_ts="src/update/launcher.event-proof.ts"
trap 'rm -rf "$work" "$proof_ts"' EXIT

git clone -q --depth=1 --branch v2026.12.12 \
  https://github.com/openclaw/openclaw.git "$work/release"
ln -s "$PWD/node_modules" "$work/release/node_modules"

cat > "$proof_ts" <<'TS'
import assert from "node:assert/strict";
import { createHash } from "node:crypto";
import fs from "node:fs/promises";
import os from "node:os";
import path from "node:path";
import { pathToFileURL } from "node:url";
import { isManagedReleaseLauncher } from "./launcher.js";

const side = process.env.PROOF_SIDE;
assert(side === "base" || side === "candidate", "invalid proof side");
const releaseRoot = process.env.LEGACY_RELEASE_ROOT;
assert(releaseRoot, "legacy release checkout is missing");
const legacy = await import(pathToFileURL(path.join(releaseRoot, "src/update/launcher.ts")).href);
const work = await fs.mkdtemp(path.join(os.tmpdir(), "openclaw-release-digest-proof-"));
try {
  const oldPrefix = path.join(work, "old-prefix");
  await fs.mkdir(oldPrefix, { recursive: true });
  const oldLauncher = await legacy.writeLauncher(oldPrefix);
  const oldBytes = await fs.readFile(oldLauncher);
  const expectedDigest = "af8dfa4a49f9999ff7276097c248969db10110e5f6bd1763a657a623e1df409f";
  const actualDigest = createHash("sha256").update(oldBytes).digest("hex");
  assert.equal(actualDigest, expectedDigest, "2026.12.12 generated launcher digest changed");

  const state = path.join(work, "state");
  const prefix = path.join(state, "git-install");
  await fs.mkdir(path.join(prefix, "releases"), { recursive: true });
  await fs.writeFile(path.join(prefix, "releases", ".trial"), JSON.stringify({ v: 2 }));
  const launcher = path.join(prefix, "openclaw-launcher.mjs");
  await fs.writeFile(launcher, oldBytes);
  const env = { OPENCLAW_STATE_DIR: state };

  const recognized = await isManagedReleaseLauncher(launcher, env);
  console.log(`${side}: historicalDigest=${actualDigest} isManagedReleaseLauncher=${recognized}`);
  assert.equal(recognized, side === "candidate");

  await fs.writeFile(launcher, "unrecognized launcher control");
  const negativeControl = await isManagedReleaseLauncher(launcher, env);
  console.log(`${side}: unknownDigest=${negativeControl}`);
  assert.equal(negativeControl, false);
} finally {
  await fs.rm(work, { recursive: true, force: true });
}
TS

export LEGACY_RELEASE_ROOT="$work/release"
pnpm exec tsx "$proof_ts"
