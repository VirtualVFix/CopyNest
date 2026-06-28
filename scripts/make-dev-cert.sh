#!/usr/bin/env bash
# Create and TRUST a stable self-signed Code Signing identity for `make run-signed`.
#
# Why: the unbundled dev binary is ad-hoc signed, so its code hash changes every build.
# The master key (ai.copynest.MasterKey) lives in the login keychain with an ACL bound to
# the calling binary, so each rebuild re-prompts. Signing with a FIXED identity gives a
# stable `identifier + leaf cert` requirement -- BUT the keychain only honors a
# `certificate leaf` ACL rule when the signing cert is TRUSTED for code signing. A
# self-signed cert that is merely imported stays untrusted (CSSMERR_TP_NOT_TRUSTED), so the
# keychain ignores the rule and keeps re-prompting. So we both create AND trust the cert.
# Dev-only: this cert signs nothing that ships, and the trust setting is per-user.
#
# Idempotent: re-run any time. If the identity exists but is untrusted, it just trusts it.
set -euo pipefail

NAME="${DEV_SIGN_ID:-CopyNest Dev}"
KEYCHAIN="${HOME}/Library/Keychains/login.keychain-db"

# `-v` = valid identities only: lists the cert only when it exists AND is trusted for code
# signing. If it is already valid, there is nothing left to do.
if security find-identity -p codesigning -v | grep -qF "$NAME"; then
  echo "Code signing identity '$NAME' exists and is trusted. Nothing to do."
  exit 0
fi

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

if security find-identity -p codesigning "$KEYCHAIN" | grep -qF "$NAME"; then
  echo "Identity '$NAME' exists but is not trusted for code signing. Trusting it..."
else
  echo "Creating code signing identity '$NAME'..."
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
fi

# Trust the cert as a code-signing root in the USER trust domain (no sudo). This is the step
# that makes the login-keychain ACL actually honor the cert rule. macOS asks for your login
# password once to change trust settings.
echo "Authorize the trust-settings change when macOS asks (enter your login password)..."
security find-certificate -c "$NAME" -p "$KEYCHAIN" > "$TMP/leaf.pem"
security add-trusted-cert -r trustRoot -p codeSign "$TMP/leaf.pem"

echo
if security find-identity -p codesigning -v | grep -qF "$NAME"; then
  echo "OK: '$NAME' is now a trusted code signing identity:"
  security find-identity -p codesigning -v | grep -F "$NAME"
  echo
  echo "Next: make run-signed -> Always Allow ONCE on the master-key prompt; it stays quiet after."
else
  echo "WARNING: '$NAME' still is not listed as a valid identity. Trust may not have applied."
fi
echo "Remove later with: make dev-cert-remove"
