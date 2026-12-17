#!/usr/bin/env bash
# Clean-clone-safe, non-building validation of the public release tooling.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

python3 scripts/xcode_test_runner_self_test.py
bash scripts/check_entitlements.sh --sku pro --source
bash scripts/check_entitlements.sh --sku lite --source
bash scripts/check_entitlements.sh --sku appstore --source
bash scripts/check_entitlements_self_test.sh

full_test_command="$(scripts/app_tests.sh full --dry-run)"
targeted_test_command="$(scripts/app_tests.sh suites ContractProbeSuite --dry-run)"
grep -Fq -- ' test ' <<<"$full_test_command"
if grep -Fq -- '-only-testing:' <<<"$full_test_command"; then
  echo "ERROR: full app-test mode unexpectedly filters the test target." >&2
  exit 1
fi
grep -Fq -- '-only-testing:LiveWallpaperTests/ContractProbeSuite' <<<"$targeted_test_command"
grep -Fq -- '--require-suite ContractProbeSuite' <<<"$targeted_test_command"

python3 scripts/check_third_party_notices.py
python3 scripts/check_quality_exclusions.py --self-test
python3 scripts/check_localization_drift.py --self-test
python3 scripts/check_module_import_boundaries.py --self-test
python3 scripts/check_swiftui_lifecycle_hosts.py --self-test
python3 scripts/check_third_party_notices.py --self-test

# Nested Sparkle helpers must be re-signed (Code Sign on Copy leaves them
# ad-hoc). The outer app must NOT be re-signed from a source entitlements
# plist — that strips the processed sandbox.
if grep -E 'codesign .*(LiveWallpaper/LiveWallpaper\.entitlements|LiveWallpaper/LiveWallpaperLite\.entitlements)' scripts/release-app.sh; then
  echo "ERROR: release-app.sh must not re-sign with a source entitlements plist." >&2
  exit 1
fi

grep -q 'scripts/check_entitlements.sh --sku "$SKU" --app' scripts/release-app.sh
grep -q 'scripts/check_release_probes.sh "$APP_PATH"' scripts/release-app.sh

project_file="LiveWallpaper.xcodeproj/project.xcproj"
# Each app target must sign its Debug and Release with its own plist, whether the
# configuration sets it or inherits it from its edition xcconfig, and no other target
# may sign with an app's plist. Same mapping as check_entitlements.sh's --sku cases.
python3 - "$project_file" <<'PYENT' || exit 1
import json, re, sys
from pathlib import Path
# project.xcproj is JSON with trailing commas.
project = json.loads(re.sub(r",(\s*[}\]])", r"\1", open(sys.argv[1]).read()))
repo = Path(sys.argv[1]).resolve().parents[1]
expected = {
    "LiveWallpaper": "LiveWallpaper/LiveWallpaper.entitlements",
    "LiveWallpaperLite": "LiveWallpaper/LiveWallpaperLite.entitlements",
    "LoomscreenAppStore": "LiveWallpaper/LiveWallpaperAppStore.entitlements",
}
missing = sorted(set(expected) - {target["name"] for target in project["targets"]})
if missing:
    sys.exit("ERROR: app targets missing from the project: " + ", ".join(missing))
for target in project["targets"]:
    settings = target.get("build-settings", {})
    xcconfigs = {c["name"]: c["file"] for c in target.get("specialized-configurations", [])}
    for config in ("Debug", "Release"):
        value = settings.get(f"CODE_SIGN_ENTITLEMENTS[config={config}]", settings.get("CODE_SIGN_ENTITLEMENTS"))
        if value is None and config in xcconfigs:
            found = re.search(r"^CODE_SIGN_ENTITLEMENTS = (\S+)$", (repo / xcconfigs[config]).read_text(), re.M)
            value = found and found.group(1)
        want = expected.get(target["name"])
        if want is not None and value != want:
            sys.exit(f"ERROR: {target['name']} {config} signs with {value}; it must sign with {want}.")
        if want is None and value in expected.values():
            sys.exit(f"ERROR: {target['name']} {config} signs with the app plist {value}.")
PYENT

for plist in LiveWallpaperInfo.plist LoomscreenInfo.plist; do
  if ! grep -q '<key>SUPublicEDKey</key>' "$plist"; then
    echo "ERROR: $plist has no SUPublicEDKey; Sparkle would accept unsigned updates." >&2
    exit 1
  fi
  if ! grep -q '<key>SUEnableInstallerLauncherService</key>' "$plist"; then
    echo "ERROR: $plist is missing SUEnableInstallerLauncherService; a sandboxed app cannot install its own update without it." >&2
    exit 1
  fi
  if ! awk '/<key>CFBundleVersion<\/key>/{getline; if ($0 ~ /\$\(MARKETING_VERSION\)/) found=1} END{exit found?0:1}' "$plist"; then
    echo "ERROR: $plist CFBundleVersion must track MARKETING_VERSION (Sparkle compares CFBundleVersion)." >&2
    exit 1
  fi
