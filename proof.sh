#!/usr/bin/env bash
set -euo pipefail

case "${PROOF_SIDE:-}" in
  base|candidate) ;;
  *) echo "PROOF_SIDE must be base or candidate" >&2; exit 2 ;;
esac

printf 'side=%s sha=%s\n' "$PROOF_SIDE" "$(git rev-parse HEAD)"
pnpm test \
  src/update/cli.system-service.test.ts \
  src/cli/update-cli/update-command-admit.service-account.test.ts \
  src/update/target-package.test.ts \
  src/update/preflight.test.ts \
  --maxWorkers=1
