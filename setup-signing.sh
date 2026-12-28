#!/bin/bash
# One-time: create a stable self-signed code-signing identity so the
# Screen Recording permission survives rebuilds.
set -euo pipefail
cd "$(dirname "$0")"

CERT_CN="PinTop Local Signing"
KC="$HOME/Library/Keychains/pintop-signing.keychain-db"
KCPASS="pintop-local"
LOGIN="$HOME/Library/Keychains/login.keychain-db"

if security find-certificate -c "$CERT_CN" "$KC" >/dev/null 2>&1; then
  echo "Signing identity already exists: $CERT_CN"
else
  openssl req -x509 -newkey rsa:2048 -keyout key.pem -out cert.pem -days 3650 -nodes \
    -subj "/CN=$CERT_CN" \
    -addext "basicConstraints=critical,CA:false" \
    -addext "keyUsage=critical,digitalSignature" \
    -addext "extendedKeyUsage=critical,codeSigning" >/dev/null 2>&1

  openssl pkcs12 -export -inkey key.pem -in cert.pem -out cert.p12 \
    -passout "pass:$KCPASS" -name "$CERT_CN" >/dev/null 2>&1

  if [ ! -f "$KC" ]; then
    mkdir -p "$(dirname "$KC")"
    security create-keychain -p "$KCPASS" "$KC"
  fi
  security unlock-keychain -p "$KCPASS" "$KC"
  security import cert.p12 -k "$KC" -P "$KCPASS" -T /usr/bin/codesign -T /usr/bin/security >/dev/null
  security set-key-partition-list -S apple-tool:,apple: -s -k "$KCPASS" "$KC" >/dev/null

  rm -f key.pem cert.pem cert.p12
  echo "Created signing identity: $CERT_CN"
fi

# Put the keychain into the user search list (and drop stale paths to it).
OTHERS=$(security list-keychains -d user | tr -d '"' | grep -v 'pintop-signing' | tr '\n' ' ' || true)
if [ -n "$OTHERS" ]; then
  # shellcheck disable=SC2086
  security list-keychains -d user -s "$KC" $OTHERS
else
  security list-keychains -d user -s "$KC" "$LOGIN"
fi

security find-identity -p codesigning "$KC" | head -5