done
# Exercise the independent public-key verifier without accessing a signing key.
xcrun swift scripts/verify-sparkle-signature.swift --self-test
grep -q 'verify-sparkle-signature.swift.*"$DMG".*"$APP_PLIST".*"$SIGN_OUT"' scripts/generate-appcast.sh

# Pre-releases reach only beta-channel installs; untagged they would go to everyone.
if ! grep -q 'CHANNEL_TAG=.*<sparkle:channel>beta</sparkle:channel>' scripts/generate-appcast.sh || ! grep -q -- '--channel beta' scripts/release-app.sh; then
  echo "ERROR: pre-releases no longer land in the appcast's beta channel." >&2
  exit 1
fi

# Run the real writer/verifier against the RFC 8032 archive and an isolated feed;
# the fixture signer only emits its published test-vector signature, never a key.
python3 - <<'PYAPPCAST'
import base64
import os
from pathlib import Path
import plistlib
import shutil
import subprocess
import tempfile
from urllib.parse import quote
import xml.etree.ElementTree as ET

public_key = bytes.fromhex("3d4017c3e843895a92b70aa74d1b7ebc9c982ccf2ec4968cc0cd55f12af4660c")
signature = bytes.fromhex(
    "92a009a9f0d4cab8720e820b5f642540a2b27b5416503f8fb3762223ebdb69da085a"
    "c1e43e15996e458f3613d0f11d8c387b2eaeb4302aeeb00d291612bb0c00"
)
previous_feed = b'''<?xml version="1.0" encoding="utf-8"?>
<rss xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
  <channel>
    <item>
      <sparkle:version>0.9.2</sparkle:version>
      <description>xattr -dr com.apple.quarantine</description>
    </item>
  </channel>
</rss>
'''

with tempfile.TemporaryDirectory(prefix="loomscreen-appcast-contract-") as temporary:
    root = Path(temporary)
    scripts = root / "scripts"
    scripts.mkdir()
    for name in ("generate-appcast.sh", "verify-sparkle-signature.swift"):
        shutil.copy2(Path("scripts") / name, scripts / name)
    for name in ("LoomscreenInfo.plist", "LiveWallpaperInfo.plist"):
        (root / name).write_bytes(plistlib.dumps({"SUPublicEDKey": base64.b64encode(public_key).decode()}))
    # The built apps' Info.plists; values differ per SKU so a swapped or ignored --app shows.
    expected_min_os = {"pro": "15.2", "lite": "14.6"}
    for sku, minimum in expected_min_os.items():
        contents = root / f"{sku}.app" / "Contents"
        contents.mkdir(parents=True)
        (contents / "Info.plist").write_bytes(plistlib.dumps({"LSMinimumSystemVersion": minimum}))
    derived = root / "derived"
    signer = derived / "artifacts/sparkle/Sparkle/bin/sign_update"
    signer.parent.mkdir(parents=True)
    signer.write_text("#!/bin/sh\nprintf '%s\\n' 'sparkle:edSignature=\""
                      + base64.b64encode(signature).decode() + "\" length=\"1\"'\n")
    signer.chmod(0o700)
    stub_bin = root / "bin"
    stub_bin.mkdir()

    def run(sku, archive_name, fault=None):
        feed = root / f"appcast-{sku}.xml"
        feed.write_bytes(previous_feed)
        archive = root / archive_name
        archive.write_bytes(b"r")
        for stub in stub_bin.iterdir():
            stub.unlink()
        if fault == "validation":
            stub = stub_bin / "xmllint"
            stub.write_text("#!/bin/sh\nexit 1\n")
            stub.chmod(0o700)
        elif fault == "write":
            stub = stub_bin / "cat"
            stub.write_text('''#!/bin/bash
if [[ $# -eq 0 ]]; then
  input="$(/bin/cat)"
  if [[ "$input" == '<?xml version='* ]]; then
    printf 'partial XML'
    exit 74
  fi
  printf '%s\\n' "$input"
else
  /bin/cat "$@"
fi
''')
            stub.chmod(0o700)
        environment = dict(os.environ, PATH=str(stub_bin) + os.pathsep + os.environ["PATH"])
        with (root / "writer.log").open("w+") as log:
            result = subprocess.run(
                ["bash", str(scripts / "generate-appcast.sh"), "--sku", sku, "--version", "0.9.3",
                 "--dmg", str(archive), "--app", str(root / f"{sku}.app"), "--derived-data", str(derived)],
                env=environment, stdout=log, stderr=subprocess.STDOUT, timeout=90,
            )
            log.seek(0)
            output = log.read()
        if fault:
            assert result.returncode != 0, f"{fault} control did not fail"
            assert feed.read_bytes() == previous_feed, f"{fault} failure replaced the previous valid feed"
        else:
            assert result.returncode == 0, output
            enclosure = ET.fromstring(feed.read_bytes()).find("./channel/item/enclosure")
            assert enclosure is not None
            expected = "https://github.com/Paradox07127/macos-wallpaperengine/releases/download/loomscreen-v0.9.3/" + quote(archive_name, safe="")
            assert enclosure.attrib["url"] == expected, enclosure.attrib["url"]
            minimum = ET.fromstring(feed.read_bytes()).find(
                "./channel/item/{http://www.andymatuschak.org/xml-namespaces/sparkle}minimumSystemVersion")
            assert minimum is not None and minimum.text == expected_min_os[sku], (sku, minimum is not None and minimum.text)
        assert not list(root.glob(f".appcast-{sku}.xml.*")), "temporary appcast output leaked"

    for sku in ("lite", "pro"):
        run(sku, 'release &"#%?.dmg')
        run(sku, "release.dmg", "validation")
        run(sku, "release.dmg", "write")
