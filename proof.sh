#!/usr/bin/env bash
set -euo pipefail
proof_file="$PWD/.openclaw-status-proof.$$.ts"
trap 'rm -f "$proof_file"' EXIT
cat > "$proof_file" <<'TS'
import { formatUpdateOneLiner } from "./src/commands/status.update.ts";
import type { UpdateCheckResult } from "./src/infra/update-check.ts";
import { VERSION } from "./src/version.ts";

const side = process.env.PROOF_SIDE;
if (side !== "base" && side !== "candidate") throw new Error("PROOF_SIDE must be base or candidate");
const healthyNpm: UpdateCheckResult = {
  root: "/tmp/openclaw-package", installKind: "package", packageManager: "npm",
  registry: { latestVersion: VERSION },
  deps: { manager: "npm", status: "unknown", lockfilePath: "/tmp/openclaw-package/package-lock.json", markerPath: "/tmp/openclaw-package/node_modules", reason: "lockfile missing" },
};
const missingDependency: UpdateCheckResult = {
  ...healthyNpm,
  deps: { ...healthyNpm.deps!, status: "missing", reason: "node_modules marker missing" },
};
const unrelatedUnknown: UpdateCheckResult = {
  root: null, installKind: "unknown", packageManager: "unknown",
  deps: { manager: "unknown", status: "unknown", lockfilePath: null, markerPath: null, reason: "unknown package manager" },
};
const healthyLine = formatUpdateOneLiner(healthyNpm);
const missingLine = formatUpdateOneLiner(missingDependency);
const unknownLine = formatUpdateOneLiner(unrelatedUnknown);
if (side === "base" && !healthyLine.includes("deps unknown")) throw new Error(`Base did not reproduce the reported suffix: ${healthyLine}`);
if (side === "candidate" && healthyLine.includes("deps unknown")) throw new Error(`Candidate still displays the non-actionable suffix: ${healthyLine}`);
if (!missingLine.includes("deps missing")) throw new Error(`Real missing dependency warning was hidden: ${missingLine}`);
if (!unknownLine.includes("deps unknown")) throw new Error(`Unrelated unknown state was hidden: ${unknownLine}`);
console.log(`side=${side}`);
console.log(`healthy-npm=${healthyLine}`);
console.log(`missing-dependency=${missingLine}`);
console.log(`unrelated-unknown=${unknownLine}`);
TS
pnpm exec tsx "$proof_file"
