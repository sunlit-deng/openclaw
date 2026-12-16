#!/usr/bin/env bash
set -euo pipefail
command -v rg >/dev/null

side=${PROOF_SIDE:?PROOF_SIDE must be base or candidate}
input_head=$(node -p 'require("/inputs.json").head')
input_base=$(node -p 'require("/inputs.json").base')
test_file=src/gateway/board-http.test.ts
warm_index_test_name='keeps four widget encodes from evicting a warm Control UI index'
proof_file=src/gateway/proof-board-http.mts
if [[ "$side" == base ]]; then
  test "$(git rev-parse HEAD)" = "$input_base"
  echo "[proof] base: fetching candidate proof"
  git fetch -q --no-tags --depth=1 https://github.com/sunlit-deng/openclaw.git \
    "refs/heads/auto-pr-validation-source/$input_head"
  git show "FETCH_HEAD:$proof_file" > /tmp/proof-board-http-candidate.mts
  echo "[proof] base: installing dependencies"
  pnpm install --frozen-lockfile --store-dir /work/store
  echo "[proof] base: installing candidate proof"
  cp /tmp/proof-board-http-candidate.mts "$proof_file"
  echo "[proof] base: candidate proof installed"
elif [[ "$side" == candidate ]]; then
  test "$(git rev-parse HEAD)" = "$input_head"
else
  echo "unexpected PROOF_SIDE: $side" >&2
  exit 1
fi

if [[ "$side" == base ]]; then
  proof_log=$(mktemp)
  echo "[proof] base: running expected-failure control"
  if EXPECT_BOARD_COMPRESSION=1 pnpm exec tsx "$proof_file" >"$proof_log" 2>&1; then
    proof_status=0
  else
    proof_status=$?
  fi
  echo "[proof] base: control exit status $proof_status"
  if [[ "$proof_status" -eq 0 ]] || \
    ! grep -Fq "Expected values to be strictly equal" "$proof_log" || \
    ! grep -Fq "undefined" "$proof_log" || \
    ! grep -Fq "'gzip'" "$proof_log"; then
    cat "$proof_log"
    echo "base HTTP proof failed outside the missing-compression behavior" >&2
    rm -f "$proof_log"
    exit 1
  fi
  echo "expected baseline HTTP proof failure confirmed: main returns identity for a gzip request"
  rm -f "$proof_log"
else
  echo "[proof] candidate: running focused board HTTP test"
  pnpm test "$test_file" --maxWorkers=1 -t "$warm_index_test_name"
fi

if [[ "$side" == candidate ]]; then
  echo "[proof] candidate: running live compression proof"
  EXPECT_BOARD_COMPRESSION=1 pnpm exec tsx "$proof_file"
  echo "[proof] candidate: live compression proof passed"
  pnpm format:check --no-error-on-unmatched-pattern -- src/gateway/board-http.test.ts src/gateway/board-http.ts src/gateway/control-ui-static.ts src/gateway/proof-board-http.mts
  node scripts/run-oxlint.mjs --tsconfig config/tsconfig/oxlint.core.json src/gateway/board-http.test.ts src/gateway/board-http.ts src/gateway/control-ui-static.ts src/gateway/proof-board-http.mts
  pnpm tsgo:core
  echo "[proof] candidate: focused formatting, lint and types passed"
fi
