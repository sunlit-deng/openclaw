#!/usr/bin/env bash
set -euo pipefail

test_path="src/cli/update-cli/status.test.ts"
test_name="shows one Active release row for the selected npm package release"
candidate_sha="$(node -e 'process.stdout.write(JSON.parse(require("node:fs").readFileSync("/inputs.json", "utf8")).head)')"
result_file="$(node -e 'process.stdout.write(require("node:os").tmpdir())')/openclaw-226064-${PROOF_SIDE}.txt"
test_log="$(node -e 'process.stdout.write(require("node:os").tmpdir())')/openclaw-226064-test.log"

case "$PROOF_SIDE" in
  base)
    git remote add candidate https://github.com/sunlit-deng/openclaw.git
    git fetch -q --no-tags --depth=1 candidate "refs/heads/auto-pr-validation-source/${candidate_sha}"
    test "$(git rev-parse FETCH_HEAD)" = "$candidate_sha"
    git show "${candidate_sha}:${test_path}" > "${test_path}.candidate"
    sed 's/expectOutput("Resident launcher", "resident launcher (selected)", VERSION);/expectOutput("Active release", "resident launcher (selected)", VERSION);/' \
      "${test_path}.candidate" > "$test_path"
    rm -f "$result_file" "$test_log"
    set +e
    pnpm test "$test_path" --maxWorkers=1 -t "$test_name" >"$test_log" 2>&1
    test_status=$?
    set -e
    active_rows="$(cat "$result_file")"
    git checkout -- "$test_path"
    rm -f "${test_path}.candidate" "$test_log" "$result_file"
    if [[ "$test_status" -eq 0 || "$active_rows" != "2" ]]; then
      echo "Base proof did not confirm the duplicate Active release rows."
      exit 1
    fi
    printf 'PROOF_SIDE=base active_release_rows=%s expected=2\n' "$active_rows"
    ;;
  candidate)
    active_rows="$(cat "$result_file")"
    if [[ "$active_rows" != "1" ]]; then
      echo "Candidate proof did not produce exactly one Active release row."
      exit 1
    fi
    printf 'PROOF_SIDE=candidate active_release_rows=%s expected=1\n' "$active_rows"
    ;;
  *)
    echo "Unexpected PROOF_SIDE."
    exit 1
    ;;
esac
