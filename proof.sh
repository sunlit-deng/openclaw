#!/usr/bin/env bash
set -euo pipefail

side=${PROOF_SIDE:?PROOF_SIDE must be base or candidate}
candidate_head=$(node -p 'require("/inputs.json").head')
validation_base=$(node -p 'require("/inputs.json").base')
test_file=src/agents/worktrees/service.gitlink-gc.test.ts
test_name='preserves deinitialized submodule history before removing an empty checkout'
temp_dir=$(mktemp -d)
backup="$temp_dir/base-test.ts"
output="$temp_dir/test-output.log"
cp "$test_file" "$backup"
cleanup() {
  cp "$backup" "$test_file"
  rm -rf -- "$temp_dir"
}
trap cleanup EXIT

case "$side" in
  base)
    test "$(git rev-parse HEAD)" = "$validation_base"
    git fetch -q --no-tags --depth=1 https://github.com/sunlit-deng/openclaw.git \
      "refs/heads/auto-pr-validation-source/$candidate_head"
    git show "FETCH_HEAD:$test_file" > "$temp_dir/candidate-test.ts"
    cp "$temp_dir/candidate-test.ts" "$test_file"
    set +e
    pnpm test "$test_file" --maxWorkers=1 -t "$test_name" > "$output" 2>&1
    status=$?
    set -e
    if [[ "$status" -eq 0 ]]; then
      cat "$output"
      echo "expected the base revision to remove retained submodule history" >&2
      exit 1
    fi
    for marker in "$test_name" removalResult retainedPrivateHead removed null; do
      if ! rg -Fq "$marker" "$output"; then
        cat "$output"
        echo "base proof failed outside the expected private-history loss: $marker" >&2
        exit 1
      fi
    done
    echo "base control confirmed deinitialized submodule history is removed"
    ;;
  candidate)
    test "$(git rev-parse HEAD)" = "$candidate_head"
    pnpm test "$test_file" --maxWorkers=1 -t "$test_name"
    echo "candidate preserved the deinitialized submodule history and deferred GC"
    ;;
  *)
    echo "unexpected PROOF_SIDE: $side" >&2
    exit 1
    ;;
esac
