#!/usr/bin/env bash
set -euo pipefail

side="${PROOF_SIDE:-}"
base_sha="1a6a45c2236ff57fbb93f744c072cb3bc0d64b08"
candidate_sha="6ff6391fcc74574b48ee431b6fbf27b705c45797"
case "$side" in
  base) expected_sha="$base_sha" ;;
  candidate) expected_sha="$candidate_sha" ;;
  *) echo "PROOF_SIDE must be base or candidate" >&2; exit 2 ;;
esac

revision="$(git rev-parse HEAD)"
if [[ "$revision" != "$expected_sha" ]]; then
  echo "expected $side revision $expected_sha, got $revision" >&2
  exit 1
fi

work="$(mktemp -d "${TMPDIR:-/tmp}/openclaw-status-proof.XXXXXX")"
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/home" "$work/prefix" "$work/pack"

export HOME="$work/home"
export OPENCLAW_PROFILE="pr-225361-proof"
export OPENCLAW_CONFIG_PATH="$work/home/openclaw.json"
export npm_config_prefix="$work/prefix"
export PATH="$work/prefix/bin:$PATH"
export CI=true

# A credential-free channel entry prevents the fresh-profile fast path from
# skipping the update scan in `openclaw status`.
printf '%s\n' '{"channels":{"telegram":{"enabled":true,"allowFrom":[]}}}' > "$OPENCLAW_CONFIG_PATH"

printf 'side=%s\nrevision=%s\nnode=%s\nnpm=%s\nprofile=%s\n' \
  "$side" "$revision" "$(node --version)" "$(npm --version)" "$OPENCLAW_PROFILE"

if ! node scripts/package-openclaw-for-docker.mjs \
  --allow-unreleased-changelog \
  --output-dir "$work/pack" >"$work/pack.log" 2>&1; then
  tail -n 40 "$work/pack.log" >&2
  exit 1
fi
package_tarball="$(find "$work/pack" -maxdepth 1 -type f -name 'openclaw-*.tgz' -print -quit)"
if [[ -z "$package_tarball" ]]; then
  echo "npm pack did not produce the OpenClaw package tarball" >&2
  exit 1
fi

if ! npm install --global --prefix "$work/prefix" --allow-scripts=openclaw "$package_tarball" >"$work/install.log" 2>&1; then
  tail -n 40 "$work/install.log" >&2
  exit 1
fi
package_root="$(npm root --global --prefix "$work/prefix")/openclaw"
package_version="$(node -p "require('$package_root/package.json').version")"
if [[ -e "$package_root/package-lock.json" ]]; then
  echo "the installed published-style package unexpectedly contains package-lock.json" >&2
  exit 1
fi
printf 'install=global npm package@%s\npackage-lock=absent\n' "$package_version"

# Keep the source checkout from influencing installation-root detection.
cd "$work/home"

run_status() {
  local label="$1"
  shift
  local output_file="$work/$label.log"
  local update_row

  printf '$ %s\n' "$*"
  if ! "$@" >"$output_file" 2>&1; then
    tail -n 40 "$output_file" >&2
    exit 1
  fi
  update_row="$(grep -F 'Update' "$output_file" | tail -n 1 || true)"
  if [[ -z "$update_row" ]]; then
    echo "$label did not print an Update row" >&2
    tail -n 40 "$output_file" >&2
    exit 1
  fi
  printf '%s\n' "$update_row"
  if [[ "$update_row" != *"npm"* ]]; then
    echo "$label did not identify the installed npm package" >&2
    exit 1
  fi

  if [[ "$side" == base && "$update_row" != *"deps unknown"* ]]; then
    echo "$label did not reproduce the base warning" >&2
    exit 1
  fi
  if [[ "$side" == candidate && "$update_row" == *"deps unknown"* ]]; then
    echo "$label still prints the non-actionable dependency warning" >&2
    exit 1
  fi
}

run_status status openclaw status
run_status update-status openclaw update status
