#!/bin/bash
# Creates a self-signed code-signing certificate for TokenBar.
#
# Without it the app is ad-hoc signed, which derives its identity from a hash of
# the binary — so every rebuild looks like a brand new app to macOS, and the
# keychain asks for your password again. Signing with a certificate keeps the
# identity stable, so "Always Allow" is answered once and stays answered.
#
# Nothing here needs an Apple Developer account. Run it once.
set -euo pipefail

NAME="TokenBar Self-Signed"
KEYCHAIN="$HOME/Library/Keychains/login.keychain-db"
OPENSSL=/usr/bin/openssl

# Transport password for the PKCS#12 handoff only. macOS rejects an empty one,
# and the file lives in a temp dir that is deleted on exit, so the value is
# throwaway by construction.
P12_PASS="transient-$$"

if security find-identity -v -p codesigning 2>/dev/null | grep -qF "$NAME"; then
    echo "already set up — '$NAME' is a valid code-signing identity"
    exit 0
fi

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

echo "creating certificate…"
"$OPENSSL" req -x509 -newkey rsa:2048 -sha256 -days 3650 -nodes \
    -keyout "$TMP/key.pem" -out "$TMP/cert.pem" \
    -subj "/CN=$NAME" \
    -addext "basicConstraints=critical,CA:FALSE" \
    -addext "keyUsage=critical,digitalSignature" \
    -addext "extendedKeyUsage=critical,codeSigning" 2>/dev/null

"$OPENSSL" pkcs12 -export -out "$TMP/identity.p12" \
    -inkey "$TMP/key.pem" -in "$TMP/cert.pem" -name "$NAME" \
    -passout "pass:$P12_PASS" 2>/dev/null

echo "importing into the login keychain…"
security import "$TMP/identity.p12" -k "$KEYCHAIN" -P "$P12_PASS" \
    -T /usr/bin/codesign -T /usr/bin/security >/dev/null

# codesign only offers identities it considers valid, which for a self-signed
# certificate means trusting it for code signing. Expect a password prompt.
echo "trusting it for code signing — macOS will ask for your login password…"
security add-trusted-cert -r trustRoot -p codeSign -k "$KEYCHAIN" "$TMP/cert.pem" \
    || echo "  (trust step declined or already set — continuing)"

# Without this, codesign asks for the keychain password on every single build.
security set-key-partition-list -S apple-tool:,apple:,codesign: -s \
    -l "$NAME" "$KEYCHAIN" >/dev/null 2>&1 \
    || echo "  (could not set the partition list — codesign may prompt per build)"

# Prove it actually signs before claiming success.
echo "verifying…"
printf '#!/bin/sh\ntrue\n' > "$TMP/probe"
chmod +x "$TMP/probe"
if codesign --force --sign "$NAME" "$TMP/probe" 2>"$TMP/err"; then
    echo
    security find-identity -v -p codesigning | grep -F "$NAME" || true
    echo
    echo "done — run ./install.sh, then answer Always Allow one last time."
    echo "Rebuilds after that keep the same identity and stop asking."
else
    echo "FAILED to sign with the new certificate:"
    sed 's/^/  /' "$TMP/err"
    echo "The build falls back to ad-hoc signing, so nothing is broken —"
    echo "you will just keep getting the keychain prompt."
    exit 1
fi
