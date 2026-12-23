#!/usr/bin/env bash
# One-time setup of the GitHub secrets a CI release needs (Sparkle update key and
# the code-signing certificate made by scripts/signing-certificate.sh).
#
#   scripts/setup-release-ci.sh [--cert-only] [--p12 file] [--repo owner/name] [--gh-user login]
#
# --cert-only replaces the certificate and leaves SPARKLE_ED_KEY alone; without it, run
# this on the Mac that holds the Sparkle key in its Keychain.
# Secrets set: SPARKLE_ED_KEY, MAC_CERT_P12, MAC_CERT_PASSWORD, KEYCHAIN_PASSWORD.
# Nothing is printed or left on disk: exports go to a private temp folder that is
# erased on exit. Re-running replaces the secrets.
set -Eeuo pipefail

REPO="nicobar97/redline-api-client"
GH_USER="nicobar97"
NAME="Redline Release Signing"
P12="${REDLINE_CERT_FILE:-$HOME/.redline-signing/redline-signing.p12}"
CERT_ONLY=0

while [[ $# -gt 0 ]]; do
  case "$1" in
    --repo)    REPO="$2"; shift 2 ;;
    --gh-user) GH_USER="$2"; shift 2 ;;
    --p12)     P12="$2"; shift 2 ;;
    --cert-only) CERT_ONLY=1; shift ;;
    -h|--help) sed -n '2,12p' "$0"; exit 0 ;;
    *) echo "Unknown option: $1" >&2; exit 2 ;;
  esac
done

command -v gh >/dev/null       || { echo "gh is required." >&2; exit 1; }
command -v security >/dev/null || { echo "This script runs on macOS." >&2; exit 1; }
[[ -f "$P12" ]] || {
  echo "No certificate file at $P12. Run scripts/signing-certificate.sh create, or pass --p12." >&2; exit 1; }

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
if [[ $CERT_ONLY -eq 0 ]]; then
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
fi

# 2. Code-signing certificate.
CERT_PASSWORD="${REDLINE_CERT_PASSWORD:-}"
if [[ -z "$CERT_PASSWORD" ]]; then
  read -r -s -p "Password of $P12: " CERT_PASSWORD; echo
fi
# Checked before anything is sent: right password, right certificate, private key included.
export CERT_PASSWORD
/usr/bin/openssl pkcs12 -in "$P12" -passin env:CERT_PASSWORD -nodes -out "$TMP/cert.pem" 2>/dev/null \
  || { echo "Cannot open $P12: wrong password?" >&2; exit 1; }
/usr/bin/openssl x509 -in "$TMP/cert.pem" -noout -subject | grep -qF "$NAME" \
  || { echo "$P12 is not the '$NAME' certificate." >&2; exit 1; }
grep -q 'PRIVATE KEY' "$TMP/cert.pem" || { echo "$P12 has no private key." >&2; exit 1; }
echo "Certificate: $(/usr/bin/openssl x509 -in "$TMP/cert.pem" -noout -fingerprint -sha1)"

# 3. Set the secrets.
KEYCHAIN_PASSWORD="$(openssl rand -base64 24)"
if [[ $CERT_ONLY -eq 0 ]]; then
  gh secret set SPARKLE_ED_KEY -R "$REPO" < "$TMP/sparkle_key.txt"
fi
base64 -i "$P12" | gh secret set MAC_CERT_P12 -R "$REPO"
printf '%s' "$CERT_PASSWORD"     | gh secret set MAC_CERT_PASSWORD -R "$REPO"
printf '%s' "$KEYCHAIN_PASSWORD" | gh secret set KEYCHAIN_PASSWORD -R "$REPO"

echo
echo "Secrets now on $REPO:"
gh secret list -R "$REPO"
echo
echo "Done. Temporary files are erased on exit."
