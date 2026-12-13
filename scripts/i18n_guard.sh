#!/usr/bin/env bash
# i18n regression guard for LiveWallpaper.
#
# Escape hatch: append `// i18n:ignore` on the same line for deliberate non-user-facing literals.

set -euo pipefail

if [[ -n "${I18N_GUARD_SCOPE:-}" && "$I18N_GUARD_SCOPE" != all ]]; then
  echo "[i18n] I18N_GUARD_SCOPE=$I18N_GUARD_SCOPE is not supported; the guard always scans the whole app." >&2
  exit 64
fi

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SOURCES=("$ROOT/LiveWallpaper" "$ROOT/Packages/LiveWallpaperCore/Sources" "$ROOT/Packages/LiveWallpaperProWPE/Sources")
RG="${RG:-rg}"
fail=0

if ! command -v "$RG" >/dev/null 2>&1; then
  echo "[i18n] ripgrep is required. Install it with: brew install ripgrep" >&2
  exit 127
fi

listing="$("$RG" --files "${SOURCES[@]}" -g '*.swift')"
swift_files=()
while IFS= read -r line; do
  [[ -n "$line" ]] && swift_files+=("$line")
done <<<"$listing"

if [[ "${#swift_files[@]}" -eq 0 ]]; then
  echo "[i18n] No Swift sources found under ${SOURCES[*]}." >&2
  exit 1
fi

report_matches() {
  local flags="$1" title="$2" pattern="$3" matches status=0

  matches="$("$RG" "$flags" --pcre2 "$pattern" "${swift_files[@]}")" || status=$?
  if [[ "$status" -gt 1 ]]; then
    echo "[i18n] ripgrep failed (exit $status) checking: $title" >&2
    exit "$status"
  fi
  matches="$(grep -v 'i18n:ignore' <<<"$matches" || true)"
  if [[ -n "$matches" ]]; then
    printf '\n[i18n] %s\n%s\n' "$title" "$matches"
    fail=1
  fi
}

report_matches -n \
  'Use Text("...") instead of literal SwiftUI accessibility/help strings.' \
  '^\s*\.(accessibilityLabel|accessibilityHint|accessibilityValue|help)\(\s*"[^"]+'

report_matches -n \
  'Wrap ternary accessibility/help branches in Text() so both arms are localizable.' \
  '^\s*\.(accessibilityLabel|accessibilityHint|accessibilityValue|help)\(\s*(?!Text\()[^()]*\?\s*"[^"]+"\s*:\s*"'

report_matches -n \
  'Do not render enum rawValue/description/label directly; expose a LocalizedStringKey/Text/String(localized:) display API.' \
  '^\s*(Text|Label)\(\s*(?!verbatim:)[^\n]*(\.(rawValue|description|label)\b)'

report_matches -n \
  'Do not interpolate enum rawValue/description/label into accessibility/help copy.' \
  '^\s*\.(accessibilityLabel|accessibilityHint|accessibilityValue|help)\([^\n]*(\.(rawValue|description|label)\b)'

report_matches -n \
  'Use L10n.Panel instead of literal NSOpenPanel prompt/message/title strings.' \
  '^\s*panel\.(prompt|message|title)\s*=\s*"[^"]+'

report_matches -n \
  'Use L10n.Window instead of literal NSWindow title strings.' \
  '^\s*window\.title\s*=\s*"[^"]+'

report_matches -n \
  'Use String(localized:) for AppKit NSMenuItem/NSAlert titles.' \
  '^\s*(NSMenuItem|NSAlert)\([^)]*title:\s*"[^"]+'

report_matches -nU \
  'Use String(localized:defaultValue:comment:) inside LocalizedError.errorDescription / recoverySuggestion.' \
  '(?s)var\s+(errorDescription|recoverySuggestion)\s*:\s*String\??\s*\{(?:(?!\n    \}).)*\breturn\s+"[^"]+'

if [[ "$fail" -ne 0 ]]; then
  cat >&2 <<'EOF'

[i18n] Hard-coded user-facing strings were found.
[i18n] Replace them with Text(...) wrappers, L10n.* constants, or String(localized:defaultValue:comment:).
[i18n] For deliberate non-user-facing literals (Logger output, NotificationName, UserDefaults keys, etc.), add // i18n:ignore on the same line.

Key buckets:
  panel.prompt.* / panel.message.*
  window.title.*
  error.app.* / error.scene.* / error.render.* / error.texture.*

Use snake_case key segments and explicit keys to avoid collisions with natural-language SwiftUI keys.
EOF
  exit 1
fi
