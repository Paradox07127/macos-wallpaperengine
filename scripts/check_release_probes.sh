#!/usr/bin/env bash
# Fails when a Release app carries DEBUG-only tooling: the QA control plane, UI Atlas markers or test-only XPC calls.
set -euo pipefail

APP="${1:?usage: scripts/check_release_probes.sh <app bundle>}"
NEEDLES=(LoomscreenQAControlPlane loomscreen-qa.sock LOOMSCREEN_ATLAS probeEnvironment)

inspected=0
failed=0
while IFS= read -r -d '' file; do
  [[ "$(file -b "$file")" == *Mach-O* ]] || continue
  inspected=$((inspected + 1))
  contents="$(strings -a - "$file")"
  for needle in "${NEEDLES[@]}"; do
    if grep -Fq -- "$needle" <<<"$contents"; then
      echo "ERROR: DEBUG-only tooling in Release: ${file#"$APP"/} contains $needle" >&2
      failed=1
    fi
  done
done < <(find "$APP" -type f -print0)

if [[ "$inspected" == 0 ]]; then
  echo "ERROR: no Mach-O file found in $APP" >&2
  exit 1
fi
[[ "$failed" == 0 ]] || exit 1
echo "Release probe check passed: $inspected Mach-O files in $(basename "$APP")"
