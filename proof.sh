#!/usr/bin/env bash
set -euo pipefail

side=${PROOF_SIDE:-candidate}
test_file=src/cron/session-cron-result-single-copy.gateway.integration.test.ts
overload_test='recovers after a tool-success overload with a long Retry-After through the real Gateway and agent runner'
generic_test='does not quick-retry a generic provider failure that quotes an overload marker'

if [[ "$side" == "base" ]]; then
  candidate_head=$(node -p 'require("/inputs.json").head')
  candidate_test=src/cron/session-cron-result-single-copy.candidate-proof.test.ts
  proof_log=$(mktemp)
  cleanup() {
    rm -f "$proof_log" "$candidate_test"
  }
  trap cleanup EXIT
  git fetch -q --no-tags --depth=1 https://github.com/sunlit-deng/openclaw.git \
    "refs/heads/auto-pr-validation-source/$candidate_head"
  git show "FETCH_HEAD:$test_file" > "$candidate_test"
  set +e
  OPENCLAW_CRON_GATEWAY_RECOVERY_PROOF=1 PROOF_SIDE=base pnpm test \
    "$candidate_test" --maxWorkers=1 -t "$overload_test" >"$proof_log" 2>&1
  proof_status=$?
  set -e
  if [[ "$proof_status" -eq 0 ]] || \
    ! grep -Fq '[cron-gateway-base-control] {"errorReason":"unknown"' "$proof_log"; then
    cat "$proof_log"
    echo "base Gateway negative control did not reproduce the unclassified provider error" >&2
    exit 1
  fi
  echo "base Gateway control: structured provider overload remains unknown; no quick retry is scheduled"
  OPENCLAW_CRON_GATEWAY_RECOVERY_PROOF=1 PROOF_SIDE=base pnpm test \
    "$candidate_test" --maxWorkers=1 -t "$generic_test"
elif [[ "$side" == "candidate" ]]; then
  OPENCLAW_CRON_GATEWAY_RECOVERY_PROOF=1 PROOF_SIDE=candidate pnpm test \
    "$test_file" --maxWorkers=1 -t "$overload_test|$generic_test"
else
  echo "unexpected PROOF_SIDE: $side" >&2
  exit 1
fi
