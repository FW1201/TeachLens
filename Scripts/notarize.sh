#!/bin/zsh
# Notarizes a Developer ID build and packs it into a notarized DMG.
#
# Usage: zsh Scripts/notarize.sh <App.app> <volume name> <output.dmg>
#
# The app must already be signed by build-app.sh with TEACHLENS_SIGN_IDENTITY.
# Needs TEACHLENS_SIGN_IDENTITY for the DMG, and one way to sign in to Apple:
#   TEACHLENS_NOTARY_PROFILE   a profile stored once, on your own Mac, with
#                              `xcrun notarytool store-credentials`
#   or APPLE_ID, APPLE_TEAM_ID and APPLE_APP_PASSWORD (CI secrets)
set -euo pipefail

APP="$1"; VOLNAME="$2"; OUT="$3"
IDENTITY="${TEACHLENS_SIGN_IDENTITY:?set TEACHLENS_SIGN_IDENTITY to the Developer ID Application identity}"
if [[ -n "${TEACHLENS_NOTARY_PROFILE:-}" ]]; then
    credentials=(--keychain-profile "$TEACHLENS_NOTARY_PROFILE")
else
    credentials=(--apple-id "${APPLE_ID:?}" --team-id "${APPLE_TEAM_ID:?}" --password "${APPLE_APP_PASSWORD:?}")
fi

# What Apple would refuse, checked before the upload.
codesign --verify --strict --deep "$APP"
SIGNATURE="$(codesign -dvv "$APP" 2>&1)"
[[ "$SIGNATURE" == *"Authority=Developer ID Application"* ]] || { echo "error: not signed with a Developer ID." >&2; exit 1; }
[[ "$SIGNATURE" == *"flags="*"runtime"* ]] || { echo "error: the hardened runtime is off." >&2; exit 1; }
[[ "$SIGNATURE" == *"Timestamp="* ]] || { echo "error: no secure timestamp." >&2; exit 1; }
if codesign -d --entitlements - --xml "$APP" 2>/dev/null | grep -q "get-task-allow"; then
    echo "error: the get-task-allow entitlement is not allowed in a release." >&2; exit 1
fi

# Apple's log says why when it refuses.
submit() {
    local result id fields
    result="$(xcrun notarytool submit "$1" $credentials --wait --output-format plist)"
    fields="$(mktemp)"; print -r -- "$result" > "$fields"
    id="$(/usr/libexec/PlistBuddy -c "Print :id" "$fields")"
    if [[ "$(/usr/libexec/PlistBuddy -c "Print :status" "$fields")" != "Accepted" ]]; then
        xcrun notarytool log "$id" $credentials >&2 || true
        echo "error: Apple did not accept $1." >&2; exit 1
    fi
}

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
ditto -c -k --keepParent "$APP" "$WORK/app.zip"
submit "$WORK/app.zip"
xcrun stapler staple "$APP"

zsh "${0:A:h}/make-dmg.sh" "$APP" "$VOLNAME" "$OUT"
codesign --force --timestamp --sign "$IDENTITY" "$OUT"
submit "$OUT"
xcrun stapler staple "$OUT"

xcrun stapler validate "$APP"
xcrun stapler validate "$OUT"
spctl --assess --type execute --verbose=2 "$APP"
spctl --assess --type open --context context:primary-signature --verbose=2 "$OUT"
