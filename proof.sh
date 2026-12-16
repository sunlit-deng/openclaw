#!/usr/bin/env bash
set -euo pipefail
repo="$PWD"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

make_state() {
  local home="$1"
  local state="$home/.openclaw"
  mkdir -p "$state/workspace" "$state/state" "$state/agents/main/agent"
  printf 'keep workspace\n' > "$state/workspace/handoff.md"
  printf 'sqlite sentinel\n' > "$state/state/openclaw.sqlite"
  printf 'agent sqlite sentinel\n' > "$state/agents/main/agent/openclaw-agent.sqlite"
  printf '{}\n' > "$state/openclaw.json"
}

run_reset() {
  local home="$1" dry="$2" output="$3" config_path="$4"
  local args=(reset --scope config --yes --non-interactive)
  if [[ "$dry" == true ]]; then args+=(--dry-run); fi
  set +e
  (cd "$repo" && env OPENCLAW_HOME="$home" OPENCLAW_STATE_DIR="$home/.openclaw" OPENCLAW_CONFIG_PATH="$config_path" OPENCLAW_LOG_LEVEL=silent pnpm --silent openclaw "${args[@]}") >"$output" 2>&1
  local status=$?
  set -e
  printf '%s\n' "$status"
}

reported_home="$work/reported-home"
make_state "$reported_home"
reported_state="$reported_home/.openclaw"
if [[ "$PROOF_SIDE" == base ]]; then
  preview_status="$(run_reset "$reported_home" true "$work/preview.log" "$reported_state")"
  test "$preview_status" -eq 0
  grep -Fq "[dry-run] remove $reported_state" "$work/preview.log"
  reset_status="$(run_reset "$reported_home" false "$work/reset.log" "$reported_state")"
  test "$reset_status" -eq 0
  test ! -e "$reported_state"
else
  for dry in true false; do
    status="$(run_reset "$reported_home" "$dry" "$work/reset-$dry.log" "$reported_state")"
    test "$status" -ne 0
    grep -Fq 'Refusing to remove directory for file-only reset' "$work/reset-$dry.log"
    test -f "$reported_state/workspace/handoff.md"
    test -f "$reported_state/state/openclaw.sqlite"
    test -f "$reported_state/agents/main/agent/openclaw-agent.sqlite"
  done
fi

control_home="$work/regular-config-home"
make_state "$control_home"
control_state="$control_home/.openclaw"
control_status="$(run_reset "$control_home" false "$work/control.log" "$control_state/openclaw.json")"
test "$control_status" -eq 0
test ! -e "$control_state/openclaw.json"
test -f "$control_state/workspace/handoff.md"
test -f "$control_state/state/openclaw.sqlite"
test -f "$control_state/agents/main/agent/openclaw-agent.sqlite"
printf 'PASS side=%s directory-target outcome verified; regular-file config control preserved unrelated data\n' "$PROOF_SIDE"
