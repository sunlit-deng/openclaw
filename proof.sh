#!/usr/bin/env bash
set -euo pipefail
: "${PROOF_SIDE:?the isolated public runner must set PROOF_SIDE}"
node --import tsx --input-type=module <<'TS'
import fs from "node:fs/promises";
import { constants } from "node:fs";
import os from "node:os";
import path from "node:path";
import {
  closeOpenClawStateDatabaseAsync,
  closeOpenClawStateDatabaseForTest,
  openOpenClawStateDatabase,
} from "./src/state/openclaw-state-db.js";
import { createUpdateRunAsync } from "./src/infra/update-run-write.async.js";
import { prepareUpdate } from "./src/update/run.js";
import { findSystemdGatewayScope } from "./src/daemon/systemd-scope.js";

const side = process.env.PROOF_SIDE;
if (side !== "base" && side !== "candidate") throw new Error("invalid PROOF_SIDE");
if (process.platform !== "linux" || !process.getuid || process.getuid() === 0) {
  throw new Error("proof requires a non-root Linux runner");
}
const packageRoot = "/usr/local/lib/node_modules/npm";
const packageStat = await fs.stat(packageRoot);
if (packageStat.uid !== 0) throw new Error("package fixture is not root-owned");
try {
  await fs.access(packageRoot, constants.W_OK);
  throw new Error("package fixture is unexpectedly writable by the runner");
} catch (error) {
  if (error instanceof Error && error.message === "package fixture is unexpectedly writable by the runner") throw error;
}
const systemUnit = await findSystemdGatewayScope(process.env, "system", { timeoutMs: 5_000 });
if (systemUnit) throw new Error("proof runner unexpectedly has a system Gateway unit");
const temporaryRoot = await fs.mkdtemp(path.join(os.tmpdir(), "openclaw-update-proof-"));
let databaseOpen = false;
try {
  process.env.OPENCLAW_STATE_DIR = path.join(temporaryRoot, "state");
  process.env.OPENCLAW_CONFIG_PATH = path.join(temporaryRoot, "state", "openclaw.json");
  openOpenClawStateDatabase({ env: process.env });
  databaseOpen = true;
  const run = await createUpdateRunAsync({ trigger: "cli", before: { version: "2026.12.20" } });
  const outcome = await prepareUpdate({
    runId: run.runId,
    runningRoot: packageRoot,
    runningVersion: "2026.12.20",
    channel: "beta",
    tag: "beta",
    node: process.execPath,
  });
  if (outcome.status !== "failed" || outcome.reason !== "package-not-writable") {
    throw new Error("production updater did not stop at the root-owned package boundary");
  }
  const message = outcome.message.replaceAll(packageRoot, "<package-root>");
  const recommendsSudo = message.includes("sudo openclaw update");
  if (recommendsSudo !== (side === "base")) {
    throw new Error("unexpected " + side + " output: " + message);
  }
  if (side === "candidate" && (!message.includes("npm install -g --prefix <package-root> openclaw@")
      || !message.includes("openclaw doctor --fix")
      || !message.includes("start the Gateway again the way you usually do"))) {
    throw new Error("candidate omitted complete package-only recovery guidance: " + message);
  }
  console.log("side: " + side);
  console.log("entrypoint: production prepareUpdate() on Linux with a root-owned npm package");
  console.log("system-service: absent");
  console.log("result: package-not-writable");
  console.log("message: " + message);
} finally {
  if (databaseOpen) await closeOpenClawStateDatabaseAsync().catch(() => {});
  closeOpenClawStateDatabaseForTest();
  await fs.rm(temporaryRoot, { recursive: true, force: true });
}
TS
