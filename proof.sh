#!/usr/bin/env bash
set -euo pipefail
command -v rg >/dev/null

side=${PROOF_SIDE:?PROOF_SIDE must be base or candidate}
input_head=$(node -p 'require("/inputs.json").head')
input_base=$(node -p 'require("/inputs.json").base')
test_file=src/agents/worktrees/service.gitlink-gc.test.ts
delete_test='preserves a staged gitlink deletion when removing an empty checkout'
ignored_test='preserves a staged gitlink update when .gitmodules ignores submodule changes'

if [[ "$side" == base ]]; then
  test "$(git rev-parse HEAD)" = "$input_base"
  git fetch -q --no-tags --depth=1 https://github.com/sunlit-deng/openclaw.git \
    "refs/heads/auto-pr-validation-source/$input_head"
  git show "FETCH_HEAD:$test_file" > /tmp/service.gitlink-gc-candidate.test.ts
  cp /tmp/service.gitlink-gc-candidate.test.ts "$test_file"
  pnpm install --frozen-lockfile --store-dir /work/store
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
    if ! grep -Fq "$test_name" "$output"; then
      cat "$output"
      echo "baseline failed for an unexpected reason: $test_name" >&2
      rm -f "$output" /tmp/service.gitlink-gc-candidate.test.ts
      exit 1
    fi
    if [[ "$test_name" == "$delete_test" ]]; then
      if ! grep -Fq 'nested git repositories cannot be snapshotted losslessly' "$output" || \
        ! grep -Fq "code: 'nested-repository'" "$output"; then
        cat "$output"
        echo "baseline failed outside the nested-repository preservation gap" >&2
        rm -f "$output" /tmp/service.gitlink-gc-candidate.test.ts
        exit 1
      fi
    elif ! grep -Fq 'to contain' "$output"; then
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
  pnpm test "$test_file" --maxWorkers=1 -t "$delete_test|$ignored_test"
else
  echo "unexpected PROOF_SIDE: $side" >&2
  exit 1
fi
