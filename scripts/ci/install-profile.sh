#!/bin/bash
# Installs the Developer ID provisioning profile that allows iCloud, when the repository has one.
# Without it the release still builds, with drafts and flows saved on this Mac only.
set -euo pipefail
if [[ -z "${PROVISIONING_PROFILE_BASE64:-}" ]]; then
  echo '::warning::MACOS_PROVISIONING_PROFILE_BASE64 is not set. This release will not sync with iCloud.'
  exit 0
fi
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
printf '%s' "$PROVISIONING_PROFILE_BASE64" | base64 --decode > "$WORK/profile"
security cms -D -i "$WORK/profile" > "$WORK/profile.plist"
python3 - "$WORK/profile.plist" <<'PY'
import datetime, os, plistlib, sys
profile = plistlib.load(open(sys.argv[1], 'rb'))
allowed = profile['Entitlements']
team = os.environ['APPLE_TEAM_ID']
assert allowed['com.apple.application-identifier'] == team + '.app.rxlab.finetext', 'The profile is for another app'
assert 'iCloud.app.rxlab.finetext' in allowed.get('com.apple.developer.icloud-container-identifiers', []), 'The profile does not allow the iCloud container'
assert profile.get('ProvisionsAllDevices'), 'The profile must be a Developer ID profile'
assert profile['ExpirationDate'] > datetime.datetime.now(), 'The profile has expired'
PY
PROFILE_UUID="$(plutil -extract UUID raw "$WORK/profile.plist")"
DIRECTORY="$HOME/Library/Developer/Xcode/UserData/Provisioning Profiles"
mkdir -p "$DIRECTORY"
cp "$WORK/profile" "$DIRECTORY/$PROFILE_UUID.provisionprofile"
echo "ICLOUD_PROFILE=$PROFILE_UUID" >> "$GITHUB_ENV"
