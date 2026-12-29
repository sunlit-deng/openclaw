#!/usr/bin/env bash
set -euo pipefail

case "${PROOF_SIDE:-}" in
  base|candidate) ;;
  *) echo "PROOF_SIDE must be base or candidate" >&2; exit 2 ;;
esac

repo_root="$(git rev-parse --show-toplevel)"
cd "$repo_root"
proof_root="$(mktemp -d)"
trap 'rm -rf "$proof_root"' EXIT

run_case() {
  local workspace_count="$1"
  local missing_path_count="$2"
  local case_name="$3"
  local case_root="$proof_root/$case_name"

  mkdir -p "$case_root/home" "$case_root/state"
  export HOME="$case_root/home"
  export OPENCLAW_HOME="$case_root/home"
  export OPENCLAW_STATE_DIR="$case_root/state"
  export OPENCLAW_CONFIG_PATH="$case_root/config.json"

  node - "$case_root" "$workspace_count" "$missing_path_count" <<'NODE'
const fs = require("node:fs");
const path = require("node:path");
const [root, workspaceCountRaw, pathCountRaw] = process.argv.slice(2);
const workspaceCount = Number(workspaceCountRaw);
const pathCount = Number(pathCountRaw);
const workspacePaths = Array.from({ length: workspaceCount }, (_, index) =>
  path.join(root, "workspaces", "ws" + (index + 1)),
);
for (const workspacePath of workspacePaths) {
  fs.mkdirSync(workspacePath, { recursive: true });
}
const entries = Object.fromEntries(
  Array.from({ length: 5 }, (_, index) => [
    "agent-" + (index + 1),
    { workspace: workspacePaths[index % workspaceCount] },
  ]),
);
const config = {
  plugins: {
    load: {
      paths: Array.from({ length: pathCount }, (_, index) =>
        path.join(root, "missing-paths", "path-" + (index + 1)),
      ),
    },
  },
  agents: { ownership: "explicit", entries },
};
fs.writeFileSync(process.env.OPENCLAW_CONFIG_PATH, JSON.stringify(config));
NODE

  node --import ./scripts/tsx.mjs ./src/entry.ts config validate --json >"$case_root/output.json"
  node - "$case_root/output.json" "$workspace_count" "$missing_path_count" "$PROOF_SIDE" "$case_name" <<'NODE'
const fs = require("node:fs");
const [outputPath, workspaceCountRaw, pathCountRaw, side, caseName] = process.argv.slice(2);
const workspaceCount = Number(workspaceCountRaw);
const pathCount = Number(pathCountRaw);
const output = JSON.parse(fs.readFileSync(outputPath, "utf8"));
const warnings = (output.warnings ?? []).filter((warning) => warning.path === "plugins.load.paths");
const expected = side === "base" ? workspaceCount * pathCount : pathCount;
const distinctMessages = new Set(warnings.map((warning) => warning.message)).size;
if (output.valid !== true || warnings.length !== expected || distinctMessages !== pathCount) {
  throw new Error(
    "Unexpected config validation result for " + caseName +
      ": valid=" + output.valid +
      ", warnings=" + warnings.length +
      ", distinctMessages=" + distinctMessages,
  );
}
console.log(
  "case=" + caseName +
    " workspaces=" + workspaceCount +
    " missingPaths=" + pathCount +
    " warnings=" + warnings.length +
    " distinctMessages=" + distinctMessages +
    " valid=true",
);
NODE
}

run_case 1 1 shared-workspace
run_case 5 1 distinct-workspaces-one-path
run_case 5 2 distinct-workspaces-two-paths
