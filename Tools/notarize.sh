#!/bin/bash
# The signing job runs only for release tags on a disposable GitHub-hosted Mac.
set -euo pipefail
umask 077
: "${RUNNER_TEMP:?}" "${GITHUB_REF:?}" "${GITHUB_RUN_NUMBER:?}"
[[ "$GITHUB_REF" =~ ^refs/tags/v[0-9]+\.[0-9]+\.[0-9]+$ ]]
: "${MACOS_SIGN_P12:?Missing MACOS_SIGN_P12}" "${MACOS_SIGN_PASSWORD:?Missing MACOS_SIGN_PASSWORD}"
: "${APPLE_ID:?Missing APPLE_ID}" "${APPLE_APP_SPECIFIC_PASSWORD:?Missing APPLE_APP_SPECIFIC_PASSWORD}"
version=${GITHUB_REF#refs/tags/v}
name="Suzuri-$version-arm64.zip"
app=.build/Suzuri.app
test "$(plutil -extract CFBundleShortVersionString raw "$app/Contents/Info.plist")" = "$version"
work=$(mktemp -d "$RUNNER_TEMP/suzuri-sign.XXXXXXXX")
chain="$work/release.keychain-db"
cleanup() {
  security delete-keychain "$chain" >/dev/null 2>&1 || true
  rm -rf "$work"
}
trap cleanup EXIT
password=$(openssl rand -hex 32)
echo "::add-mask::$password"
security create-keychain -p "$password" "$chain"
security set-keychain-settings -lut 3600 "$chain"
security unlock-keychain -p "$password" "$chain"
printf '%s' "$MACOS_SIGN_P12" | base64 -D > "$work/identity.p12"
security import "$work/identity.p12" -P "$MACOS_SIGN_PASSWORD" -f pkcs12 \
  -k "$chain" -T /usr/bin/codesign -T /usr/bin/security
unlink "$work/identity.p12"
unset MACOS_SIGN_P12 MACOS_SIGN_PASSWORD
security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "$password" "$chain" >/dev/null
security list-keychains -d user -s "$chain"
identity=$(security find-identity -v -p codesigning "$chain" | awk -F '"' '/"Developer ID Application:/ {print $2}')
[[ "$identity" =~ ^Developer\ ID\ Application:\ [^[:cntrl:]]+\ \(([A-Z0-9]{10})\)$ ]] || {
  echo "Expected a single Developer ID Application identity" >&2
  exit 1
}
team=${BASH_REMATCH[1]}
xcrun notarytool store-credentials suzuri-release --keychain "$chain" --team-id "$team" \
  --apple-id "$APPLE_ID" --password "$APPLE_APP_SPECIFIC_PASSWORD"
unset APPLE_ID APPLE_APP_SPECIFIC_PASSWORD
Tools/sign-app.sh "$app" "$identity" "$chain"
ditto -c -k --keepParent "$app" "$work/submission.zip"
xcrun notarytool submit "$work/submission.zip" --keychain "$chain" --keychain-profile suzuri-release \
  --wait --timeout 30m --output-format json > "$work/result.json"
jq '{id,status}' "$work/result.json"
jq -e '.status == "Accepted"' "$work/result.json" >/dev/null
xcrun stapler staple "$app"
mkdir -p .build/notarized
ditto -c -k --keepParent "$app" ".build/notarized/$name"
ditto -x -k ".build/notarized/$name" "$work/check"
verified="$work/check/Suzuri.app"
xcrun stapler validate "$verified"
spctl --assess --type execute --verbose=2 "$verified"
Tools/check-app.sh "$verified"
(cd .build/notarized && shasum -a 256 "$name" > "$name.sha256")
