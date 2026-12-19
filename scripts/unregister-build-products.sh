#!/bin/bash
set -uo pipefail
LSREGISTER="${LSREGISTER:-/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister}"
for dd in "$@"; do
  {
    rec=$dd/Build/Intermediates.noindex/XCBuildData/registered-launchservices.txt
    [ -f "$rec" ] && cat "$rec" && echo
    [ -d "$dd/Build/Products" ] && /usr/bin/find "$dd/Build/Products" \( -name '*.app' -o -name '*.appex' \) -type d
  } | sort -u | while IFS= read -r bundle; do
    [ -n "$bundle" ] && "$LSREGISTER" -u "$bundle" >/dev/null 2>&1
  done
done
exit 0
