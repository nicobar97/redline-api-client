#!/usr/bin/env bash
# One-time setup of the GitHub secrets a CI release needs (Sparkle update key and
# the code-signing certificate). Run it on the Mac that holds both in its Keychain.
#
#   scripts/setup-release-ci.sh [--repo owner/name] [--gh-user login] [--p12 file]
#
# Secrets set: SPARKLE_ED_KEY, MAC_CERT_P12, MAC_CERT_PASSWORD, KEYCHAIN_PASSWORD.
# Nothing is printed or left on disk: exports go to a private temp folder that is
# erased on exit. Re-running replaces the secrets.
set -Eeuo pipefail

REPO="nicobar97/redline-api-client"
GH_USER="nicobar97"
P12_INPUT=""

while [[ $# -gt 0 ]]; do
  case "$1" in
    --repo)    REPO="$2"; shift 2 ;;
    --gh-user) GH_USER="$2"; shift 2 ;;
    --p12)     P12_INPUT="$2"; shift 2 ;;
    -h|--help) sed -n '2,10p' "$0"; exit 0 ;;
    *) echo "Unknown option: $1" >&2; exit 2 ;;
  esac
done

command -v gh >/dev/null       || { echo "gh is required." >&2; exit 1; }
command -v security >/dev/null || { echo "This script runs on macOS." >&2; exit 1; }

umask 077
TMP="$(mktemp -d)"
PREVIOUS_GH_USER="$(gh api user -q .login 2>/dev/null || true)"
cleanup() {
  rm -rf "$TMP"
  if [[ -n "$PREVIOUS_GH_USER" && "$PREVIOUS_GH_USER" != "$GH_USER" ]]; then
    gh auth switch -u "$PREVIOUS_GH_USER" >/dev/null 2>&1 || true
  fi
}
trap cleanup EXIT

# GitHub account that owns the repository.
if [[ "$PREVIOUS_GH_USER" != "$GH_USER" ]]; then
  gh auth switch -u "$GH_USER" >/dev/null
fi
gh repo view "$REPO" >/dev/null || { echo "Cannot access $REPO as $GH_USER." >&2; exit 1; }
echo "Repository: $REPO (as $GH_USER)"

# 1. Sparkle update key.
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SPARKLE_BIN="$(find "$ROOT/dist" "$HOME/Library/Developer/Xcode/DerivedData" \
  -path '*artifacts/sparkle/Sparkle/bin' -type d 2>/dev/null | head -1 || true)"
[[ -n "$SPARKLE_BIN" && -x "$SPARKLE_BIN/generate_keys" ]] || {
  echo "Sparkle tools not found. Build the app once in Xcode (or run a release), then retry." >&2
  exit 1
}
echo
echo "Sparkle public key in your Keychain (must equal SUPublicEDKey in the app):"
"$SPARKLE_BIN/generate_keys" -p
echo
echo "Exporting the Sparkle private key (the Keychain may ask for permission)…"
"$SPARKLE_BIN/generate_keys" -x "$TMP/sparkle_key.txt" >/dev/null
[[ -s "$TMP/sparkle_key.txt" ]] || { echo "Sparkle key export failed." >&2; exit 1; }

# 2. Code-signing certificate.
read -r -s -p "Password to protect the exported certificate: " CERT_PASSWORD
echo
[[ -n "$CERT_PASSWORD" ]] || { echo "The password cannot be empty." >&2; exit 1; }
if [[ -n "$P12_INPUT" ]]; then
  [[ -f "$P12_INPUT" ]] || { echo "Not found: $P12_INPUT" >&2; exit 1; }
  cp "$P12_INPUT" "$TMP/cert.p12"
  echo "Using $P12_INPUT (its password must be the one you just typed)."
else
  echo
  echo "Signing identities on this Mac:"
  security find-identity -v -p codesigning
  echo
  echo "Exporting identities from the login keychain (macOS will ask to allow it)…"
  echo "This includes every identity in it; use --p12 to send one file instead."
  security export -k login.keychain-db -t identities -f pkcs12 \
    -P "$CERT_PASSWORD" -o "$TMP/cert.p12" >/dev/null
fi
[[ -s "$TMP/cert.p12" ]] || { echo "Certificate export failed." >&2; exit 1; }

# 3. Set the secrets.
KEYCHAIN_PASSWORD="$(openssl rand -base64 24)"
gh secret set SPARKLE_ED_KEY    -R "$REPO" < "$TMP/sparkle_key.txt"
base64 -i "$TMP/cert.p12" | gh secret set MAC_CERT_P12 -R "$REPO"
printf '%s' "$CERT_PASSWORD"     | gh secret set MAC_CERT_PASSWORD -R "$REPO"
printf '%s' "$KEYCHAIN_PASSWORD" | gh secret set KEYCHAIN_PASSWORD -R "$REPO"

echo
echo "Secrets now on $REPO:"
gh secret list -R "$REPO"
echo
echo "Done. Temporary files are erased on exit."
