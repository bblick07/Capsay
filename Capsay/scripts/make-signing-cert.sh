#!/bin/zsh
# Creates a self-signed code-signing certificate in the login keychain, so
# macOS keeps Capsay's permissions across rebuilds. Remove it any time in
# Keychain Access by deleting "Capsay Local Signing".
set -euo pipefail
NAME="Capsay Local Signing"
if security find-identity -p codesigning | grep -q "$NAME"; then echo "$NAME already exists."; exit 0; fi
TMP="$(mktemp -d)"; chmod 700 "$TMP"; trap 'rm -rf "$TMP"' EXIT
cat > "$TMP/c.cnf" <<C
[req]
distinguished_name=dn
x509_extensions=ext
prompt=no
[dn]
CN=$NAME
[ext]
basicConstraints=critical,CA:false
keyUsage=critical,digitalSignature
extendedKeyUsage=critical,codeSigning
C
/usr/bin/openssl req -x509 -newkey rsa:2048 -nodes -days 3650 -config "$TMP/c.cnf" -keyout "$TMP/k.pem" -out "$TMP/c.pem" 2>/dev/null
PASS="$(/usr/bin/openssl rand -hex 16)"
/usr/bin/openssl pkcs12 -export -inkey "$TMP/k.pem" -in "$TMP/c.pem" -name "$NAME" -out "$TMP/i.p12" -passout "pass:$PASS"
# -x: the private key cannot be exported again. -T: only codesign may use it without asking.
security import "$TMP/i.p12" -k "$HOME/Library/Keychains/login.keychain-db" -P "$PASS" -x -T /usr/bin/codesign >/dev/null
echo "Created $NAME."
