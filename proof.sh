#!/usr/bin/env bash
set -euo pipefail

case "${PROOF_SIDE:-}" in
  base) expected_icloud="clear" ;;
  candidate) expected_icloud="warn" ;;
  *) echo "PROOF_SIDE must be base or candidate" >&2; exit 2 ;;
esac

temp_home="$(mktemp -d)"
trap 'rm -rf "$temp_home"' EXIT

icloud_root="$temp_home/Library/Mobile Documents/com~apple~CloudDocs"
dropbox_root="$temp_home/Library/CloudStorage/Dropbox"
local_root="$temp_home/.openclaw-local"
mkdir -p "$icloud_root/state" "$dropbox_root/state" "$local_root/state"
printf '{}\n' > "$icloud_root/openclaw.json"
printf '{}\n' > "$dropbox_root/openclaw.json"
printf '{}\n' > "$local_root/openclaw.json"

finding_status() {
  node --input-type=commonjs -e '
const fs = require("node:fs");
const root = JSON.parse(fs.readFileSync(0, "utf8"));
function hasSyncedFinding(value) {
  if (Array.isArray(value)) return value.some(hasSyncedFinding);
  if (!value || typeof value !== "object") return false;
  if (value.checkId === "fs.synced_dir") return true;
  return Object.values(value).some(hasSyncedFinding);
}
process.stdout.write(hasSyncedFinding(root) ? "warn" : "clear");
'
}

run_case() {
  local label="$1" state_dir="$2" config_path="$3" expected="$4" actual
  actual="$(
    HOME="$temp_home" OPENCLAW_STATE_DIR="$state_dir" OPENCLAW_CONFIG_PATH="$config_path" \
      node --import tsx src/entry.ts security audit --json | finding_status
  )"
  if [[ "$actual" != "$expected" ]]; then
    printf '%s expected=%s actual=%s\n' "$label" "$expected" "$actual" >&2
    return 1
  fi
  printf '%s=%s\n' "$label" "$actual"
}

run_case icloud_state "$icloud_root/state" "$local_root/openclaw.json" "$expected_icloud"
run_case icloud_config "$local_root/state" "$icloud_root/openclaw.json" "$expected_icloud"
run_case dropbox "$dropbox_root/state" "$dropbox_root/openclaw.json" warn
run_case local "$local_root/state" "$local_root/openclaw.json" clear
