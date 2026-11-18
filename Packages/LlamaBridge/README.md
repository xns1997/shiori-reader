# LlamaBridge

Local SwiftPM wrapper around the llama.cpp XCFramework used by Shiori.

The framework binary lives at `Artifacts/llama.xcframework` and is intentionally
git-ignored because it is large. Run `Scripts/fetch-llama.sh` from the repository
root to download the official llama.cpp XCFramework and build the missing iOS
simulator slice when needed.
