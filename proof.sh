#!/usr/bin/env bash
set -euo pipefail
case "$PROOF_SIDE" in
  base)
    # This diagnostic confirms the original baseline does not contain the candidate's regression driver.
    test ! -e src/gateway/worker-environments/repro-cooldown-probe.mjs
    printf '%s\n' 'base: candidate regression driver absent; no behavior claim'
    ;;
  candidate)
    node src/gateway/worker-environments/repro-cooldown-probe.mjs
    ;;
  *) exit 2 ;;
esac
