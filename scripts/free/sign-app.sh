#!/usr/bin/env bash
# Re-sign a built VoiceInk.app with the permanent self-signed VoiceInk-Free certificate.
#
#   scripts/free/sign-app.sh <VoiceInk.app>
#
# Why: macOS ties granted permissions (Accessibility, Microphone, Screen Recording) to the
# app's designated requirement. For an ad-hoc signature that is the hash of one build, so
# every update looks like a new app. With a permanent certificate it is "this app ID signed
# by this certificate", which stays the same between versions.
#
# The certificate is made once with scripts/free/create-signing-cert.sh. It is imported into
# a temporary keychain, which is in the user's keychain search list only while the script runs.
#
# Environment (required):
#   FREE_SIGNING_P12_BASE64     certificate with its key, PKCS#12 in base64
#   FREE_SIGNING_P12_PASSWORD   password of the PKCS#12 file

set -euo pipefail
umask 077

log() { printf '[sign-app] %s\n' "$*"; }
fail() { printf '[sign-app] error: %s\n' "$*" >&2; exit 1; }

[[ $# -eq 1 ]] || { echo "usage: $0 <VoiceInk.app>" >&2; exit 2; }
APP="${1%/}"
[[ -d "$APP/Contents" ]] || fail "app not found: $APP"
[[ -n "${FREE_SIGNING_P12_BASE64:-}" ]] || fail "FREE_SIGNING_P12_BASE64 is empty"
[[ -n "${FREE_SIGNING_P12_PASSWORD:-}" ]] || fail "FREE_SIGNING_P12_PASSWORD is empty"

WORK_DIR="$(mktemp -d "${TMPDIR:-/tmp}/voiceink-sign.XXXXXX")"
KEYCHAIN="$WORK_DIR/signing.keychain-db"
cleanup() {
    # Also removes it from the search list.
    security delete-keychain "$KEYCHAIN" >/dev/null 2>&1 || true
    rm -rf "$WORK_DIR"
}
trap cleanup EXIT

P12="$WORK_DIR/cert.p12"
printf '%s' "$FREE_SIGNING_P12_BASE64" | /usr/bin/base64 -D > "$P12" \
    || fail "FREE_SIGNING_P12_BASE64 is not valid base64"
KEYCHAIN_PASSWORD="$(/usr/bin/openssl rand -hex 24)"
security create-keychain -p "$KEYCHAIN_PASSWORD" "$KEYCHAIN"
security set-keychain-settings "$KEYCHAIN" # no auto-lock
security unlock-keychain -p "$KEYCHAIN_PASSWORD" "$KEYCHAIN"
security import "$P12" -k "$KEYCHAIN" -f pkcs12 -P "$FREE_SIGNING_P12_PASSWORD" -T /usr/bin/codesign >/dev/null \
    || fail "cannot import the certificate, check the secret and its password"
rm -f "$P12"
# Lets codesign use the key without a dialog.
security set-key-partition-list -S apple-tool:,apple: -s -k "$KEYCHAIN_PASSWORD" "$KEYCHAIN" >/dev/null

# codesign finds an identity only in keychains from the search list, --keychain alone is not enough.
SEARCH_LIST=()
while IFS= read -r line; do
    line="${line#*\"}"
    SEARCH_LIST+=("${line%\"*}")
done < <(security list-keychains -d user)
security list-keychains -d user -s "$KEYCHAIN" ${SEARCH_LIST[@]+"${SEARCH_LIST[@]}"}

# Without -v: a self-signed certificate is not trusted, which does not matter here.
IDENTITY="$(security find-identity -p codesigning "$KEYCHAIN" \
    | awk '$2 ~ /^[0-9A-F]+$/ && length($2) == 40 { print $2 }' | sort -u)"
[[ "$IDENTITY" =~ ^[0-9A-F]{40}$ ]] || fail "expected exactly one code signing identity in the certificate file"
log "certificate SHA-1 $IDENTITY"

sign() {
    codesign --force --sign "$IDENTITY" --keychain "$KEYCHAIN" --timestamp=none \
        --preserve-metadata=identifier,entitlements,flags,runtime "$1"
}
is_macho() { [[ "$(file -b "$1")" == *Mach-O* ]]; }

# Inside out: standalone binaries, then nested bundles from the deepest one, then the app.
while IFS= read -r -d '' f; do
    is_macho "$f" || continue
    # The main executable of a bundle is signed together with the bundle.
    [[ "$(codesign -dv "$f" 2>&1)" == *"bundle with Mach-O"* ]] || sign "$f"
done < <(find "$APP/Contents" -type f -print0)
while IFS= read -r -d '' f; do
    sign "$f"
done < <(find "$APP/Contents" -depth -type d \
    \( -name '*.framework' -o -name '*.xpc' -o -name '*.app' -o -name '*.appex' \) -print0)
sign "$APP"

codesign --verify --deep --strict "$APP" || fail "code signature is invalid"
while IFS= read -r -d '' f; do
    is_macho "$f" || continue
    [[ "$(codesign -dv "$f" 2>&1)" != *"Signature=adhoc"* ]] || fail "still ad-hoc signed: $f"
done < <(find "$APP/Contents" -type f -print0)

# This is what macOS stores with a granted permission: it must not depend on the build.
REQUIREMENT="$(codesign -d -r- "$APP" 2>/dev/null | sed -nE 's/^(# )?designated => //p')"
CERT_HASH="$(tr 'A-F' 'a-f' <<<"$IDENTITY")"
[[ "$REQUIREMENT" != *cdhash* && "$REQUIREMENT" == *"H\"$CERT_HASH\""* ]] \
    || fail "unexpected designated requirement: $REQUIREMENT"
log "signed, designated requirement: $REQUIREMENT"
