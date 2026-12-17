#!/usr/bin/env bash
set -euo pipefail

if [[ ${PROOF_SIDE:-} != base && ${PROOF_SIDE:-} != candidate ]]; then
  echo "PROOF_SIDE must be base or candidate" >&2
  exit 2
fi
repo_root="$(git rev-parse --show-toplevel)"
tmp_root="$(mktemp -d)"
trap 'rm -rf "$tmp_root"' EXIT

run_case() {
  local port="$1"
  local name="$2"
  local case_dir="$tmp_root/$name"
  mkdir -p "$case_dir/home" "$case_dir/state"
  cat > "$case_dir/openclaw.json" <<JSON
{"gateway":{"bind":"lan","port":$port,"auth":{"mode":"token","token":"public-proof-token"}}}
JSON
  (
    cd "$repo_root"
    HOME="$case_dir/home" \
      OPENCLAW_CONFIG_PATH="$case_dir/openclaw.json" \
      OPENCLAW_STATE_DIR="$case_dir/state" \
      OPENCLAW_GATEWAY_PORT="" \
      node scripts/run-node.mjs openclaw.mjs qr --json
  ) > "$case_dir/output.json" 2> "$case_dir/stderr.log"
  node --input-type=module - "$case_dir/output.json" "$port" "$PROOF_SIDE" <<'NODEJS'
import fs from "node:fs";
const [outputPath, portText, side] = process.argv.slice(2);
const output = fs.readFileSync(outputPath, "utf8").trim();
const result = JSON.parse(output);
if (typeof result.gatewayUrl !== "string" || typeof result.setupCode !== "string") {
  throw new Error("QR CLI did not return a setup URL and setup code");
}
const payload = JSON.parse(Buffer.from(result.setupCode, "base64url").toString("utf8"));
if (payload.url !== result.gatewayUrl) {
  throw new Error("QR URL differs from the encoded pairing URL");
}
const port = Number(portText);
const explicitPort = result.gatewayUrl.endsWith(`:${port}`);
if (port === 80 && side === "base" && explicitPort) {
  throw new Error("Pinned base unexpectedly retained the explicit WebSocket default port");
}
if (port === 80 && side === "candidate" && !explicitPort) {
  throw new Error("Candidate omitted configured WebSocket port 80");
}
if (port !== 80 && !explicitPort) {
  throw new Error("Non-default port control was not retained");
}
console.log(`side=${side} port=${port} explicit=${explicitPort} setupCodeUrlMatches=true`);
NODEJS
}

run_case 80 port-80
run_case 18789 non-default-port
