#!/usr/bin/env bash
# Installs the XcodeGen release named in ci/xcodegen.version, refusing it unless
# the download matches the SHA-256 in ci/xcodegen.sha256.
set -euo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
version="$(tr -d '[:space:]' < "$here/xcodegen.version")"
expected="$(tr -d '[:space:]' < "$here/xcodegen.sha256")"
dest="${RUNNER_TEMP:?}/xcodegen-$version"

mkdir -p "$dest"
curl --fail --silent --show-error --location --proto '=https' --tlsv1.2 \
  --output "$dest/xcodegen.zip" \
  "${GITHUB_SERVER_URL:?}/yonaskolb/XcodeGen/releases/download/$version/xcodegen.zip"
echo "$expected  $dest/xcodegen.zip" | shasum -a 256 --check --strict
unzip -q "$dest/xcodegen.zip" -d "$dest"

"$dest/xcodegen/bin/xcodegen" --version
echo "$dest/xcodegen/bin" >> "${GITHUB_PATH:?}"