print("Appcast writer: encoded filenames and failed validation/write preservation passed for both SKUs")
PYAPPCAST

lite_plan="$(bash scripts/release-app.sh --sku lite --version 0.0.0 --plan)"
pro_plan="$(bash scripts/release-app.sh --sku pro --version 0.0.0 --plan)"

grep -q '^scheme=LiveWallpaperLite$' <<<"$lite_plan"
grep -q '^app=Loomscreen.app$' <<<"$lite_plan"
grep -q '^bundle_id=com.loomscreen$' <<<"$lite_plan"
grep -q '^dmg=Loomscreen-0.0.0.dmg$' <<<"$lite_plan"
grep -q '^scheme=LiveWallpaper$' <<<"$pro_plan"
grep -q '^app=Loomscreen Pro.app$' <<<"$pro_plan"
grep -q '^bundle_id=com.loomscreen.pro$' <<<"$pro_plan"
grep -q '^dmg=Loomscreen-Pro-0.0.0.dmg$' <<<"$pro_plan"

python3 - <<'PYDMG'
import runpy

settings = runpy.run_path("scripts/dmg_settings.py", init_globals={"defines": {
    "staging": "/fixture/staging with spaces",
    "app_name": "Loomscreen Pro",
    "background": "/fixture/background.tiff",
    "layout": " ".join(
        assignment.split("=", 1)[0] + "=1"
        for assignment in open("scripts/dmg_background.swift", encoding="utf-8")
        if assignment.strip().startswith("DMG_")
    ),
}})
assert settings["format"] == "ULMO", "DMGs must retain ULMO compression"
assert settings["filesystem"] == "HFS+", "DMGs must retain their HFS+ filesystem"
assert settings["background"] == "/fixture/background.tiff", "DMG background input was lost"
assert settings["symlinks"] == {"Applications": "/Applications"}, "DMG install link was lost"
PYDMG

# macOS refuses to load an appex whose CFBundleVersion differs from its containing
# app's. Both shipped 0.6.5 with the extension still stamped 0.6.1/2, because the
# appex plists hardcoded the numbers while the apps interpolated MARKETING_VERSION.
# Keeping the keys as the variable is what makes a version bump reach the extension.
for appex_plist in SystemWallpaperProviderConfig/Info-Pro.plist SystemWallpaperProviderConfig/Info-Lite.plist; do
  for key in CFBundleVersion CFBundleShortVersionString; do
    value="$(plutil -extract "$key" raw -- "$appex_plist" 2>/dev/null || true)"
    if [[ "$value" != '$(MARKETING_VERSION)' ]]; then
      echo "ERROR: $appex_plist $key is '$value'; it must stay \$(MARKETING_VERSION) so the extension tracks its parent app." >&2
      exit 1
    fi
  done
done

