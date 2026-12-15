#!/usr/bin/env bash
set -euo pipefail

side=${PROOF_SIDE:?PROOF_SIDE must be base or candidate}
input_head=$(node -p 'require("/inputs.json").head')
input_base=$(node -p 'require("/inputs.json").base')
previous_head=7426827cd57baf24c83c9769f880343c917e58ff
test_file=src/agents/worktrees/service.gitlink-gc.test.ts
test_name='preserves a staged gitlink update when removing an empty checkout'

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
  output=$(mktemp)
  set +e
  pnpm test "$test_file" --maxWorkers=1 -t "$test_name" >"$output" 2>&1
  status=$?
  set -e
  if [[ "$status" -eq 0 ]]; then
    cat "$output"
    echo "expected the previous PR head to lose the staged gitlink update" >&2
    rm -f "$output" /tmp/service.gitlink-gc-candidate.test.ts
    exit 1
  fi
  if ! rg -q 'preserves a staged gitlink update when removing an empty checkout' "$output" || \
    ! rg -q 'expected.*to contain' "$output"; then
    cat "$output"
    echo "baseline failed for a reason other than losing the staged gitlink OID" >&2
    rm -f "$output" /tmp/service.gitlink-gc-candidate.test.ts
    exit 1
  fi
  echo "expected baseline failure confirmed: restore omitted the staged gitlink OID"
  rm -f "$output" /tmp/service.gitlink-gc-candidate.test.ts
elif [[ "$side" == candidate ]]; then
  test "$(git rev-parse HEAD)" = "$input_head"
else
  echo "unexpected PROOF_SIDE: $side" >&2
  exit 1
fi
