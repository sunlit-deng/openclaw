#!/usr/bin/env bash
set -euo pipefail

candidate="$(node -p 'require("/inputs.json").head')"
source_test="ui/src/e2e/chat-mention-invite-paste.e2e.test.ts"
proof_test="ui/src/e2e/issue-233903-proof.e2e.test.ts"
if [[ "$PROOF_SIDE" == base ]]; then
  git fetch -q --no-tags --depth=1 --filter=blob:none \
    https://github.com/sunlit-deng/openclaw.git \
    "refs/heads/auto-pr-validation-source/$candidate"
  test "$(git rev-parse FETCH_HEAD)" = "$candidate"
  git show "FETCH_HEAD:$source_test" > "$proof_test"
elif [[ "$PROOF_SIDE" == candidate ]]; then
  cp "$source_test" "$proof_test"
else
  printf 'Unexpected proof side: %s\n' "$PROOF_SIDE" >&2
  exit 1
fi

log="$(mktemp)"
trap 'rm -f "$proof_test" "$log"' EXIT
set +e
node scripts/run-vitest.mjs run \
  --config test/vitest/vitest.ui-e2e.config.ts \
  "$proof_test" >"$log" 2>&1
status=$?
set -e

fail() {
  printf 'UI invitation paste proof failed for %s (test exit %s).\n' "$PROOF_SIDE" "$status" >&2
  tail -n 60 "$log" >&2
  exit 1
}

if ! grep -Fq 'ISSUE_233903_PROOF=' "$log"; then
  fail
fi
observed="$(grep -F 'ISSUE_233903_PROOF=' "$log" | tail -n 1)"
if [[ "$PROOF_SIDE" == base ]]; then
  [[ "$status" -ne 0 ]] || fail
  count="$(printf '%s\n' "$observed" | awk -F '"access":null' '{ count += NF - 1 } END { print count + 0 }')"
  [[ "$count" == 2 ]] || fail
  printf 'Base reproduced the missing invitation access in both sent mentions.\n'
else
  [[ "$status" -eq 0 ]] || fail
  grep -Fq '"inviteLabel":"Can suggest"' <<<"$observed" || fail
  count="$(printf '%s\n' "$observed" | awk -F '"access":"suggest"' '{ count += NF - 1 } END { print count + 0 }')"
  [[ "$count" == 2 ]] || fail
  printf 'Candidate preserved Can suggest for both sent mentions.\n'
fi
