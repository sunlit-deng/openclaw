#!/usr/bin/env bash
set -euo pipefail

side=${PROOF_SIDE:?PROOF_SIDE must be base or candidate}
input_head=$(node -p 'require("/inputs.json").head')
input_base=$(node -p 'require("/inputs.json").base')
previous_head=b138dedffe4a03ce319ce2bab7e1281ba7ceb3d1
test_file=src/gateway/board-http.test.ts
test_name='keeps four widget encodes from evicting a warm Control UI index|uses the stored widget digest for conditional responses|explains accepted encodings when refusing a widget request|does not cache compressed Incognito widget HTML|does not recompress large cold compressed HEAD responses'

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

python3 - "$test_file" "$side" <<'PYTEST'
from pathlib import Path
import sys

path = Path(sys.argv[1])
side = sys.argv[2]
source = path.read_text()

if side == 'base':
    digest_start = source.index('it("uses the stored widget digest for conditional responses"')
    encoding_start = source.index('it("explains accepted encodings when refusing a widget request"')
    incognito_start = source.index('it("does not cache compressed Incognito widget HTML"')
    head_start = source.index('it("does not recompress large cold compressed HEAD responses"')
    next_test = source.index('it("fences direct-listener replay', head_start)

    digest = source[digest_start:encoding_start]
    if digest.count('expect(hash).not.toHaveBeenCalled();') != 1:
        raise SystemExit('expected one conditional digest assertion on the candidate test')
    source = source[:digest_start] + digest.replace(
        'expect(hash).not.toHaveBeenCalled();', 'expect(hash).toHaveBeenCalledTimes(1);'
    ) + source[encoding_start:]

    encoding_start = source.index('it("explains accepted encodings when refusing a widget request"')
    incognito_start = source.index('it("does not cache compressed Incognito widget HTML"')
    encoding = source[encoding_start:incognito_start]
    expected = '"Not Acceptable. Supported encodings are gzip, Brotli (br), and identity."'
    if encoding.count(expected) != 1:
        raise SystemExit('expected one detailed 406 message assertion on the candidate test')
    source = source[:encoding_start] + encoding.replace(expected, '"Not Acceptable"') + source[incognito_start:]

    incognito_start = source.index('it("does not cache compressed Incognito widget HTML"')
    head_start = source.index('it("does not recompress large cold compressed HEAD responses"')
    incognito = source[incognito_start:head_start]
    if incognito.count('initialCalls + 2') != 1:
        raise SystemExit('expected one Incognito cache assertion on the candidate test')
    source = source[:incognito_start] + incognito.replace('initialCalls + 2', 'initialCalls + 1') + source[head_start:]

    head_start = source.index('it("does not recompress large cold compressed HEAD responses"')
    next_test = source.index('it("fences direct-listener replay', head_start)
    head = source[head_start:next_test]
    if head.count('response.headers["content-length"]).toBeUndefined()') != 1 or head.count('initialCalls);') != 1:
        raise SystemExit('expected cold HEAD assertions on the candidate test')
    head = head.replace('response.headers["content-length"]).toBeUndefined()', 'response.headers["content-length"]).toBeDefined()')
    head = head.replace('initialCalls);', 'initialCalls + 2);')
    source = source[:head_start] + head + source[next_test:]

path.write_text(source)
PYTEST

pnpm test "$test_file" --maxWorkers=1 -t "$test_name"
if [[ "$side" == base ]]; then
  EXPECT_BOARD_COMPRESSION=1 pnpm exec tsx src/gateway/proof-board-http.mts
else
  EXPECT_BOARD_COMPRESSION=1 pnpm exec tsx src/gateway/proof-board-http.mts
  pnpm format:check --no-error-on-unmatched-pattern -- src/gateway/board-http.test.ts src/gateway/board-http.ts src/gateway/control-ui-static.ts src/gateway/proof-board-http.mts
  node scripts/run-oxlint.mjs --tsconfig config/tsconfig/oxlint.core.json src/gateway/board-http.test.ts src/gateway/board-http.ts src/gateway/control-ui-static.ts src/gateway/proof-board-http.mts
  pnpm tsgo:core
fi
