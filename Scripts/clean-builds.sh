#!/bin/bash
#
# clean-builds.sh — remove stale local build artifacts.
#
#   Scripts/clean-builds.sh                      # dry run
#   Scripts/clean-builds.sh --all --derived-data --apply
#   Scripts/clean-builds.sh --keep-current --apply
#
set -euo pipefail

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
REPO_ROOT=$(cd "$SCRIPT_DIR/.." && pwd)
cd "$REPO_ROOT"

PBXPROJ="Shiori.xcodeproj/project.xcproj"
VERSION=$(sed -n 's/.*"MARKETING_VERSION"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' "$PBXPROJ" | head -1)
APPLY=0
ALL=0
KEEP_CURRENT=0
DERIVED=0

usage() {
  cat <<'EOF'
用法：
  Scripts/clean-builds.sh [--all] [--keep-current] [--derived-data] [--apply]

默认 dry-run，只打印将删除的本地构建。
  --all           删除 Build/ 下全部产物（默认也是删除所有旧版本）
  --keep-current  保留当前 MARKETING_VERSION 的 IPA / macOS zip / dmg
  --derived-data  同时清理本项目 DerivedData、LlamaBridge .build / .swiftpm
  --apply         真正删除；不加只预览
EOF
}

for arg in "$@"; do
  case "$arg" in
    --all) ALL=1 ;;
    --keep-current) KEEP_CURRENT=1 ;;
    --derived-data) DERIVED=1 ;;
    --apply) APPLY=1 ;;
    -h|--help) usage; exit 0 ;;
    *) usage; exit 1 ;;
  esac
done

[ -n "$VERSION" ] || { echo "读不到 MARKETING_VERSION" >&2; exit 1; }

paths=()
if [ "$ALL" = 1 ]; then
  [ -d "$REPO_ROOT/Build" ] && paths+=("$REPO_ROOT/Build")
else
  if [ -d "$REPO_ROOT/Build" ]; then
    while IFS= read -r -d '' path; do
      base=$(basename "$path")
      if [ "$KEEP_CURRENT" = 1 ]; then
        case "$base" in
          "Shiori-iOS-$VERSION.ipa"|"Shiori-macOS-$VERSION.zip"|"Shiori-macOS-$VERSION.dmg") continue ;;
        esac
      fi
      paths+=("$path")
    done < <(find "$REPO_ROOT/Build" -mindepth 1 -maxdepth 1 -print0)
  fi
fi

if [ "$DERIVED" = 1 ]; then
  while IFS= read -r -d '' path; do
    paths+=("$path")
  done < <(find "$HOME/Library/Developer/Xcode/DerivedData" -maxdepth 1 -type d -name 'Shiori-*' -print0 2>/dev/null)
  [ -d "$REPO_ROOT/Packages/LlamaBridge/.build" ] && paths+=("$REPO_ROOT/Packages/LlamaBridge/.build")
  [ -d "$REPO_ROOT/Packages/LlamaBridge/.swiftpm" ] && paths+=("$REPO_ROOT/Packages/LlamaBridge/.swiftpm")
fi

if [ "${#paths[@]}" -eq 0 ]; then
  echo "✓ 没有需要清理的本地构建"
  exit 0
fi

echo "当前版本：$VERSION"
echo "将清理："
TOTAL=0
for path in "${paths[@]}"; do
  [ -e "$path" ] || continue
  size=$(du -sh "$path" 2>/dev/null | awk '{print $1}')
  printf '  %-8s %s\n' "${size:-?}" "$path"
done

if [ "$APPLY" = 0 ]; then
  echo
  echo "dry-run：加 --apply 执行删除。"
  exit 0
fi

for path in "${paths[@]}"; do
  case "$path" in
    "$REPO_ROOT/Build"|"$REPO_ROOT/Build/"*|"$HOME/Library/Developer/Xcode/DerivedData/Shiori-"*|"$REPO_ROOT/Packages/LlamaBridge/.build"|"$REPO_ROOT/Packages/LlamaBridge/.swiftpm")
      rm -rf -- "$path"
      ;;
    *)
      echo "拒绝删除未授权路径：$path" >&2
      exit 1
      ;;
  esac
done

mkdir -p Build
echo "✓ 本地旧构建已清理"
