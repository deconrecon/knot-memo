#!/usr/bin/env bash
# Creates a self-signed code-signing identity in the login keychain for local builds.
#
# Ad-hoc signed builds get a new code signature on every rebuild, so macOS treats each
# build as a new app and asks again for privacy permissions (for example access to the
# Documents folder). Signing every build with the same local identity keeps the
# signature's designated requirement stable, so those grants survive rebuilds.
#
# Local development only: the certificate is not trusted by Gatekeeper and must not be
# used to distribute builds. scripts/build-app.sh picks it up automatically.
set -euo pipefail

NAME="${KNOT_SIGN_IDENTITY:-Knot Local Signing}"
KEYCHAIN="${KNOT_SIGN_KEYCHAIN:-$HOME/Library/Keychains/login.keychain-db}"
# The system LibreSSL writes PKCS#12 files that `security import` reads reliably.
OPENSSL="/usr/bin/openssl"

if security find-certificate -c "$NAME" "$KEYCHAIN" >/dev/null 2>&1; then
  echo "A certificate named \"$NAME\" already exists in $KEYCHAIN; nothing to do."
  exit 0
fi

WORK_DIR="$(mktemp -d)"
trap 'rm -rf "$WORK_DIR"' EXIT

cat > "$WORK_DIR/cert.cnf" <<EOF
[ req ]
distinguished_name = dn
x509_extensions = ext
prompt = no

[ dn ]
CN = $NAME

[ ext ]
basicConstraints = critical, CA:false
keyUsage = critical, digitalSignature
extendedKeyUsage = critical, codeSigning
subjectKeyIdentifier = hash
EOF

"$OPENSSL" req -x509 -newkey rsa:2048 -nodes -days 3650 \
  -config "$WORK_DIR/cert.cnf" \
  -keyout "$WORK_DIR/key.pem" \
  -out "$WORK_DIR/cert.pem" 2>/dev/null

# Throwaway password that only protects the temporary .p12 file during import.
P12_PASS="$("$OPENSSL" rand -hex 16)"
"$OPENSSL" pkcs12 -export \
  -inkey "$WORK_DIR/key.pem" \
  -in "$WORK_DIR/cert.pem" \
  -name "$NAME" \
  -out "$WORK_DIR/identity.p12" \
  -passout "pass:$P12_PASS"

# -T lets codesign use the private key without asking each time.
security import "$WORK_DIR/identity.p12" -k "$KEYCHAIN" -P "$P12_PASS" -T /usr/bin/codesign

echo "Created code-signing identity \"$NAME\" in $KEYCHAIN"
security find-identity -p codesigning "$KEYCHAIN" | grep -F "\"$NAME\"" || true
