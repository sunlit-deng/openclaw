#!/usr/bin/env bash
set -euo pipefail
command -v rg >/dev/null

side=${PROOF_SIDE:?PROOF_SIDE must be base or candidate}
input_head=$(node -p 'require("/inputs.json").head')
input_base=$(node -p 'require("/inputs.json").base')
previous_head=7918ea5e1128a700c2d42b8b4559155e37d6f012
test_file=src/gateway/board-http.test.ts
existing_test_name='uses the stored widget digest for conditional responses|explains accepted encodings when refusing a widget request|does not cache compressed Incognito widget HTML|keeps the byte count for a cold large identity HEAD response'
warm_index_test_name='keeps four widget encodes from evicting a warm Control UI index'
cold_head_test_name='reports the encoded length for repeated cold large (gzip|br) HEAD requests without caching the body'

if [[ "$side" == base ]]; then
  test "$(git rev-parse HEAD)" = "$input_base"
  git fetch -q --no-tags --depth=1 origin refs/pull/211311/head
  test "$(git rev-parse FETCH_HEAD)" = "$previous_head"
  git switch -q --detach "$previous_head"
  pnpm install --frozen-lockfile --store-dir /work/store
  git fetch -q --no-tags --depth=1 https://github.com/sunlit-deng/openclaw.git "refs/heads/auto-pr-validation-source/$input_head"
  git show "FETCH_HEAD:$test_file" > /tmp/board-http-candidate.test.ts
elif [[ "$side" == candidate ]]; then
  test "$(git rev-parse HEAD)" = "$input_head"
else
  echo "unexpected PROOF_SIDE: $side" >&2
  exit 1
fi

original_test=$(mktemp)
cp "$test_file" "$original_test"
cleanup() {
  cp "$original_test" "$test_file"
  rm -f "$original_test" /tmp/board-http-candidate.test.ts
}
trap cleanup EXIT

if [[ "$side" == base ]]; then
  cp /tmp/board-http-candidate.test.ts "$test_file"
  for encoding in gzip br; do
    negative_log=$(mktemp)
    test_name="reports the encoded length for repeated cold large $encoding HEAD requests without caching the body"
    if pnpm test "$test_file" --maxWorkers=1 -t "$test_name" >"$negative_log" 2>&1; then
      cat "$negative_log"
      echo "base unexpectedly reported a cold $encoding HEAD length" >&2
      exit 1
    fi
    if ! grep -Fq "$test_name" "$negative_log" || ! grep -Fq "expected undefined to be defined" "$negative_log"; then
      cat "$negative_log"
      echo "base failed for an unexpected reason in the $encoding HEAD negative control" >&2
      exit 1
    fi
    rm -f "$negative_log"
    echo "base negative control: cold $encoding HEAD omitted Content-Length"
  done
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
  echo "base negative control: uncapped index cache measured its body"
  pnpm test "$test_file" --maxWorkers=1 -t "$existing_test_name"
else
  pnpm test "$test_file" --maxWorkers=1 -t "$existing_test_name|$warm_index_test_name|$cold_head_test_name"
fi

EXPECT_BOARD_COMPRESSION=1 pnpm exec tsx src/gateway/proof-board-http.mts
if [[ "$side" == candidate ]]; then
  pnpm format:check --no-error-on-unmatched-pattern -- src/gateway/board-http.test.ts src/gateway/board-http.ts src/gateway/control-ui-static.ts src/gateway/proof-board-http.mts
  node scripts/run-oxlint.mjs --tsconfig config/tsconfig/oxlint.core.json src/gateway/board-http.test.ts src/gateway/board-http.ts src/gateway/control-ui-static.ts src/gateway/proof-board-http.mts
  pnpm tsgo:core
fi
