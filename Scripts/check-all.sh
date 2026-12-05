#!/bin/bash
#
# check-all.sh — default pre-push checks for Shiori.
#
#   Scripts/check-all.sh                 # static + macOS/iOS builds
#   Scripts/check-all.sh --skip-build    # fast static checks only
#
set -euo pipefail

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
REPO_ROOT=$(cd "$SCRIPT_DIR/.." && pwd)
cd "$REPO_ROOT"

if [ -z "${DEVELOPER_DIR:-}" ] && [ -d /Applications/Xcode.app/Contents/Developer ]; then
  export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
fi

SKIP_BUILD=0
case "${1:-}" in
  --skip-build) SKIP_BUILD=1 ;;
  -h|--help)
    cat <<'EOF'
用法：Scripts/check-all.sh [--skip-build]
默认执行静态检查 + macOS / iOS 构建；--skip-build 只做静态检查。
EOF
    exit 0
    ;;
  '') ;;
  *) echo "未知参数：$1" >&2; exit 1 ;;
esac

fail=0
step() { printf '\n▶ %s\n' "$*"; }
ok() { printf '  ✓ %s\n' "$*"; }
bad() { printf '  ✗ %s\n' "$*" >&2; fail=1; }

step "空白与补丁完整性"
if git diff --check; then ok "git diff --check"; else bad "git diff --check"; fi

step "版本 / 许可证 / 文档引用"
if python3 - "$REPO_ROOT" <<'PY'
from pathlib import Path
import re, sys

root = Path(sys.argv[1])
errors = []

pbx = (root / "Shiori.xcodeproj/project.xcproj").read_text()
version = re.search(r'"MARKETING_VERSION"\s*:\s*"([^"]+)"', pbx)
build = re.search(r'"CURRENT_PROJECT_VERSION"\s*:\s*"([^"]+)"', pbx)
if not version or not build:
    errors.append("缺少 MARKETING_VERSION / CURRENT_PROJECT_VERSION")
else:
    print(f"  · 版本 {version.group(1)} ({build.group(1)})")

for rel in [
    "Shiori/Resources/Licenses/Apache-2.0.txt",
    "Shiori/Resources/Licenses/llama.cpp-MIT.txt",
    "Licenses/Apache-2.0.txt",
    "Licenses/llama.cpp-MIT.txt",
    "THIRD_PARTY_NOTICES.md",
]:
    if not (root / rel).is_file():
        errors.append(f"缺少第三方文件：{rel}")

markdown = [root / "README.md"] + sorted((root / "wiki").glob("*.md"))
image_re = re.compile(r"!\[[^\]]*\]\(([^)]+)\)")
for md in markdown:
    if not md.is_file():
        continue
    for target in image_re.findall(md.read_text()):
        target = target.split()[0].strip("<>")
        if target.startswith(("http://", "https://", "data:")):
            continue
        if not (md.parent / target).is_file():
            errors.append(f"失效图片引用：{md.relative_to(root)} -> {target}")

if errors:
    for e in errors:
        print(f"  ✗ {e}", file=sys.stderr)
    sys.exit(1)
print(f"  · 已检查 {len(markdown)} 个 Markdown 文件与许可证资源")
PY
then
  ok "版本、许可证与图片引用"
else
  bad "版本、许可证或图片引用"
fi

step "工作区状态"
git status --short || true
ok "已打印 git status；提交前请确认没有应忽略的生成物"

if [ "$SKIP_BUILD" = 0 ]; then
  step "macOS 构建"
  if xcodebuild -project Shiori.xcodeproj -scheme Shiori -destination 'platform=macOS' build 2>&1 | grep -E "error:|BUILD" | tail -3; then
    ok "macOS BUILD"
  else
    bad "macOS 构建失败"
  fi

  step "iOS 构建"
  if xcodebuild -project Shiori.xcodeproj -scheme Shiori -destination 'generic/platform=iOS' CODE_SIGNING_ALLOWED=NO build 2>&1 | grep -E "error:|BUILD" | tail -3; then
    ok "iOS BUILD"
  else
    bad "iOS 构建失败"
  fi
else
  echo "  · 已跳过双平台构建（--skip-build）"
fi

if [ "$fail" -ne 0 ]; then
  echo
  echo "✗ 检查失败，不要 push。" >&2
  exit 1
fi

echo
echo "✓ 默认检查通过。"
echo "  涉及 UI / 列表 / 图片 / 模型 / 缓存时，继续运行："
echo "    Scripts/test-hygiene.sh preflight mac|sim"
echo "    Scripts/test-hygiene.sh memory <pid>"
echo "    Instruments Allocations + Leaks"
