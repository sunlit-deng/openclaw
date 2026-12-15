#!/usr/bin/env bash
set -euo pipefail

side=${PROOF_SIDE:?PROOF_SIDE must be base or candidate}
input_head=$(node -p 'require("/inputs.json").head')
input_base=$(node -p 'require("/inputs.json").base')
delete_test=ui/src/components/session-organizer-batch-mutations.test.ts
history_test=ui/src/pages/chat/chat-history-subscription-admission.test.ts
test_name='keeps the row owner when batch-deleting a global session|keeps the row owner when deleting a global session|keeps bundled initial history for an ACP key while the agent roster is not loaded'

if [[ "$side" == base ]]; then
  test "$(git rev-parse HEAD)" = "$input_base"
  test "$input_base" = 38137fd8be2a3d236d436ef73d31d031e82f385c
  git fetch -q --no-tags --depth=1 https://github.com/sunlit-deng/openclaw.git \
    "refs/heads/auto-pr-validation-source/$input_head"
  git show "FETCH_HEAD:$delete_test" > /tmp/session-organizer-candidate.test.ts
  git show "FETCH_HEAD:$history_test" > /tmp/chat-history-candidate.test.ts
  cp /tmp/session-organizer-candidate.test.ts "$delete_test"
  cp /tmp/chat-history-candidate.test.ts "$history_test"

  output=$(mktemp)
  test_name='keeps the row owner when batch-deleting a global session|keeps the row owner when deleting a global session|keeps bundled initial history for an ACP key while the agent roster is not loaded'
  set +e
  pnpm --dir ui test \
    "${delete_test#ui/}" "${history_test#ui/}" --maxWorkers=1 -t "$test_name" >"$output" 2>&1
  status=$?
  set -e
  if [[ "$status" -eq 0 ]]; then
    cat "$output"
    echo "expected the original PR head to lose the global owner and cold ACP history regressions" >&2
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
  pnpm --dir ui test \
    "${delete_test#ui/}" "${history_test#ui/}" --maxWorkers=1 -t "$test_name"
else
  echo "unexpected PROOF_SIDE: $side" >&2
  exit 1
fi
