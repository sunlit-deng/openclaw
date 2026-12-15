#!/usr/bin/env bash
set -euo pipefail
command -v rg >/dev/null

side=${PROOF_SIDE:?PROOF_SIDE must be base or candidate}
input_head=$(node -p 'require("/inputs.json").head')
input_base=$(node -p 'require("/inputs.json").base')
previous_head=1ae1cbb4b2d2e2e1af54f8f5ea01cbeb625b776a
test_file=src/agents/worktrees/service.gitlink-gc.test.ts
update_test='preserves a staged gitlink update when removing an empty checkout'
delete_test='preserves a staged gitlink deletion when removing an empty checkout'
ignored_test='preserves a staged gitlink update when .gitmodules ignores submodule changes'

if [[ "$side" == base ]]; then
  test "$(git rev-parse HEAD)" = "$input_base"
  git fetch -q --no-tags --depth=1 https://github.com/openclaw/openclaw.git refs/pull/209918/head
  test "$(git rev-parse FETCH_HEAD)" = "$previous_head"
  git fetch -q --no-tags --depth=1 https://github.com/sunlit-deng/openclaw.git \
    "refs/heads/auto-pr-validation-source/$input_head"
  git show "FETCH_HEAD:$test_file" > /tmp/service.gitlink-gc-candidate.test.ts
  git switch -q --detach "$previous_head"
  cp /tmp/service.gitlink-gc-candidate.test.ts "$test_file"
  pnpm install --frozen-lockfile --store-dir /work/store
  pnpm test "$test_file" --maxWorkers=1 -t "$update_test"
  for test_name in "$delete_test" "$ignored_test"; do
    output=$(mktemp)
    set +e
    pnpm test "$test_file" --maxWorkers=1 -t "$test_name" >"$output" 2>&1
    status=$?
    set -e
    if [[ "$status" -eq 0 ]]; then
      cat "$output"
      echo "expected the previously reviewed head to lose staged gitlink state: $test_name" >&2
      rm -f "$output" /tmp/service.gitlink-gc-candidate.test.ts
      exit 1
    fi
    expected_failure='to contain'
    if [[ "$test_name" == "$delete_test" ]]; then
      expected_failure='to be'
    fi
    if ! grep -Fq "$test_name" "$output" || ! grep -Fq "$expected_failure" "$output"; then
      cat "$output"
      echo "baseline failed for an unexpected reason: $test_name" >&2
      rm -f "$output" /tmp/service.gitlink-gc-candidate.test.ts
      exit 1
    fi
    echo "expected baseline failure confirmed: $test_name"
    rm -f "$output"
  done
  rm -f /tmp/service.gitlink-gc-candidate.test.ts
elif [[ "$side" == candidate ]]; then
  test "$(git rev-parse HEAD)" = "$input_head"
  pnpm test "$test_file" --maxWorkers=1 -t "$update_test|$delete_test|$ignored_test"
else
  echo "unexpected PROOF_SIDE: $side" >&2
  exit 1
fi
