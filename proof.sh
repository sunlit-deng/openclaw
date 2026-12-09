#!/usr/bin/env bash
set -euo pipefail
run_case() (
  local name=$1 fixture=$2 expected=$3 dir
  dir="$(mktemp -d /work/fixture.XXXXXX)"
  export OPENCLAW_STATE_DIR="$dir/state"
  export OPENCLAW_HOME="$dir/home"
  export HOME="$dir/home"
  export USERPROFILE="$dir/home"
  export OPENCLAW_CONFIG_PATH="$dir/state/openclaw.json"
  mkdir -p "$OPENCLAW_STATE_DIR" "$HOME"
  printf '%s\n' "$fixture" > "$OPENCLAW_CONFIG_PATH"
  cp "$OPENCLAW_CONFIG_PATH" "$dir/expected.json"

  local code=0
  pnpm openclaw update check-release --json > "$dir/result.json" 2> "$dir/stderr" || code=$?
  cmp "$OPENCLAW_CONFIG_PATH" "$dir/expected.json"
  node - "$name" "$expected" "$code" "$dir/result.json" <<'NODE'
const fs = require("node:fs");
const [name, expected, code, file] = process.argv.slice(2);
const result = JSON.parse(fs.readFileSync(file, "utf8"));
const accepted = expected === "accept";
const reason = String(result.reason ?? "");
if (result.ok !== accepted || Number(code) !== (accepted ? 0 : 1)
    || (!accepted && !reason.includes(expected))) {
  const category = reason.startsWith("config-invalid:") ? "config-invalid"
    : reason.includes("bundled packages") ? "bundled-package-admission" : "other";
  throw new Error(`Unexpected CLI outcome for ${name}: exit=${code}, ok=${result.ok}, category=${category}`);
}
console.log(JSON.stringify({ case: name, exitCode: Number(code), ok: result.ok, configUnchanged: true }));
NODE
)

legacy='{"agents":{"defaults":{"heartbeat":{"every":"4h"},"compaction":{"memoryFlush":{"enabled":true,"model":"example/model"}}},"entries":{"main":{"heartbeat":{"every":"4h"}}}}}'
invalid='{"agents":{"defaults":{"notARealSetting":true}}}'
if [[ "$PROOF_SIDE" == base ]]; then
  run_case base-legacy "$legacy" config-invalid
else
  run_case candidate-legacy "$legacy" accept
  run_case candidate-invalid-control "$invalid" notARealSetting
fi
