#!/usr/bin/env bash
set -euo pipefail

if [[ "${PROOF_SIDE:-}" != "base" && "${PROOF_SIDE:-}" != "candidate" ]]; then
  echo "PROOF_SIDE must be base or candidate" >&2
  exit 2
fi

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

run_case() {
  local name="$1"
  local expected_code="$2"
  local expected_text="$3"
  shift 3

  local home="$tmp/home-$name"
  local state="$tmp/state-$name"
  mkdir -m 700 -p "$home" "$state"
  local output status
  set +e
  output="$(timeout 20s env HOME="$home" OPENCLAW_STATE_DIR="$state" pnpm exec tsx src/entry.ts uninstall "$@" </dev/null 2>&1)"
  status=$?
  set -e
  if [[ "$status" -ne "$expected_code" ]]; then
    echo "$name: expected exit $expected_code, got $status" >&2
    echo "$output" >&2
    return 1
  fi
  if ! grep -Fq "$expected_text" <<<"$output"; then
    echo "$name: expected output marker not found: $expected_text" >&2
    echo "$output" >&2
    return 1
  fi
  echo "$name: exit=$status marker=$expected_text"
}

if [[ "$PROOF_SIDE" == "base" ]]; then
  run_case bare 13 "Uninstall which components?"
  run_case all 13 "Proceed with uninstall?" --all
else
  run_case bare 1 "Non-interactive uninstall requires --yes."
  run_case all 1 "Non-interactive uninstall requires --yes." --all
fi

# The merged dry-run fix must remain a prompt-free, non-destructive control.
run_case dry-run-all 0 "[dry-run] remove gateway service" --dry-run --all
