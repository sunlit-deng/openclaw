#!/usr/bin/env bash
set -euo pipefail

side=${PROOF_SIDE:?PROOF_SIDE must be base or candidate}
input_head=$(node -p 'require("/inputs.json").head')
input_base=$(node -p 'require("/inputs.json").base')
previous_head=3c094591fce6fcc5ba998e69065cbc519114a910
test_file=src/gateway/board-http.test.ts
test_name='keeps four widget encodes from evicting a warm Control UI index'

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
fi

python3 - "$test_file" "$side" <<'PY'
from pathlib import Path
import sys

test_file = Path(sys.argv[1])
side = sys.argv[2]
source = test_file.read_text()
needle = "expect(gzipCalls).toHaveBeenCalledTimes(initialCalls + 5);"
index = source.rfind(needle)
if index < 0:
    raise SystemExit("cache regression assertion was not found")
replacement = (
    'expect(gzipCalls).toHaveBeenCalledTimes(initialCalls + '
    f'{"6" if side == "base" else "5"});'
)
test_file.write_text(source[:index] + replacement + source[index + len(needle):])
PY

pnpm test "$test_file" --maxWorkers=1 -t "$test_name"
if [[ "$side" == base ]]; then
  OPENCLAW_EXPECT_BOARD_COMPRESSION=1 pnpm exec tsx src/gateway/proof-board-http.mts
else
  EXPECT_BOARD_COMPRESSION=1 pnpm exec tsx src/gateway/proof-board-http.mts
fi
