#!/usr/bin/env bash
# Create a stable self-signed Code Signing identity for `make run-signed`.
#
# Why: the unbundled `make run` binary is ad-hoc signed, so its code hash changes on
# every build. The master key (ai.copynest.MasterKey) lives in the login keychain with
# an ACL bound to the creating binary, so after a rebuild macOS no longer recognizes the
# caller and re-prompts each launch. Signing the dev binary with a FIXED identity keeps
# the ACL matching across rebuilds. Dev-only: this cert signs nothing that ships.
#
# One-time. Re-running is a no-op once the identity exists.
set -euo pipefail

NAME="${DEV_SIGN_ID:-CopyNest Dev}"
KEYCHAIN="${HOME}/Library/Keychains/login.keychain-db"

if security find-identity -p codesigning "$KEYCHAIN" | grep -qF "$NAME"; then
  echo "Code signing identity '$NAME' already exists. Nothing to do."
  exit 0
fi

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

cat > "$TMP/req.cnf" <<EOF
[req]
distinguished_name = dn
x509_extensions = v3
prompt = no
[dn]
CN = $NAME
[v3]
basicConstraints = critical, CA:false
keyUsage = critical, digitalSignature
extendedKeyUsage = critical, codeSigning
EOF

openssl req -x509 -newkey rsa:2048 -nodes -days 3650 \
  -keyout "$TMP/key.pem" -out "$TMP/cert.pem" -config "$TMP/req.cnf" >/dev/null 2>&1

# Throwaway transport password: an empty-password p12 MAC from LibreSSL fails
# `security import` ("MAC verification failed"), so wrap it with a temp password.
P12PASS="copynest-dev-transport"
openssl pkcs12 -export -inkey "$TMP/key.pem" -in "$TMP/cert.pem" \
  -name "$NAME" -out "$TMP/identity.p12" -passout "pass:$P12PASS" >/dev/null 2>&1

# -T /usr/bin/codesign pre-authorizes codesign to use the key without a keychain prompt.
security import "$TMP/identity.p12" -k "$KEYCHAIN" -P "$P12PASS" -T /usr/bin/codesign >/dev/null

echo "Created code signing identity '$NAME':"
security find-identity -p codesigning "$KEYCHAIN" | grep -F "$NAME"
echo
echo "Next: make run-signed   (first launch prompts once for the master key -> Always Allow)"
echo "Remove later with: security delete-identity -c '$NAME' '$KEYCHAIN'"
