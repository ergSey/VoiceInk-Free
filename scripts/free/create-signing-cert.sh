#!/usr/bin/env bash
# Create the permanent self-signed certificate for VoiceInk-Free builds. Run by hand, once.
#
#   scripts/free/create-signing-cert.sh [dir]            (default: ~/VoiceInk-Signing)
#   scripts/free/create-signing-cert.sh --upload [dir]   store it in GitHub Actions secrets
#
# Creates voiceink-free.p12 (certificate with its private key) and voiceink-free.password.
# Keep a backup of both. If they are lost, users have to grant permissions again after the
# next update; whoever gets them can sign an app that inherits VoiceInk's permissions.
#
# Environment overrides:
#   FREE_REPOSITORY   repository for --upload (default: ergSey/VoiceInk-Free)

set -euo pipefail
umask 077

fail() { printf 'error: %s\n' "$*" >&2; exit 1; }

UPLOAD=0
if [[ "${1:-}" == "--upload" ]]; then UPLOAD=1; shift; fi
[[ $# -le 1 && "${1:-}" != -* ]] || { echo "usage: $0 [--upload] [dir]" >&2; exit 2; }
DIR="${1:-$HOME/VoiceInk-Signing}"
FREE_REPOSITORY="${FREE_REPOSITORY:-ergSey/VoiceInk-Free}"
P12="$DIR/voiceink-free.p12"
PASSWORD_FILE="$DIR/voiceink-free.password"

if [[ "$UPLOAD" == "1" ]]; then
    [[ -s "$P12" && -s "$PASSWORD_FILE" ]] || fail "no certificate in $DIR, create it first"
    command -v gh >/dev/null 2>&1 || fail "gh is required"
    /usr/bin/base64 -i "$P12" | gh secret set FREE_SIGNING_P12_BASE64 -R "$FREE_REPOSITORY"
    gh secret set FREE_SIGNING_P12_PASSWORD -R "$FREE_REPOSITORY" < "$PASSWORD_FILE"
    echo "Secrets are set in $FREE_REPOSITORY"
    exit 0
fi

[[ ! -e "$P12" && ! -e "$PASSWORD_FILE" ]] \
    || fail "$DIR already has a certificate; a new one would make users grant permissions again"
mkdir -p "$DIR"
WORK_DIR="$(mktemp -d "${TMPDIR:-/tmp}/voiceink-cert.XXXXXX")"
trap 'rm -rf "$WORK_DIR"' EXIT

cat > "$WORK_DIR/openssl.cnf" <<CNF
[req]
distinguished_name = dn
x509_extensions = ext
prompt = no
[dn]
CN = VoiceInk-Free Code Signing
[ext]
basicConstraints = critical,CA:false
keyUsage = critical,digitalSignature
extendedKeyUsage = critical,codeSigning
CNF

# The system LibreSSL writes PKCS#12 in a format that the macOS keychain can import.
/usr/bin/openssl req -x509 -newkey rsa:2048 -sha256 -nodes -days 7300 \
    -config "$WORK_DIR/openssl.cnf" -keyout "$WORK_DIR/key.pem" -out "$WORK_DIR/cert.pem"
/usr/bin/openssl rand -hex 24 | tr -d '\n' > "$WORK_DIR/password"
/usr/bin/openssl pkcs12 -export -name "VoiceInk-Free Code Signing" \
    -inkey "$WORK_DIR/key.pem" -in "$WORK_DIR/cert.pem" \
    -out "$WORK_DIR/cert.p12" -passout "file:$WORK_DIR/password"
mv "$WORK_DIR/cert.p12" "$P12"
mv "$WORK_DIR/password" "$PASSWORD_FILE"

echo "Created $P12 and $PASSWORD_FILE, valid for 20 years"
/usr/bin/openssl x509 -in "$WORK_DIR/cert.pem" -noout -fingerprint -sha1
echo "Back up $DIR, then store it in GitHub Actions secrets: $0 --upload $DIR"
