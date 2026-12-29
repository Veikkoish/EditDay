#!/usr/bin/env bash
# The phone app on your own iPhone.
#   phone-app.sh setup [team-id [app-id]]   who signs it; without a team id it lists the teams Xcode knows
#   phone-app.sh install                    builds it and puts it on the connected iPhone
# app-id is only needed when Apple says com.fridaybuilds.EditDayPhone is taken: any name of your own, like com.yourname.editday
set -euo pipefail
cd "$(dirname "$0")/.."
local_file=App/EditDayPhone/Local.xcconfig

setup() {
  if [ $# -eq 0 ]; then
    echo "Teams in Xcode (Settings, Accounts):"
    defaults read com.apple.dt.Xcode IDEProvisioningTeamByIdentifier 2>/dev/null | grep -E 'teamID|teamName' | sed 's/^ */  /' | sort -u ||
      echo "  none; add your Apple account in Xcode first"
    echo "Then: scripts/phone-app.sh setup <teamID>"
    return
  fi
  [[ "$1" =~ ^[A-Z0-9]{10}$ ]] || { echo "error: a team id is ten letters and digits" >&2; exit 1; }
  local id="${2:-com.fridaybuilds.EditDayPhone}"
  [[ "$id" =~ ^[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)+$ ]] || { echo "error: an app id looks like com.yourname.editday" >&2; exit 1; }
  printf '// Made by scripts/phone-app.sh; git ignores it.\nDEVELOPMENT_TEAM = %s\nEDITDAY_PHONE_ID = %s\nEDITDAY_SIGN_IDENTITY = Apple Development\nEDITDAY_SIGN_STYLE = Automatic\n' \
    "$1" "$id" >"$local_file"
  echo "wrote $local_file; next: scripts/phone-app.sh install"
}

install() {
  [ -f "$local_file" ] || { echo "error: first scripts/phone-app.sh setup" >&2; exit 1; }
  local out; out="$(mktemp -d)"
  trap 'rm -rf "$out"' EXIT
  xcrun devicectl list devices --json-output "$out/devices.json" >/dev/null
  local device
  device="$(python3 - "$out/devices.json" <<'PY'
import json, sys
found = [d for d in json.load(open(sys.argv[1]))["result"]["devices"] if d.get("hardwareProperties", {}).get("deviceType") == "iPhone"]
near = [d for d in found if d.get("connectionProperties", {}).get("tunnelState") != "unavailable"]
if len(near) != 1:
    sys.exit("error: connect exactly one iPhone with a cable, unlock it and trust this Mac (found %d)" % len(near))
print(near[0]["identifier"])
PY
)"
  scripts/gen-xcodeproj.sh
  xcodebuild -project EditDay.xcodeproj -scheme EditDayPhone -configuration Release -destination generic/platform=iOS \
    -derivedDataPath .build-phone -allowProvisioningUpdates -quiet build
  xcrun devicectl device install app --device "$device" .build-phone/Build/Products/Release-iphoneos/EditDayPhone.app
  echo "EditDay is on the phone."
}

case "${1:-}" in
  setup) shift; setup "$@" ;;
  install) install ;;
  *) sed -n '2,5p' "$0" | sed 's/^# \{0,1\}//'; exit 2 ;;
esac
