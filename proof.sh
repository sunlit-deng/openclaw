#!/usr/bin/env bash
set -euo pipefail
command -v rg >/dev/null

side=${PROOF_SIDE:?PROOF_SIDE must be base or candidate}
input_head=$(node -p 'require("/inputs.json").head')
input_base=$(node -p 'require("/inputs.json").base')
previous_head=38137fd8be2a3d236d436ef73d31d031e82f385c
global_test_file=ui/src/components/session-organizer-batch-mutations.test.ts
history_test_file=ui/src/pages/chat/chat-history-subscription-admission.test.ts
global_tests='keeps the row owner when batch-deleting a global session|keeps the row owner when deleting a global session'
history_test='keeps bundled initial history for an ACP key while the agent roster is not loaded'
work=$(mktemp -d)
cleanup() {
  rm -rf "$work"
}
trap cleanup EXIT

expect_previous_failure() {
  local test_file=$1
  local test_name=$2
  local output="$work/negative-control.log"
  if pnpm --dir ui test "${test_file#ui/}" --maxWorkers=1 -t "$test_name" >"$output" 2>&1; then
    cat "$output"
    echo "previously reviewed head unexpectedly passed: $test_name" >&2
    exit 1
  fi
  if ! rg -Fq "$test_name" "$output" || ! rg -Fiq "expected" "$output"; then
    cat "$output"
    echo "baseline failed for an unexpected reason: $test_name" >&2
    exit 1
  fi
  echo "expected baseline regression confirmed: $test_name"
}

if [[ "$side" == base ]]; then
  test "$(git rev-parse HEAD)" = "$input_base"
  git fetch -q --no-tags --depth=1 https://github.com/openclaw/openclaw.git refs/pull/199398/head
  test "$(git rev-parse FETCH_HEAD)" = "$previous_head"
  git fetch -q --no-tags --depth=1 https://github.com/sunlit-deng/openclaw.git \
    "refs/heads/auto-pr-validation-source/$input_head"
  for test_file in "$global_test_file" "$history_test_file"; do
    mkdir -p "$work/$(dirname "$test_file")"
    git show "FETCH_HEAD:$test_file" > "$work/$test_file"
  done
  git switch -q --detach "$previous_head"
  pnpm install --frozen-lockfile --store-dir /work/store
  cp "$work/$global_test_file" "$global_test_file"
  expect_previous_failure "$global_test_file" "$global_tests"
  cp "$work/$history_test_file" "$history_test_file"
  expect_previous_failure "$history_test_file" "$history_test"
elif [[ "$side" == candidate ]]; then
  test "$(git rev-parse HEAD)" = "$input_head"
  pnpm --dir ui test "${global_test_file#ui/}" --maxWorkers=1 -t "$global_tests"
  pnpm --dir ui test "${history_test_file#ui/}" --maxWorkers=1 -t "$history_test"
else
  echo "unexpected PROOF_SIDE: $side" >&2
  exit 1
fi

