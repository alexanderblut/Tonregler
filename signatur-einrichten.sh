#!/bin/bash
# Einmalig: eigenes Signatur-Zertifikat anlegen, damit macOS Tonregler nach Umbauten
# wiedererkennt und die Erlaubnis behält. Kostenlos, bleibt nur auf diesem Mac.
set -e
cd "$(dirname "$0")"
NAME="Tonregler Signatur"
KETTE="$HOME/Library/Keychains/login.keychain-db"

if security find-identity -p codesigning | grep -q "$NAME"; then
  echo "Zertifikat ist schon da."
else
  TMP=$(mktemp -d)
  trap 'rm -rf "$TMP"' EXIT
  PW=$(/usr/bin/openssl rand -hex 16)
  /usr/bin/openssl req -x509 -newkey rsa:2048 -nodes -days 3650 -subj "/CN=$NAME" \
    -addext "keyUsage=critical,digitalSignature" -addext "extendedKeyUsage=critical,codeSigning" \
    -keyout "$TMP/key.pem" -out "$TMP/cert.pem" 2>/dev/null
  /usr/bin/openssl pkcs12 -export -inkey "$TMP/key.pem" -in "$TMP/cert.pem" -name "$NAME" \
    -out "$TMP/id.p12" -passout "pass:$PW"
  security import "$TMP/id.p12" -k "$KETTE" -P "$PW" -T /usr/bin/codesign
  echo "Zertifikat angelegt."
fi

echo "Baue Tonregler neu. Fragt der Mac nach dem Schlüsselbund: Passwort eingeben und \"Immer erlauben\" klicken."
bash bauen.sh
pkill -f "Applications/Tonregler.app/Contents/MacOS/Tonregler" || true
sleep 2
open "$HOME/Applications/Tonregler.app"
echo "Fertig. Fragt Tonregler noch einmal nach dem Ton, klick auf \"Erlauben\"."
