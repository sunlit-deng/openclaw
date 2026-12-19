#!/usr/bin/env bash
set -euo pipefail

test -z "${GH_TOKEN:-}${GITHUB_TOKEN:-}${SSH_AUTH_SOCK:-}"
test "${PROOF_SIDE:-}" = "base" || test "${PROOF_SIDE:-}" = "candidate"

head="$(node -p 'require("/inputs.json").head')"
base="$(node -p 'require("/inputs.json").base')"
test_file="ui/src/e2e/custodian-phone-header.e2e.test.ts"
current="$(git rev-parse HEAD)"

if [[ "$PROOF_SIDE" == "base" ]]; then
  test "$current" = "$base"
  source_ref="refs/heads/auto-pr-validation-source/$head"
  git fetch -q --no-tags --depth=1 --filter=blob:none \
    https://github.com/sunlit-deng/openclaw.git "$source_ref"
  fetched="$(git rev-parse FETCH_HEAD)"
  test "$fetched" = "$head"
  git show "$fetched:$test_file" > "$test_file"
else
  test "$current" = "$head"
fi

export OPENCLAW_UI_PROOF_SCREENSHOT_DIR=/work
node scripts/run-vitest.mjs run \
  --config test/vitest/vitest.ui-e2e.config.ts \
  --configLoader runner \
  "$test_file" \
  -t "aligns onboarding choice text" \
  --maxWorkers=1

stage=before
if [[ "$PROOF_SIDE" == "candidate" ]]; then
  stage=after
fi
for kind in clean annotated; do
  image="/work/option-card-rtl-${stage}-${kind}.png"
  test -s "$image"
  printf 'CAPTURE:%s:%s:' "$PROOF_SIDE" "$kind"
  base64 -w 0 "$image"
  printf '\n'
done
