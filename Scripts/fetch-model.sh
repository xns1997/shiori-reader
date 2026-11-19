#!/usr/bin/env bash
# Downloads the built-in translation model used by Shiori.
# The file is large (~1.31 GB) and is intentionally not committed to git.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
DEST_DIR="$ROOT/Shiori/Resources/Models"
DEST="$DEST_DIR/Index-Translate-2B.Q4_K_M.gguf"
URL="https://huggingface.co/IndexTeam/Index-Translate-2B-GGUF/resolve/main/Index-Translate-2B.Q4_K_M.gguf"

mkdir -p "$DEST_DIR"
if [[ -f "$DEST" ]]; then
  echo "Model already exists: $DEST"
  echo "Size: $(du -h "$DEST" | cut -f1)"
  exit 0
fi

echo "Downloading Index-Translate-2B Q4_K_M (~1.31 GB)..."
curl -L --fail --progress-bar "$URL" -o "$DEST.part"
mv "$DEST.part" "$DEST"
echo "Saved to $DEST"
echo "Rebuild the app; Shiori will detect the bundled model automatically."
