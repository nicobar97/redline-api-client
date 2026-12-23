#!/usr/bin/env bash
# Sign a built Redline.app with the self-signed release certificate.
#
#   scripts/sign-app.sh path/to/Redline.app
#
# Xcode refuses a certificate that Apple did not issue, so the app is built unsigned and
# signed here, innermost code first (as Sparkle documents; not with --deep).
#
# Environment (optional): RELEASE_SIGN_IDENTITY (SHA-1; default: the certificate made by
# scripts/signing-certificate.sh), RELEASE_KEYCHAIN (default: the keychain search list).
set -Eeuo pipefail

NAME="Redline Release Signing"
[[ $# -eq 1 && -d "$1/Contents" ]] || { sed -n '2,10p' "$0" | sed 's/^# \{0,1\}//' >&2; exit 2; }
APP="$1"

IDENTITY="${RELEASE_SIGN_IDENTITY:-}"
if [[ -z "$IDENTITY" ]]; then
  # No -v: it hides certificates that aren't trusted, and a self-signed one isn't.
  IDENTITY="$(security find-identity -p codesigning ${RELEASE_KEYCHAIN:+"$RELEASE_KEYCHAIN"} \
    | awk -v name="\"$NAME\"" 'index($0, name) { print $2 }' | sort -u)"
fi
[[ -n "$IDENTITY" ]] || {
  echo "No '$NAME' certificate. Run scripts/signing-certificate.sh create (or import)." >&2; exit 1; }
[[ "$IDENTITY" =~ ^[0-9A-Fa-f]{40}$ ]] || {
  echo "Expected one certificate SHA-1, got: $IDENTITY" >&2; exit 1; }

sign() {
  codesign --force --sign "$IDENTITY" --timestamp=none \
    ${RELEASE_KEYCHAIN:+--keychain "$RELEASE_KEYCHAIN"} "$@"
}

# No hardened runtime (-o runtime): with no team ID, it would refuse to load Sparkle.
SPARKLE="$APP/Contents/Frameworks/Sparkle.framework"
sign "$SPARKLE/Versions/B/XPCServices/Installer.xpc"
sign --preserve-metadata=entitlements "$SPARKLE/Versions/B/XPCServices/Downloader.xpc"
sign "$SPARKLE/Versions/B/Autoupdate"
sign "$SPARKLE/Versions/B/Updater.app"
sign "$SPARKLE"
sign "$APP"

codesign --verify --deep --strict "$APP"
# Everything inside must carry this certificate, not a leftover signature. A new nested
# component (say, after a Sparkle update) that isn't signed above stops the release here.
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
WANT="$(printf '%s' "$IDENTITY" | tr '[:lower:]' '[:upper:]')"
while IFS= read -r -d '' file; do
  /usr/bin/file -b "$file" | grep -q 'Mach-O' || continue
  rm -f "$TMP"/c*
  codesign -d --extract-certificates="$TMP/c" "$file" 2>/dev/null || true
  got=""
  if [[ -s "$TMP/c0" ]]; then got="$(shasum -a 1 "$TMP/c0" | cut -d' ' -f1 | tr '[:lower:]' '[:upper:]')"; fi
  [[ "$got" == "$WANT" ]] || { echo "Not signed with $WANT: $file" >&2; exit 1; }
done < <(find "$APP" -type f -perm +111 -print0)
echo "Signed $APP with $WANT."
