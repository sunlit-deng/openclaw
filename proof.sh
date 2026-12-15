#!/usr/bin/env bash
set -euo pipefail

test "${PROOF_SIDE:-}" = "base" || test "${PROOF_SIDE:-}" = "candidate"
candidate_sha="$(node -p 'JSON.parse(require("node:fs").readFileSync("/inputs.json", "utf8")).head')"
if [[ ! "$candidate_sha" =~ ^[a-f0-9]{40}$ ]]; then
  echo "validation plan has an invalid candidate SHA"
  exit 1
fi

e2e_test="ui/src/e2e/chat-header-session-lineage.e2e.test.ts"
if [[ "$PROOF_SIDE" == "base" ]]; then
  source_remote="https://github.com/sunlit-deng/openclaw.git"
  source_ref="refs/heads/auto-pr-validation-source/${candidate_sha}"
  git fetch --quiet --no-tags --depth=1 "$source_remote" "$source_ref"
  test "$(git rev-parse FETCH_HEAD)" = "$candidate_sha"
  git show "FETCH_HEAD:${e2e_test}" > "$e2e_test"
fi

log_file="$(mktemp)"
trap 'rm -f "$log_file"' EXIT
set +e
node scripts/run-vitest.mjs run --config test/vitest/vitest.ui-e2e.config.ts --configLoader runner "$e2e_test" >"$log_file" 2>&1
test_status=$?
set -e

if [[ "$PROOF_SIDE" == "base" ]]; then
  if [[ "$test_status" -eq 0 ]]; then
    echo "base unexpectedly removed the promoted session parent breadcrumb"
    exit 1
  fi
  if ! grep -Fq 'respects explicit child placement in the actual chat header' "$log_file" \
    || ! grep -Eiq 'expected[[:space:]]+1.*\+?0|Expected:[[:space:]]*0' "$log_file"; then
    tail -n 35 "$log_file"
    echo "base did not fail at the expected promoted-header assertion"
    exit 1
  fi
  echo "base browser proof: promoted session still shows the former parent breadcrumb"
else
  if [[ "$test_status" -ne 0 ]]; then
    tail -n 35 "$log_file"
    echo "candidate browser proof did not pass"
    exit 1
  fi
  echo "candidate browser proof: promoted session hides its former parent breadcrumb; nested-session controls pass"
fi
