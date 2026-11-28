#!/usr/bin/env bash
# Builds Nuan and installs it on a phone or simulator you pick from a list.
#
#   ios/scripts/phone.sh            list connected phones and simulators, pick one
#   ios/scripts/phone.sh air        skip the list: use the one device whose name contains "air"
#
# Phones need ios/Config/Local.xcconfig (see Local.xcconfig.example) and must be unlocked.
#
# Environment: CONFIGURATION (default Release), DERIVED_DATA (default ios/build/DerivedData-phone).
set -euo pipefail

IOS_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CONFIGURATION="${CONFIGURATION:-Release}"
DERIVED_DATA="${DERIVED_DATA:-$IOS_DIR/build/DerivedData-phone}"
FILTER="${1:-}"

# One line per destination: "<platform>|<id>|<name>", phones first. Placeholders and iPads are dropped.
destinations() {
  xcodebuild -project "$IOS_DIR/Nuan.xcodeproj" -scheme Nuan -showdestinations 2>/dev/null \
    | sed -nE 's/^[[:space:]]*\{ platform:(iOS|iOS Simulator),.* id:([^,]+),.* name:(.*) \}$/\1|\2|\3/p' \
    | grep -v 'placeholder' | grep -v '|iPad' \
    | sort -t'|' -k1,1 -s
}

echo "Looking for devices..."
names=(); ids=(); platforms=()
while IFS='|' read -r platform id name; do
  if [[ -n "$FILTER" ]] && ! grep -qi -- "$FILTER" <<<"$name"; then continue; fi
  platforms+=("$platform"); ids+=("$id"); names+=("$name")
done < <(destinations)

count=${#names[@]}
if [[ $count -eq 0 ]]; then
  echo "No device found${FILTER:+ matching \"$FILTER\"}. Connect and unlock your phone, then try again." >&2
  exit 1
elif [[ $count -eq 1 && -n "$FILTER" ]]; then
  pick=0
else
  for i in "${!names[@]}"; do
    kind="simulator"; [[ "${platforms[$i]}" == "iOS" ]] && kind="phone"
    printf '  %2d) %s  (%s)\n' "$((i + 1))" "${names[$i]}" "$kind"
  done
  read -r -p "Install on [1]: " answer
  answer="${answer:-1}"
  if ! [[ "$answer" =~ ^[0-9]+$ ]] || (( answer < 1 || answer > count )); then
    echo "Not a number from the list." >&2
    exit 2
  fi
  pick=$((answer - 1))
fi

platform="${platforms[$pick]}"; id="${ids[$pick]}"; name="${names[$pick]}"

if [[ "$platform" == "iOS" ]]; then
  sdk_dir="$CONFIGURATION-iphoneos"
  if [[ ! -f "$IOS_DIR/Config/Local.xcconfig" ]]; then
    echo "ios/Config/Local.xcconfig is missing. Copy Local.xcconfig.example and set your team id." >&2
    exit 1
  fi
else
  sdk_dir="$CONFIGURATION-iphonesimulator"
fi

echo "==> Building Nuan ($CONFIGURATION) for $name"
mkdir -p "$DERIVED_DATA"
log="$DERIVED_DATA/phone-build.log"
if ! xcodebuild build \
  -project "$IOS_DIR/Nuan.xcodeproj" \
  -scheme Nuan \
  -configuration "$CONFIGURATION" \
  -destination "id=$id" \
  -derivedDataPath "$DERIVED_DATA" \
  -allowProvisioningUpdates >"$log" 2>&1; then
  grep -E 'error:|\*\* BUILD' "$log" >&2 || true
  echo "Build failed (full log: $log)" >&2
  exit 1
fi

app="$DERIVED_DATA/Build/Products/$sdk_dir/Nuan.app"
bundle_id="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$app/Info.plist")"

echo "==> Installing on $name"
if [[ "$platform" == "iOS" ]]; then
  xcrun devicectl device install app --device "$id" "$app" >/dev/null
  if ! xcrun devicectl device process launch --device "$id" "$bundle_id" >/dev/null 2>&1; then
    echo "Installed, but couldn't open it. Unlock the phone and tap Nuan."
    exit 0
  fi
else
  xcrun simctl bootstatus "$id" -b >/dev/null
  open -a Simulator
  xcrun simctl install "$id" "$app"
  xcrun simctl launch "$id" "$bundle_id" >/dev/null
fi
echo "Nuan is running on $name."
