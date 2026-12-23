#!/usr/bin/env bash
# The self-signed certificate that signs Redline releases. Apple does not issue it, so
# Apple cannot revoke it (a revoked certificate makes macOS block or remove the app).
#
#   scripts/signing-certificate.sh create         make it, once, and import it on this Mac
#   scripts/signing-certificate.sh import FILE    import a backup on another Mac
#   scripts/signing-certificate.sh status         show the certificate on this Mac
#
# Create it ONCE and keep the .p12 file and its password: every release must use the same
# certificate. With another one, macOS asks every user again for each saved secret.
# After `create`, run scripts/setup-release-ci.sh --cert-only to give it to GitHub Actions.
#
# Environment (optional): REDLINE_CERT_FILE (default ~/.redline-signing/redline-signing.p12),
# REDLINE_CERT_PASSWORD (otherwise asked), REDLINE_KEYCHAIN (default the login keychain).
set -Eeuo pipefail

NAME="Redline Release Signing"
FILE="${REDLINE_CERT_FILE:-$HOME/.redline-signing/redline-signing.p12}"
KEYCHAIN="${REDLINE_KEYCHAIN:-login.keychain-db}"
# macOS's own openssl: `security import` rejects the .p12 format of Homebrew's by default.
OPENSSL=/usr/bin/openssl

usage() { sed -n '2,14p' "$0" | sed 's/^# \{0,1\}//' >&2; exit 2; }

# No -v: it lists trusted certificates only, and a self-signed one isn't. codesign takes it.
installed() {
  security find-identity -p codesigning "$KEYCHAIN" \
    | awk -v name="\"$NAME\"" 'index($0, name) { print $2 }' | sort -u
}

ask_password() {
  if [[ -z "${REDLINE_CERT_PASSWORD:-}" ]]; then
    read -r -s -p "Password of the certificate file: " REDLINE_CERT_PASSWORD; echo
    if [[ "${1:-}" == "twice" ]]; then
      local again
      read -r -s -p "Repeat it: " again; echo
      [[ "$again" == "$REDLINE_CERT_PASSWORD" ]] || { echo "The passwords differ." >&2; exit 1; }
    fi
  fi
  [[ -n "$REDLINE_CERT_PASSWORD" ]] || { echo "The password cannot be empty." >&2; exit 1; }
  export REDLINE_CERT_PASSWORD
}

import_file() {
  security import "$1" -P "$REDLINE_CERT_PASSWORD" -f pkcs12 -k "$KEYCHAIN" \
    -T /usr/bin/codesign >/dev/null
  [[ -n "$(installed)" ]] || { echo "'$NAME' was not found after importing $1." >&2; exit 1; }
}

case "${1:-}" in
  create)
    [[ $# -eq 1 ]] || usage
    if [[ -e "$FILE" ]]; then
      echo "$FILE already exists. Use '$0 import \"$FILE\"'; don't make a second certificate." >&2; exit 1
    fi
    if [[ -n "$(installed)" ]]; then
      echo "'$NAME' is already in the keychain; don't make a second certificate." >&2; exit 1
    fi
    echo "Choose a password for the certificate file and save it in your password manager."
    ask_password twice
    umask 077
    TMP="$(mktemp -d)"
    trap 'rm -rf "$TMP"' EXIT
    cat > "$TMP/cert.cnf" <<CNF
[req]
distinguished_name = dn
x509_extensions = ext
prompt = no
[dn]
CN = $NAME
[ext]
basicConstraints = critical,CA:false
keyUsage = critical,digitalSignature
extendedKeyUsage = critical,codeSigning
CNF
    # 20 years: a renewal would be a new certificate, with the prompts described above.
    "$OPENSSL" req -x509 -newkey rsa:3072 -sha256 -nodes -days 7300 -config "$TMP/cert.cnf" \
      -keyout "$TMP/key.pem" -out "$TMP/cert.pem" 2>/dev/null
    "$OPENSSL" pkcs12 -export -inkey "$TMP/key.pem" -in "$TMP/cert.pem" -name "$NAME" \
      -out "$TMP/cert.p12" -passout env:REDLINE_CERT_PASSWORD
    mkdir -p "$(dirname "$FILE")"
    cp "$TMP/cert.p12" "$FILE"
    import_file "$FILE"
    echo
    echo "Created '$NAME' (SHA-1 $(installed))."
    echo "Certificate file: $FILE"
    echo
    echo "Now back up that file and its password somewhere safe, then run:"
    echo "  scripts/setup-release-ci.sh --cert-only"
    ;;
  import)
    [[ $# -eq 2 ]] || usage
    [[ -f "$2" ]] || { echo "Not found: $2" >&2; exit 1; }
    if [[ -n "$(installed)" ]]; then
      echo "'$NAME' is already in the keychain (SHA-1 $(installed))."; exit 0
    fi
    ask_password
    import_file "$2"
    echo "Imported '$NAME' (SHA-1 $(installed))."
    ;;
  status)
    found="$(installed)"
    if [[ -n "$found" ]]; then echo "Keychain: $found"; else echo "Keychain: not installed"; fi
    if [[ -f "$FILE" ]]; then echo "File:     $FILE"; else echo "File:     none at $FILE"; fi
    ;;
  *) usage ;;
esac
