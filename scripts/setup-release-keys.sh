#!/bin/bash
# Make the two signing keys a release needs and store them as GitHub secrets.
# Run it once, on the maintainer's Mac:
#
#   scripts/setup-release-keys.sh
#
#   - Android: the key every APK is signed with. An update only installs over the
#     app when it is signed with the same key, so this key must never change.
#   - Mac: a self-made code-signing certificate. Signing every build with the same
#     certificate keeps macOS permissions (Screen Recording and others) after an update.
#
# The keys and their passwords are kept in iCloud Drive, in "Main Screen release keys".
# Keep that folder: without it no update to the tablet app can be signed again.
# The passwords are made at random and are never shown.
# If the folder already has keys, they are used again and only the secrets are set.
#
# For a test: KEY_DIR=<empty folder> NO_UPLOAD=1 scripts/setup-release-keys.sh
set -euo pipefail

REPO="threebdev/MainScreen"
ICLOUD="$HOME/Library/Mobile Documents/com~apple~CloudDocs"
if [ -z "${KEY_DIR:-}" ]; then
  if [ -d "$ICLOUD" ]; then KEY_DIR="$ICLOUD/Main Screen release keys"; else KEY_DIR="$HOME/Main Screen release keys"; fi
fi
OPENSSL=$(command -v /opt/homebrew/bin/openssl || command -v openssl)
"$OPENSSL" version | grep -q '^OpenSSL [3-9]' || { echo "Needs OpenSSL 3 or later: brew install openssl"; exit 1; }
if [ -z "${NO_UPLOAD:-}" ]; then
  gh auth status >/dev/null 2>&1 || { echo "Sign in to GitHub first: gh auth login"; exit 1; }
fi

mkdir -p "$KEY_DIR"
chmod 700 "$KEY_DIR"
cd "$KEY_DIR"
umask 077
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

# Android upload key: RSA 4096, valid for 30 years, alias "mainscreen".
if [ ! -f android-upload.p12 ]; then
  "$OPENSSL" rand -base64 24 | tr -d '\n' > android-password.txt
  "$OPENSSL" req -x509 -newkey rsa:4096 -sha256 -days 10950 -nodes \
    -subj "/CN=Main Screen" -keyout "$WORK/a.key" -out "$WORK/a.crt" 2>/dev/null
  "$OPENSSL" pkcs12 -export -name mainscreen -inkey "$WORK/a.key" -in "$WORK/a.crt" \
    -passout file:android-password.txt -out android-upload.p12
  echo "Made the Android key."
else
  echo "Using the Android key already in the folder."
fi

# Mac code-signing certificate. 3DES packing, because macOS's keychain does not read
# the newer default.
if [ ! -f mac-signing.p12 ]; then
  "$OPENSSL" rand -base64 24 | tr -d '\n' > mac-password.txt
  "$OPENSSL" req -x509 -newkey rsa:2048 -sha256 -days 10950 -nodes \
    -subj "/CN=Main Screen Signing" \
    -addext "basicConstraints=critical,CA:FALSE" \
    -addext "keyUsage=critical,digitalSignature" \
    -addext "extendedKeyUsage=critical,codeSigning" \
    -keyout "$WORK/m.key" -out "$WORK/m.crt" 2>/dev/null
  "$OPENSSL" pkcs12 -export -name "Main Screen Signing" -inkey "$WORK/m.key" -in "$WORK/m.crt" \
    -certpbe PBE-SHA1-3DES -keypbe PBE-SHA1-3DES -macalg sha1 \
    -passout file:mac-password.txt -out mac-signing.p12
  echo "Made the Mac certificate."
else
  echo "Using the Mac certificate already in the folder."
fi

if [ -n "${NO_UPLOAD:-}" ]; then
  echo "Test run: nothing sent to GitHub. Keys are in $KEY_DIR"
  exit 0
fi

base64 -i android-upload.p12 | gh secret set ANDROID_KEYSTORE_BASE64 --repo "$REPO"
gh secret set ANDROID_KEYSTORE_PASSWORD --repo "$REPO" < android-password.txt
gh secret set ANDROID_KEY_PASSWORD --repo "$REPO" < android-password.txt
printf mainscreen | gh secret set ANDROID_KEY_ALIAS --repo "$REPO"
base64 -i mac-signing.p12 | gh secret set MACOS_SELF_CERT_P12_BASE64 --repo "$REPO"
gh secret set MACOS_SELF_CERT_PASSWORD --repo "$REPO" < mac-password.txt

echo
echo "Done. The secrets are set on $REPO."
echo "Keep the folder \"$KEY_DIR\": it holds the only copy of the keys."
