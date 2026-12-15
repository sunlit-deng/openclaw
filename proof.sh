#!/usr/bin/env bash
set -euo pipefail
command -v rg >/dev/null

side=${PROOF_SIDE:?PROOF_SIDE must be base or candidate}
input_head=$(node -p 'require("/inputs.json").head')
input_base=$(node -p 'require("/inputs.json").base')
previous_head=7918ea5e1128a700c2d42b8b4559155e37d6f012
test_file=src/gateway/board-http.test.ts
warm_index_test_name='keeps four widget encodes from evicting a warm Control UI index'
proof_file=src/gateway/proof-board-http.mts

if [[ "$side" == base ]]; then
  test "$(git rev-parse HEAD)" = "$input_base"
  git fetch -q --no-tags --depth=1 https://github.com/sunlit-deng/openclaw.git "refs/heads/auto-pr-validation-source/$input_head"
  git show "FETCH_HEAD:$test_file" > /tmp/board-http-candidate.test.ts
  git show "FETCH_HEAD:$proof_file" > /tmp/proof-board-http-candidate.mts
  pnpm install --frozen-lockfile --store-dir /work/store
  cp /tmp/board-http-candidate.test.ts "$test_file"
  cp /tmp/proof-board-http-candidate.mts "$proof_file"
elif [[ "$side" == candidate ]]; then
  test "$(git rev-parse HEAD)" = "$input_head"
else
  echo "unexpected PROOF_SIDE: $side" >&2
  exit 1
fi

original_test=$(mktemp)
original_proof=$(mktemp)
cp "$test_file" "$original_test"
if [[ "$side" == base ]]; then
  cp "$proof_file" "$original_proof" 2>/dev/null || :
fi
cleanup() {
  cp "$original_test" "$test_file"
  if [[ "$side" == base ]]; then
    if [[ -s "$original_proof" ]]; then
      cp "$original_proof" "$proof_file"
    else
      rm -f "$proof_file"
    fi
  fi
  rm -f "$original_test" "$original_proof" /tmp/board-http-candidate.test.ts /tmp/proof-board-http-candidate.mts
}
trap cleanup EXIT

if [[ "$side" == base ]]; then
  warm_log=$(mktemp)
  if pnpm test "$test_file" --maxWorkers=1 -t "$warm_index_test_name" >"$warm_log" 2>&1; then
    cat "$warm_log"
    echo "base unexpectedly skipped byte sizing for the uncapped Control UI index" >&2
    exit 1
  fi
  if ! grep -Fq "$warm_index_test_name" "$warm_log" || ! grep -Fq "byteLength" "$warm_log" || ! grep -Fq "stable Control UI index" "$warm_log"; then
    cat "$warm_log"
    echo "base failed for an unexpected reason in the uncapped index cache negative control" >&2
    exit 1
  fi
  rm -f "$warm_log"
  echo "expected baseline failure confirmed: $warm_index_test_name"
  proof_log=$(mktemp)
  set +e
  EXPECT_BOARD_COMPRESSION=1 pnpm exec tsx "$proof_file" >"$proof_log" 2>&1
  proof_status=$?
  set -e
  if [[ "$proof_status" -eq 0 ]] || ! grep -Fq "Expected values to be strictly equal" "$proof_log" || ! grep -Fq "gzip" "$proof_log"; then
    cat "$proof_log"
    echo "base HTTP proof failed for an unexpected reason" >&2
    rm -f "$proof_log"
    exit 1
  fi
  echo "expected baseline HTTP proof failure confirmed: main returns identity for a gzip request"
  rm -f "$proof_log"
else
  pnpm test "$test_file" --maxWorkers=1 -t "$warm_index_test_name"
fi

EXPECT_BOARD_COMPRESSION=1 pnpm exec tsx src/gateway/proof-board-http.mts
if [[ "$side" == candidate ]]; then
  pnpm format:check --no-error-on-unmatched-pattern -- src/gateway/board-http.test.ts src/gateway/board-http.ts src/gateway/control-ui-static.ts src/gateway/proof-board-http.mts
  node scripts/run-oxlint.mjs --tsconfig config/tsconfig/oxlint.core.json src/gateway/board-http.test.ts src/gateway/board-http.ts src/gateway/control-ui-static.ts src/gateway/proof-board-http.mts
  pnpm tsgo:core
fi
