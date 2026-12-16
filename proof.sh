#!/usr/bin/env bash
set -euo pipefail

side=${PROOF_SIDE:?PROOF_SIDE must be base or candidate}
input_head=$(node -p 'require("/inputs.json").head')
input_base=$(node -p 'require("/inputs.json").base')
reviewed_head=38137fd8be2a3d236d436ef73d31d031e82f385c
retained_key=agent:acp-unlisted:acp:00000000-0000-4000-8000-000000000001
delete_test=ui/src/components/session-organizer-batch-mutations.test.ts
history_test=ui/src/pages/chat/chat-history-subscription-admission.test.ts
e2e_test=ui/src/e2e/session-management.deleted-acp-owner.real-gateway.e2e.test.ts
browser_test='lists, opens, and deletes a retained ACP session after its agent is removed'
work=$(mktemp -d)
cleanup() { rm -rf "$work"; }
trap cleanup EXIT

strip_ansi() {
  node -e 'const fs=require("node:fs");process.stdout.write(fs.readFileSync(process.argv[1],"utf8").replace(/\u001b\[[0-9;]*[A-Za-z]/gu,""))' "$1" > "$2"
}

run_old_head_negative_control() {
  local test_file=$1 test_pattern=$2 expected_name=$3 output="$work/negative-control.log" normalized="$work/negative-control.normalized.log"
  if pnpm --dir ui test "${test_file#ui/}" --maxWorkers=1 -t "$test_pattern" >"$output" 2>&1; then
    cat "$output"
    echo "reviewed head unexpectedly passed regression control: $test_pattern" >&2
    exit 1
  fi
  strip_ansi "$output" "$normalized"
  if ! rg -Fq "$expected_name" "$normalized" || ! rg -Fiq "expected" "$normalized"; then
    cat "$output"
    echo "reviewed head failed outside the expected regression: $test_pattern" >&2
    exit 1
  fi
  echo "expected reviewed-head regression confirmed: $test_pattern"
}

run_ui_browser_test() {
  node scripts/run-vitest.mjs run \
    --config test/vitest/vitest.ui-e2e.config.ts \
    --configLoader runner "$e2e_test" --maxWorkers=1
}

if [[ "$side" == base ]]; then
  test "$(git rev-parse HEAD)" = "$input_base"
  test "$input_base" = d928b16d39255dba2937c3fe51fa74000f564a45
  git fetch -q --no-tags --depth=1 https://github.com/sunlit-deng/openclaw.git \
    "refs/heads/auto-pr-validation-source/$input_head"
  for test_file in "$delete_test" "$history_test" "$e2e_test"; do
    mkdir -p "$work/$(dirname "$test_file")"
    git show "FETCH_HEAD:$test_file" > "$work/$test_file"
  done

  export PLAYWRIGHT_BROWSERS_PATH=/work/browsers
  pnpm exec playwright install chromium
  cp "$work/$e2e_test" "$e2e_test"
  pnpm build
  set +e
  run_ui_browser_test >"$work/main-negative-control.log" 2>&1
  status=$?
  set -e
  strip_ansi "$work/main-negative-control.log" "$work/main-negative-control.normalized.log"
  if [[ "$status" -eq 0 ]] \
    || ! rg -Fq "$browser_test" "$work/main-negative-control.normalized.log" \
    || ! rg -Fq "$retained_key" "$work/main-negative-control.normalized.log" \
    || ! rg -Fq 'agent:main:main' "$work/main-negative-control.normalized.log"; then
    cat "$work/main-negative-control.log"
    echo "pinned main did not reproduce the retained ACP browser regression" >&2
    exit 1
  fi
  echo "expected pinned-main browser regression confirmed at $input_base"

  rm -f -- "$e2e_test"
  git fetch -q --no-tags --depth=1 https://github.com/openclaw/openclaw.git refs/pull/199398/head
  test "$(git rev-parse FETCH_HEAD)" = "$reviewed_head"
  git switch -q --detach "$reviewed_head"
  pnpm install --frozen-lockfile --store-dir /work/store
  cp "$work/$delete_test" "$delete_test"
  cp "$work/$history_test" "$history_test"
  run_old_head_negative_control "$delete_test" \
    'keeps the row owner when batch-deleting a global session' \
    'keeps the row owner when batch-deleting a global session'
  run_old_head_negative_control "$delete_test" \
    'keeps the row owner when deleting a global session' \
    'keeps the row owner when deleting a global session'
  run_old_head_negative_control "$history_test" \
    'keeps bundled initial history for an ACP key while the agent roster is not loaded' \
    'keeps bundled initial history for an ACP key while the agent roster is not loaded'
elif [[ "$side" == candidate ]]; then
  test "$(git rev-parse HEAD)" = "$input_head"
  export PLAYWRIGHT_BROWSERS_PATH=/work/browsers
  pnpm build
  run_ui_browser_test
else
  echo "unexpected PROOF_SIDE: $side" >&2
  exit 1
fi
