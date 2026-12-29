#!/usr/bin/env bash
set -euo pipefail

side="${PROOF_SIDE:-}"
sha="$(git rev-parse HEAD)"
uid="$(id -u)"
test -n "$(getent passwd "$uid")"
test "$(stat -c '%u' /work)" = "$uid"

case "$side" in
  base)
    test "$sha" = "50d80c531a8f5110cf62d83738d69d4ff57c4537"
    pnpm test src/update/target-package.test.ts --maxWorkers=1
    ;;
  candidate)
    test "$sha" = "53d0f62f7d401b59ac3754f07ca1e7ec69fc6a5b"
    base="$(node -p 'require("/inputs.json").base')"
    git diff --quiet "$base" HEAD -- scripts/pr-lib/materialize-dependencies.mjs
    pnpm test src/update/cli.system-service.test.ts --maxWorkers=1
    ;;
  *)
    echo "PROOF_SIDE must be base or candidate" >&2
    exit 2
    ;;
esac

printf 'proof side=%s sha=%s focused assertions passed\n' "$side" "$sha"
