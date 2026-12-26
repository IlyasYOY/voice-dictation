#!/bin/bash
# An expendable fixture: no repository keys, no actual app launch, no trust changes.
set -euo pipefail
umask 077
controller="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd)"
d=$(mktemp -d /tmp/klyaksa-ci-synthetic.XXXXXX)
trap '/bin/rm -r -- "$d"' EXIT
app="$d/Voice Dictation.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cat > "$app/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>io.github.ilyasyoy.voicedictation.mac</string>
<key>CFBundleExecutable</key><string>VoiceDictation</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>0.0.1</string>
<key>CFBundleVersion</key><string>1</string>
</dict></plist>
PLIST
printf 'int main(void) { return 0; }\n' > "$d/test.c"
clang -arch arm64 "$d/test.c" -o "$app/Contents/MacOS/VoiceDictation"
/usr/bin/codesign --force --sign - "$app"
/usr/bin/ditto -c -k --keepParent "$app" "$d/input.zip"
cat > "$d/openssl.cnf" <<EOF
[req]
prompt=no
distinguished_name=dn
x509_extensions=ext
[dn]
CN=Klyaksa CI ephemeral fixture ${d##*.}
[ext]
basicConstraints=critical,CA:FALSE
keyUsage=critical,digitalSignature
extendedKeyUsage=critical,codeSigning
EOF
/usr/bin/openssl req -new -x509 -sha256 -days 2 -nodes -newkey rsa:2048 -config "$d/openssl.cnf" -keyout "$d/key.pem" -out "$d/cert.pem" 2>/dev/null
export MACOS_SIGNING_P12_PASSWORD MACOS_SIGNING_P12 MACOS_SIGNING_LEAF_SHA1
MACOS_SIGNING_P12_PASSWORD=$(/usr/bin/openssl rand -hex 32)
/usr/bin/openssl pkcs12 -export -inkey "$d/key.pem" -in "$d/cert.pem" -out "$d/input.p12" -passout env:MACOS_SIGNING_P12_PASSWORD
MACOS_SIGNING_P12=$(/usr/bin/base64 < "$d/input.p12" | /usr/bin/tr -d '\n')
MACOS_SIGNING_LEAF_SHA1=$(/usr/bin/openssl x509 -in "$d/cert.pem" -noout -fingerprint -sha1 | /usr/bin/sed 's/^.*=//;s/://g')
export RUNNER_TEMP="$d"
# Exercise cleanup after the disposable key was imported but verification failed.
if MACOS_SIGNING_LEAF_SHA1=0000000000000000000000000000000000000000 \
    /bin/bash "$controller/macos/sign-ci.sh" "$d/input.zip" "$d/rejected.zip"; then
  echo "Accepted a mismatched identity" >&2
  exit 1
fi
test ! -e "$d/rejected.zip"
test -z "$(find "$d" -name 'voice-macos-sign.*' -print)"
/bin/bash "$controller/macos/sign-ci.sh" "$d/input.zip" "$d/output.zip"
test -z "$(find "$d" -name 'voice-macos-sign.*' -print)"
/usr/bin/ditto -x -k "$d/output.zip" "$d/out"
/usr/bin/codesign --verify --strict -R="identifier = \"io.github.ilyasyoy.voicedictation.mac\" and certificate leaf = H\"$MACOS_SIGNING_LEAF_SHA1\"" "$d/out/Voice Dictation.app"
echo "PASS synthetic macOS signing with the expected leaf and no app launch"

# Packaging uses the verified ZIP after the signer has exited; no private input.
unset MACOS_SIGNING_P12 MACOS_SIGNING_P12_PASSWORD MACOS_SIGNING_LEAF_SHA1
/bin/bash "$controller/macos/package-dmg.sh" "$d/output.zip" "$d/Voice Dictation.dmg" "$app/Contents/Info.plist"
/usr/bin/ditto "$app/Contents/Info.plist" "$d/wrong.plist"
/usr/bin/plutil -replace CFBundleShortVersionString -string 0.0.2 "$d/wrong.plist"
if /bin/bash "$controller/macos/package-dmg.sh" "$d/output.zip" "$d/wrong.dmg" "$d/wrong.plist"; then
  echo "ERROR: accepted mismatched signed bundle version" >&2
  exit 1
fi
test ! -e "$d/wrong.dmg"
echo "PASS rejected mismatched main bundle version"
