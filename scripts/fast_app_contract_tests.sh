#!/usr/bin/env bash
# Small daily shard for data safety, trust boundaries and app/session behavior.
set -euo pipefail

# The required shard always uses synthetic fixtures, even in an opted-in shell.
unset LIVEWALLPAPER_EXTERNAL_FIXTURES TEST_RUNNER_LIVEWALLPAPER_EXTERNAL_FIXTURES

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

DERIVED_DATA="${DERIVED_DATA:-${TMPDIR:-$(getconf DARWIN_USER_TEMP_DIR)}/LiveWallpaperFastAppContracts}"
RESULT_BUNDLE="${RESULT_BUNDLE:-${TMPDIR:-$(getconf DARWIN_USER_TEMP_DIR)}/LiveWallpaperFastAppContracts-$$.xcresult}"
DEVELOPER_DIR="${DEVELOPER_DIR:-$(xcode-select -p)}"
export DEVELOPER_DIR

usage() {
  cat <<'EOF'
Usage: scripts/fast_app_contract_tests.sh [--without-building|--pro-only|--list]

Runs the critical data/security/apply/session suites with concise xcresult
reporting. --without-building reuses products in DERIVED_DATA. --pro-only skips
the Lite host, whose LiteHostSmokeTests read runtime grants through
SecTaskCopyValueForEntitlement and so need a real signing certificate; an
ad-hoc host hangs the test runner before it connects.
EOF
}

# The daily shard protects data, trust boundaries and core apply/session behavior.
# Feature-specific import formats, layout, parser, renderer and stress suites stay available via
# app_tests.sh suites/full rather than accumulating in every PR run.
SUITES=(
  AtomicFileStoreTests
  SettingsPersistenceFailureTests
  SettingsManagerParkedConfigurationTests
  DisplayConfigurationControllerTests
  ConfigurationPorterTests
  ScreenSchemePersistenceTests
  EntitlementAuditTests
  HTMLTrustVerdictTests
  LogPrivacySourceAuditTests
  SecurityScopedBookmarkResolverTests
  SteamLibraryPathsTests
  SteamLibrarySymlinkContainmentTests
  SteamWriteOwnershipTests
  DefaultsIsolationTests
  PersistentUserPauseTests
  ScreenManagerCoordinationTests
  ScreenRuntimeOwnershipTests
  ApplyRouterTests
  DeferredApplyCoordinatorTests
  WallpaperAutomationCoordinatorTests
  WallpaperManualSwitchGroupTests
  NetworkIsolationEnforcementTests
  FolderURLSchemeHandlerIsolationTests
  HTMLWallpaperNavigationPolicyTests
  HTMLWallpaperViewSourceIsolationTests
  ConfigurationPorterBookmarkMergeTests
  WorkshopMutationGateTests
  WorkshopDownloadQueueTests
  SteamConnectorClientCancellationTests
  WallpaperVideoPlayerStartupPolicyTests
)

pro_options=(--hosted)
lite_arguments=(lite-smoke)
run_lite=1
case "${1:-}" in
  "") ;;
  --without-building)
    pro_options+=(--without-building)
    lite_arguments+=(--without-building)
    ;;
  --pro-only)
    run_lite=0
    ;;
  --list)
    printf '%s\n' "${SUITES[@]}"
    exit 0
    ;;
  -h|--help)
    usage
    exit 0
    ;;
  *)
    echo "ERROR: unknown argument '$1'" >&2
    exit 64
    ;;
esac

echo "== Daily Pro contracts (${#SUITES[@]} suites) =="
DERIVED_DATA="$DERIVED_DATA" RESULT_BUNDLE="$RESULT_BUNDLE" \
  bash scripts/app_tests.sh suites "${SUITES[@]}" "${pro_options[@]}"

if [[ "$run_lite" == "0" ]]; then
  echo "== Lite host smoke: SKIPPED (--pro-only; needs a signing certificate) =="
  exit 0
fi

echo "== Lite host smoke =="
DERIVED_DATA="${DERIVED_DATA}Lite" RESULT_BUNDLE="${RESULT_BUNDLE%.xcresult}-lite.xcresult" \
  bash scripts/app_tests.sh "${lite_arguments[@]}"
