#!/usr/bin/env bash
set -euo pipefail

side=${PROOF_SIDE:?PROOF_SIDE must be base or candidate}
input_head=$(node -p 'require("./inputs.json").head')
input_base=$(node -p 'require("./inputs.json").base')
source_ref="auto-pr-validation-source/$input_head"
test_file=extensions/codex/src/app-server/transport-process-registration.test.ts
test_filter='unreadable parent process identity'
work=$(mktemp -d)
cleanup() { rm -rf "$work"; }
trap cleanup EXIT

test "$(uname -s)" = Darwin
test "$(node -p 'process.platform')" = darwin
test "$(node -p 'process.arch')" = arm64
test -z "${GH_TOKEN:-}${GITHUB_TOKEN:-}${SSH_AUTH_SOCK:-}"

mkdir -p "$work/repo"
git -C "$work/repo" init -q
if [[ "$side" == base ]]; then
  remote=https://github.com/openclaw/openclaw.git
  target=$input_base
else
  remote=https://github.com/sunlit-deng/openclaw.git
  target=$input_head
fi
git -C "$work/repo" remote add origin "$remote"
git -C "$work/repo" fetch -q --no-tags --depth=1 origin "$target"
test "$(git -C "$work/repo" rev-parse FETCH_HEAD)" = "$target"
git -C "$work/repo" switch -q --detach "$target"

if [[ "$side" == base ]]; then
  git -C "$work/repo" fetch -q --no-tags --depth=1 \
    https://github.com/sunlit-deng/openclaw.git "refs/heads/$source_ref"
  test "$(git -C "$work/repo" rev-parse FETCH_HEAD)" = "$input_head"
  git -C "$work/repo" show "FETCH_HEAD:$test_file" > "$work/candidate-test.ts"
  cp "$work/candidate-test.ts" "$work/repo/$test_file"
elif [[ "$side" != candidate ]]; then
  echo "unexpected PROOF_SIDE: $side" >&2
  exit 1
fi

cd "$work/repo"
corepack enable
corepack prepare pnpm@12.15.0 --activate
test "$(pnpm --version)" = 12.15.0
pnpm install --frozen-lockfile --store-dir "$work/pnpm-store"

log="$work/focused-test.log"
if [[ "$side" == base ]]; then
  set +e
  pnpm test "$test_file" --maxWorkers=1 -t "$test_filter" > "$log" 2>&1
  status=$?
  set -e
  if [[ "$status" -eq 0 ]]; then
    cat "$log"
    echo "pinned base unexpectedly passed the reboot regression tests" >&2
    exit 1
  fi
  grep -Fq 'clears a registration only when the child snapshot and signal probe confirm absence' "$log"
  grep -Fq 'preserves a registration when the child remains visible despite its unreadable parent' "$log"
  echo "expected pinned-base failures confirmed for both unreadable-parent cases"
else
  pnpm test "$test_file" --maxWorkers=1 -t "$test_filter" > "$log" 2>&1 || {
    cat "$log"
    exit 1
  }
  grep -Fq 'clears a registration only when the child snapshot and signal probe confirm absence' "$log"
  grep -Fq 'preserves a registration when the child remains visible despite its unreadable parent' "$log"
  echo "candidate passed both native Darwin unreadable-parent cases"
fi
