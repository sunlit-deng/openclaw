#!/usr/bin/env bash
set -euo pipefail

base=ea03f83fd1412087712c4e53244b923d4e70b0f8
head=47386b6b8a3deb98a692788be6a983092451fc79
test_file=src/update/check-release.test.ts
case "${PROOF_SIDE:?}" in
  base) target=$base ;;
  candidate) target=$head ;;
  *) exit 2 ;;
esac

test -z "${GH_TOKEN:-}${GITHUB_TOKEN:-}${SSH_AUTH_SOCK:-}"
test ! -e /var/run/docker.sock
mkdir -p "$HOME" /work/repo /work/bin
git -C /work/repo init -q
cd /work/repo
git remote add origin https://github.com/sunlit-deng/openclaw.git
git fetch -q --no-tags --depth=2 --filter=blob:none origin "$head"
test "$(git rev-parse FETCH_HEAD)" = "$head"
test "$(git rev-parse FETCH_HEAD^)" = "$base"
git switch --quiet --detach "$target"
test "$(git rev-parse HEAD)" = "$target"
printf 'Validating %s %s against base %s\n' "$PROOF_SIDE" "$target" "$base"
export PATH=/work/bin:$PATH
corepack enable --install-directory /work/bin
pnpm install --frozen-lockfile --store-dir /work/store
if [[ "$PROOF_SIDE" == candidate ]]; then
  pnpm test "$test_file" --maxWorkers=1
fi

run_case() (
  local name=$1 fixture=$2 expected=$3 dir
  dir="$(mktemp -d /work/fixture.XXXXXX)"
  export OPENCLAW_STATE_DIR="$dir/state"
  export OPENCLAW_HOME="$dir/home"
  export HOME="$dir/home"
  export USERPROFILE="$dir/home"
  export OPENCLAW_CONFIG_PATH="$dir/state/openclaw.json"
  mkdir -p "$OPENCLAW_STATE_DIR" "$HOME"
  printf '%s\n' "$fixture" > "$OPENCLAW_CONFIG_PATH"
  cp "$OPENCLAW_CONFIG_PATH" "$dir/expected.json"

  local code=0
  pnpm openclaw update check-release --json > "$dir/result.json" 2> "$dir/stderr" || code=$?
  cmp "$OPENCLAW_CONFIG_PATH" "$dir/expected.json"
  node - "$name" "$expected" "$code" "$dir/result.json" <<'NODE'
const fs = require("node:fs");
const [name, expected, code, file] = process.argv.slice(2);
const result = JSON.parse(fs.readFileSync(file, "utf8"));
const accepted = expected === "accept";
const reason = String(result.reason ?? "");
if (result.ok !== accepted || Number(code) !== (accepted ? 0 : 1)
    || (!accepted && !reason.includes(expected))) {
  const category = reason.startsWith("config-invalid:") ? "config-invalid"
    : reason.includes("bundled packages") ? "bundled-package-admission" : "other";
  throw new Error(`Unexpected CLI outcome for ${name}: exit=${code}, ok=${result.ok}, category=${category}`);
}
console.log(JSON.stringify({ case: name, exitCode: Number(code), ok: result.ok, configUnchanged: true }));
NODE
)

legacy='{"agents":{"defaults":{"heartbeat":{"every":"4h"},"compaction":{"memoryFlush":{"enabled":true,"model":"example/model"}}},"entries":{"main":{"heartbeat":{"every":"4h"}}}}}'
invalid='{"agents":{"defaults":{"notARealSetting":true}}}'
if [[ "$PROOF_SIDE" == base ]]; then
  run_case base-legacy "$legacy" config-invalid
else
  run_case candidate-legacy "$legacy" accept
  run_case candidate-invalid-control "$invalid" notARealSetting
fi
