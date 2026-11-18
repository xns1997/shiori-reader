#!/usr/bin/env bash
# Rebuilds Packages/LlamaBridge/Artifacts/llama.xcframework if it is missing.
# Requires Xcode, CMake and ~3 GB of free space.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
DEST="$ROOT/Packages/LlamaBridge/Artifacts/llama.xcframework"
if [[ -d "$DEST" ]]; then
  echo "llama.xcframework already present: $DEST"
  exit 0
fi

TAG="b12477"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
SOURCE="$WORK/llama.cpp"

echo "Fetching llama.cpp $TAG..."
git clone --depth 1 --branch "$TAG" https://github.com/ggml-org/llama.cpp.git "$SOURCE"
cd "$SOURCE"
PATH="/opt/homebrew/bin:$PATH" DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}" \
  ./build-xcframework.sh ios-sim

echo "Fetching the official device/macOS XCFramework..."
curl -L --fail "https://github.com/ggml-org/llama.cpp/releases/download/$TAG/llama-$TAG-xcframework.zip" -o "$WORK/llama.zip"
unzip -q "$WORK/llama.zip" -d "$WORK/official"

mkdir -p "$(dirname "$DEST")"
DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}" xcodebuild -create-xcframework \
  -framework "$WORK/official/build-apple/llama.xcframework/macos-arm64_x86_64/llama.framework" \
  -framework "$SOURCE/build-apple/llama.xcframework/ios-arm64_x86_64-simulator/llama.framework" \
  -framework "$WORK/official/build-apple/llama.xcframework/ios-arm64/llama.framework" \
  -output "$DEST"
echo "Created $DEST"
