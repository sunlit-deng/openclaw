#!/usr/bin/env bash
set -euo pipefail

side=${PROOF_SIDE:?PROOF_SIDE must be base or candidate}
input_head=$(node -p 'require("/inputs.json").head')
input_base=$(node -p 'require("/inputs.json").base')
previous_head=38137fd8be2a3d236d436ef73d31d031e82f385c
delete_test=ui/src/components/session-organizer-batch-mutations.test.ts
history_test=ui/src/pages/chat/chat-history-subscription-admission.test.ts

if [[ "$side" == base ]]; then
  test "$(git rev-parse HEAD)" = "$input_base"
  git fetch -q --no-tags --depth=1 origin refs/pull/199398/head
  test "$(git rev-parse FETCH_HEAD)" = "$previous_head"
  git fetch -q --no-tags --depth=1 https://github.com/sunlit-deng/openclaw.git \
    "refs/heads/auto-pr-validation-source/$input_head"
  git show "FETCH_HEAD:$delete_test" > /tmp/session-organizer-candidate.test.ts
  git show "FETCH_HEAD:$history_test" > /tmp/chat-history-candidate.test.ts
  git switch -q --detach "$previous_head"
  pnpm install --frozen-lockfile --store-dir /work/store
  cp /tmp/session-organizer-candidate.test.ts "$delete_test"
  cp /tmp/chat-history-candidate.test.ts "$history_test"

  output=$(mktemp)
  test_name='keeps the row owner when batch-deleting a global session|keeps the row owner when deleting a global session|keeps bundled initial history for an ACP key while the agent roster is not loaded'
  set +e
  pnpm test "$delete_test" "$history_test" --maxWorkers=1 -t "$test_name" >"$output" 2>&1
  status=$?
  set -e
  if [[ "$status" -eq 0 ]]; then
    cat "$output"
    echo "expected the previous PR head to lose the row owner and ACP history regressions" >&2
    rm -f "$output" /tmp/session-organizer-candidate.test.ts /tmp/chat-history-candidate.test.ts
    exit 1
  fi
  for expected in \
    "keeps the row owner when batch-deleting a global session" \
    "keeps the row owner when deleting a global session" \
    "keeps bundled initial history for an ACP key while the agent roster is not loaded"; do
    if ! grep -Fq "$expected" "$output"; then
      cat "$output"
      echo "baseline failed outside expected regression: $expected" >&2
      rm -f "$output" /tmp/session-organizer-candidate.test.ts /tmp/chat-history-candidate.test.ts
      exit 1
    fi
  done
  echo "expected baseline failures confirmed: global delete owner and cold ACP initial history"
  rm -f "$output" /tmp/session-organizer-candidate.test.ts /tmp/chat-history-candidate.test.ts
elif [[ "$side" == candidate ]]; then
  test "$(git rev-parse HEAD)" = "$input_head"
  pnpm test --config test/vitest/vitest.ui-e2e.config.ts --configLoader runner \
    ui/src/e2e/session-management.deleted-acp-owner.real-gateway.e2e.test.ts --maxWorkers=1
else
  echo "unexpected PROOF_SIDE: $side" >&2
  exit 1
fi
