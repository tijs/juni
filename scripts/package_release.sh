#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
version=$(awk -F'"' '/static let version = /{print $2}' Sources/juni/juni.swift)
[[ $version =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]
[[ -z $(git status --porcelain --untracked-files=normal) ]]
[[ "$(git describe --exact-match --tags HEAD)" = "v$version" ]]
name="juni-$version-macos-arm64"
export COPYFILE_DISABLE=1
mkdir -p dist
mkdir "dist/$name"
mkdir "dist/$name/bin"
swift test -j 2 --no-parallel
swift build -c release -j 2
exe="dist/$name/bin/juni"
install -m 755 "$(swift build -c release --show-bin-path)/juni" "$exe"
lipo -verify_arch arm64 "$exe"
if otool -L "$exe" | tail -n +2 | grep -Ev '^[[:space:]]+(/System/|/usr/lib/)'; then
    echo "Unexpected runtime dependency" >&2
    exit 1
fi
args=()
if [[ -n ${JUNI_SIGNING_KEYCHAIN:-} ]]; then args=(--keychain "$JUNI_SIGNING_KEYCHAIN"); fi
codesign ${args[@]+"${args[@]}"} --force --timestamp --options runtime \
  --identifier org.tijs.juni --sign "${JUNI_APP_ID:?Developer ID Application required}" "$exe"
codesign --verify --strict "$exe"
codesign -dvv "$exe" 2>&1 | grep '^Authority=Developer ID Application:'
[[ "$("$exe" --version)" = "juni $version" ]]
install -m 644 README.md CHANGELOG.md LICENSE "dist/$name/"
cp -R Fixtures docs "dist/$name/"
cd dist
tar -czf "$name.tar.gz" "$name"
shasum -a 256 "$name.tar.gz" > "$name.tar.gz.sha256"
shasum -a 256 -c "$name.tar.gz.sha256"
pkgbuild --root "$name/bin" --ownership recommended --identifier org.tijs.juni \
  --version "$version" --install-location /usr/local/bin "$name.unnotarized.pkg"
