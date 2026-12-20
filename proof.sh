#!/usr/bin/env bash
set -euo pipefail

side=${PROOF_SIDE:?PROOF_SIDE must be base or candidate}
input_head=$(node -p 'require("/inputs.json").head')
input_base=$(node -p 'require("/inputs.json").base')
previous_head=91914ad41cbd6ade3df000e5dc722f15d4ce9856
tests=(
  ui/src/components/session-organizer-batch-mutations.test.ts
  ui/src/pages/chat/chat-history-subscription-admission.test.ts
  ui/src/lib/sessions/session-patch-owner-params.test.ts
)
e2e_test=ui/src/e2e/session-management.deleted-acp-owner.real-gateway.e2e.test.ts

run_ui_tests() {
  pnpm --dir ui test \
    components/session-organizer-batch-mutations.test.ts \
    pages/chat/chat-history-subscription-admission.test.ts \
    lib/sessions/session-patch-owner-params.test.ts \
    --maxWorkers=1
}

run_browser_test() {
  node scripts/run-vitest.mjs run \
    --config test/vitest/vitest.ui-e2e.config.ts \
    --configLoader runner "$e2e_test" --maxWorkers=1
}

if [[ "$side" == base ]]; then
  test "$(git rev-parse HEAD)" = "$input_base"
  git fetch -q --no-tags --depth=1 https://github.com/openclaw/openclaw.git \
    refs/pull/199398/head
  test "$(git rev-parse FETCH_HEAD)" = "$previous_head"
  git switch -q --detach "$previous_head"
elif [[ "$side" == candidate ]]; then
  test "$(git rev-parse HEAD)" = "$input_head"
else
  echo "unexpected PROOF_SIDE: $side" >&2
  exit 1
fi

export PLAYWRIGHT_BROWSERS_PATH=/work/browsers
pnpm exec playwright install chromium
pnpm ui:build
run_ui_tests
run_browser_test
