#!/usr/bin/env bash
set -euo pipefail

side=${PROOF_SIDE:?PROOF_SIDE must be base or candidate}
input_head=$(node -p 'require("/inputs.json").head')
input_base=$(node -p 'require("/inputs.json").base')
test_file=src/cron/session-cron-result-single-copy.gateway.integration.test.ts
test_name='recovers after a tool-success overload code with a long Retry-After through the real Gateway and agent runner'

if [[ "$side" == base ]]; then
  test "$(git rev-parse HEAD)" = "$input_base"
  git fetch -q --no-tags --depth=1 https://github.com/sunlit-deng/openclaw.git \
    "refs/heads/auto-pr-validation-source/$input_head"
  git show "FETCH_HEAD:$test_file" > /tmp/session-cron-recovery-candidate.test.ts
  pnpm install --frozen-lockfile --store-dir /work/store
  cp /tmp/session-cron-recovery-candidate.test.ts "$test_file"
  output=$(mktemp)
  set +e
  PROOF_SIDE=base OPENCLAW_CRON_GATEWAY_RECOVERY_PROOF=1 pnpm test "$test_file" --maxWorkers=1 -t "$test_name" >"$output" 2>&1
  status=$?
  set -e
  if [[ "$status" -eq 0 ]] || ! grep -Fq "$test_name" "$output" || ! grep -Fq "errorReason" "$output"; then
    cat "$output"
    echo "validation base failed for an unexpected reason in the post-tool overload scenario" >&2
    rm -f "$output" /tmp/session-cron-recovery-candidate.test.ts
    exit 1
  fi
  echo "expected validation-base failure confirmed: provider overload code is not preserved for cron retry"
  rm -f "$output" /tmp/session-cron-recovery-candidate.test.ts
elif [[ "$side" == candidate ]]; then
  test "$(git rev-parse HEAD)" = "$input_head"
  PROOF_SIDE=candidate OPENCLAW_CRON_GATEWAY_RECOVERY_PROOF=1 pnpm test "$test_file" --maxWorkers=1 -t "$test_name"
else
  echo "unexpected PROOF_SIDE: $side" >&2
  exit 1
fi