# The extension targets must also carry the same MARKETING_VERSION as the apps that
# embed them — the variable above only makes each target follow its own setting.
# Derived, never hardcoded: pinning a number here would go red on every release.
python3 - "$project_file" <<'PYGATE' || exit 1
import json, re, sys
from pathlib import Path
project = json.loads(re.sub(r",(\s*[}\]])", r"\1", open(sys.argv[1]).read()))
repo = Path(sys.argv[1]).resolve().parents[1]
wanted = {
    "com.loomscreen.pro": "Pro app",
    "com.loomscreen": "Lite app",
    "com.loomscreen.pro.wallpaper": "Pro extension",
    "com.loomscreen.wallpaper": "Lite extension",
}
found = {}
resolved = set()
for target in project["targets"]:
    settings = target.get("build-settings", {})
    xcconfigs = {c["name"]: c["file"] for c in target.get("specialized-configurations", [])}
    for config in project["configurations"]:
        ident =settings.get(f"PRODUCT_BUNDLE_IDENTIFIER[config={config}]", settings.get("PRODUCT_BUNDLE_IDENTIFIER"))
        if ident is None and config in xcconfigs:
            # App targets take their bundle ID from their edition's xcconfig.
            match = re.search(r"^PRODUCT_BUNDLE_IDENTIFIER = (\S+)$", (repo / xcconfigs[config]).read_text(), re.M)
            ident = match and match.group(1)
        if ident in wanted:
            version = settings.get(f"MARKETING_VERSION[config={config}]", settings.get("MARKETING_VERSION"))
            if version:
                found.setdefault(ident, set()).add(version)
                resolved.add((ident, config))
missing = [
    f"{name} {config}"
    for ident, name in wanted.items()
    for config in project["configurations"]
    if (ident, config) not in resolved
]
if missing:
    sys.exit("ERROR: no MARKETING_VERSION found for: " + ", ".join(missing))
versions = {ident: sorted(values) for ident, values in found.items()}
distinct = {v for values in versions.values() for v in values}
if len(distinct) != 1:
    detail = "; ".join(f"{wanted[i]}={'/'.join(v)}" for i, v in sorted(versions.items()))
    sys.exit(
        "ERROR: an app and the extension it embeds must share one MARKETING_VERSION, "
        "or macOS refuses to load the appex — " + detail
    )
PYGATE

# Reading the screen needs a visible window, screen-recording consent and an
# unlocked desktop; miss any one and the suite goes red for a reason no product
# code can be wrong about. Pixel-level tests render offscreen through CARenderer
# instead (see ParticleTiltAlignmentTests), so nothing should reach for this.
# `|| true`: under `set -o pipefail` a grep that matches nothing exits 1 and
# would take the whole gate down without printing anything.
screen_readers=$(grep -rl 'CGWindowListCreateImage\|SCScreenshotManager\|CGDisplayCreateImage' \
                   LiveWallpaperTests --include='*.swift' | sort || true)
if [[ -n "$screen_readers" ]]; then
  echo "ERROR: these suites capture the screen, which needs a fronted window and recording consent:" >&2
  echo "$screen_readers" >&2
  echo "       Render offscreen instead — CARenderer into an MTLTexture, as ParticleTiltAlignmentTests does." >&2
  exit 1
fi

# A UUID-named defaults suite leaves one more plist in ~/Library/Preferences every run.
uuid_suites=$(grep -rnE 'suiteName:[^)]*UUID\(\)|[Ss]uite[A-Za-z]* *= *"[^"]*\\\(UUID\(\)' \
                LiveWallpaperTests Packages/*/Tests --include='*.swift' || true)
if [[ -n "$uuid_suites" ]]; then
  echo "ERROR: tests name UserDefaults suites with UUID(); suffix with #function instead:" >&2
  echo "$uuid_suites" >&2
  exit 1
fi

# Assigning startOnLogin = true in an app test registers the real login item via SMAppService.
login_item_writes=$(grep -rnE '\.startOnLogin *= *true' LiveWallpaperTests --include='*.swift' || true)
if [[ -n "$login_item_writes" ]]; then
  echo "ERROR: tests set startOnLogin = true, which registers the user's real login item:" >&2
  echo "$login_item_writes" >&2
  exit 1
fi

python3 - <<'PYFIXTURE' || exit 1
import pathlib, re, sys
bad = []
for path in sorted(pathlib.Path("LiveWallpaperTests").rglob("*.swift")):
    chunks = re.split(r"(?=@Test\b)", path.read_text())[1:]
    for chunk in chunks:
        attribute, _, body = chunk.partition("func ")
        if "WPEParityExternalFixtures." in body and ".enabled(if:" not in attribute:
            bad.append(f"{path}: {body.split('(', 1)[0]}")
if bad:
    print("ERROR: Swift Testing tests read external fixtures without .enabled(if: WPEParityExternalFixtures.isEnabled):", file=sys.stderr)
    print("\n".join(bad), file=sys.stderr)
    sys.exit(1)
PYFIXTURE

echo "Release tooling contract passed for Lite and Pro."
