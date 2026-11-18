#!/usr/bin/env bash
# Downloads the built-in translation model used by Shiori.
# The file is large (~1.23 GB) and is intentionally not committed to git.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
DEST_DIR="$ROOT/成为小说家吧/Resources/Models"
DEST="$DEST_DIR/Index-Translate-2B.IQ4_XS.gguf"
URL="https://huggingface.co/IndexTeam/Index-Translate-2B-GGUF/resolve/main/Index-Translate-2B.IQ4_XS.gguf"

mkdir -p "$DEST_DIR"
if [[ -f "$DEST" ]]; then
  echo "Model already exists: $DEST"
  echo "Size: $(du -h "$DEST" | cut -f1)"
  exit 0
fi

echo "Downloading Index-Translate-2B IQ4_XS (~1.23 GB)..."
curl -L --fail --progress-bar "$URL" -o "$DEST.part"
mv "$DEST.part" "$DEST"
echo "Saved to $DEST"
echo "Rebuild the app; Shiori will detect the bundled model automatically."
