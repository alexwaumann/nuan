#!/usr/bin/env bash
# Archives Nuan and uploads the build to App Store Connect, where it appears in TestFlight.
#
#   ios/scripts/testflight.sh              archive and upload
#   ios/scripts/testflight.sh --archive    archive only (checks the build and signing; uploads nothing)
#
# Signs in as the Apple account that Xcode has (Xcode > Settings > Accounts), so there is no API
# key to store. Needs:
#   - ios/Config/Local.xcconfig with DEVELOPMENT_TEAM, and NUAN_SERVER_URL set to an https address
#     the phone can reach away from this Mac's network (the build keeps that address inside it)
#   - the app created in App Store Connect with this bundle id, on a paid developer membership
#
# The build number is the time in UTC (YYYYMMDDHHMM), so every upload has a new one.
#
# Environment: BUILD_NUMBER (overrides the build number), DERIVED_DATA (default
# ios/build/DerivedData-testflight).
set -euo pipefail

IOS_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
DERIVED_DATA="${DERIVED_DATA:-$IOS_DIR/build/DerivedData-testflight}"
BUILD_NUMBER="${BUILD_NUMBER:-$(date -u +%Y%m%d%H%M)}"
MODE="${1:-upload}"

case "$MODE" in
  upload|--archive) ;;
  *) echo "usage: $0 [--archive]" >&2; exit 2 ;;
esac

local_config="$IOS_DIR/Config/Local.xcconfig"
if [[ ! -f "$local_config" ]]; then
  echo "ios/Config/Local.xcconfig is missing. Copy Local.xcconfig.example and set your team id." >&2
  exit 1
fi

# The resolved settings, so values from Base.xcconfig and Local.xcconfig are read the way Xcode reads them.
settings="$(xcodebuild -project "$IOS_DIR/Nuan.xcodeproj" -scheme Nuan -configuration Release \
  -destination 'generic/platform=iOS' -showBuildSettings 2>/dev/null)"
setting() { sed -nE "s/^[[:space:]]*$1 = (.*)$/\1/p" <<<"$settings" | head -1; }

team="$(setting DEVELOPMENT_TEAM)"
server_url="$(setting NUAN_SERVER_URL)"
version="$(setting MARKETING_VERSION)"
bundle_id="$(setting PRODUCT_BUNDLE_IDENTIFIER)"

if [[ -z "$team" ]]; then
  echo "DEVELOPMENT_TEAM is not set in ios/Config/Local.xcconfig." >&2
  exit 1
fi
if [[ "$server_url" != https://* ]]; then
  echo "NUAN_SERVER_URL is \"$server_url\". A TestFlight build needs an https address the phone can" >&2
  echo "reach from anywhere; set it in ios/Config/Local.xcconfig." >&2
  exit 1
fi

mkdir -p "$DERIVED_DATA"
archive="$DERIVED_DATA/Nuan.xcarchive"
log="$DERIVED_DATA/testflight.log"
rm -rf "$archive"

echo "==> Archiving Nuan $version ($BUILD_NUMBER), $bundle_id, server $server_url"
if ! xcodebuild archive \
  -project "$IOS_DIR/Nuan.xcodeproj" \
  -scheme Nuan \
  -configuration Release \
  -destination 'generic/platform=iOS' \
  -derivedDataPath "$DERIVED_DATA" \
  -archivePath "$archive" \
  -allowProvisioningUpdates \
  CURRENT_PROJECT_VERSION="$BUILD_NUMBER" >"$log" 2>&1; then
  grep -E 'error:|\*\* ARCHIVE' "$log" >&2 || true
  echo "Archive failed (full log: $log)" >&2
  exit 1
fi

if [[ "$MODE" == "--archive" ]]; then
  echo "Archived to $archive. Nothing was uploaded."
  exit 0
fi

options="$DERIVED_DATA/ExportOptions.plist"
cat >"$options" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>method</key>
	<string>app-store-connect</string>
	<key>destination</key>
	<string>upload</string>
	<key>teamID</key>
	<string>$team</string>
	<key>signingStyle</key>
	<string>automatic</string>
	<key>manageAppVersionAndBuildNumber</key>
	<false/>
	<key>uploadSymbols</key>
	<true/>
</dict>
</plist>
EOF

echo "==> Uploading to App Store Connect"
if ! xcodebuild -exportArchive \
  -archivePath "$archive" \
  -exportOptionsPlist "$options" \
  -exportPath "$DERIVED_DATA/export" \
  -allowProvisioningUpdates >>"$log" 2>&1; then
  grep -E 'error:|Error Domain|\*\* EXPORT' "$log" | tail -12 >&2 || true
  echo "Upload failed (full log: $log)" >&2
  exit 1
fi

echo "Uploaded Nuan $version ($BUILD_NUMBER). It shows up in TestFlight after Apple finishes processing it,"
echo "usually within 15 minutes."
