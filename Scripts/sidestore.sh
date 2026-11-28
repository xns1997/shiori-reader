#!/bin/bash
#
# sidestore.sh — 把构建好的 IPA 交给 iPad 上的 SideStore 安装
#
# SideStore 支持 sidestore://install?url=<下载地址>，所以最省事的做法是：
# 在 Mac 上起一个只服务本仓库 IPA 的局域网 HTTP 服务，iPad 打开一个短网址，
# 点一下就跳进 SideStore 完成下载 + 签名 + 安装。
#
# 常用：
#   Scripts/sidestore.sh                 # 用 Build/ 下最新 IPA，起服务并打印网址
#   Scripts/sidestore.sh --build         # 先跑 release-ios.sh 构建，再起服务
#   Scripts/sidestore.sh --no-serve      # 只打印 sidestore:// 链接，不起服务
#   Scripts/sidestore.sh --ipa xxx.ipa   # 指定 IPA
#
# 与 release-ios.sh 的分工：那边负责「构建 + 校验 + 交给 Sideloadly」，
# 这边负责「构建产物 → SideStore」。装好 SideStore 后，7 天续签在设备上自己完成，
# 不再需要 Mac；本脚本只在有新构建时用。
#
set -euo pipefail

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
REPO_ROOT=$(cd "$SCRIPT_DIR/.." && pwd)

BUILD_DIR="Build"
SERVE_DIR="$BUILD_DIR/.sidestore-serve"
PORT="${PORT:-8000}"
IPA_INPUT=""
DO_BUILD=0
DO_SERVE=1
SIDESTORE_BUNDLE="com.SideStore.SideStore"

if [ -t 1 ]; then
  C_OFF=$'\033[0m'; C_BOLD=$'\033[1m'; C_DIM=$'\033[2m'
  C_GREEN=$'\033[32m'; C_YELLOW=$'\033[33m'; C_RED=$'\033[31m'
else
  C_OFF=""; C_BOLD=""; C_DIM=""; C_GREEN=""; C_YELLOW=""; C_RED=""
fi
ok()   { printf '  %s✓%s %s\n' "$C_GREEN" "$C_OFF" "$*"; }
info() { printf '  %s·%s %s\n' "$C_DIM" "$C_OFF" "$*"; }
warn() { printf '  %s!%s %s\n' "$C_YELLOW" "$C_OFF" "$*" >&2; }
die()  { printf '  %s✗%s %s\n' "$C_RED" "$C_OFF" "$1" >&2; exit "${2:-1}"; }

usage() {
  cat <<'EOF'
sidestore.sh — 把 IPA 交给 iPad 上的 SideStore 安装

用法：Scripts/sidestore.sh [选项]

  --ipa <路径>     使用指定 IPA（默认取 Build/ 下最新的）
  --build          先运行 Scripts/release-ios.sh 构建并校验
  --no-serve       只打印 sidestore:// 链接，不启动局域网服务
  --port <端口>    局域网服务端口，默认 8000
  -h, --help       显示本帮助

原理：SideStore 官方支持 sidestore://install?url=<url>，脚本用局域网 HTTP
服务把 IPA 喂给它，iPad 上点一下即可下载 + 签名 + 安装。
EOF
}

while [ $# -gt 0 ]; do
  case "$1" in
    --ipa)       IPA_INPUT=${2:-}; shift 2 || die "--ipa 缺少路径" ;;
    --build)     DO_BUILD=1; shift ;;
    --no-serve)  DO_SERVE=0; shift ;;
    --port)      PORT=${2:-}; shift 2 || die "--port 缺少端口" ;;
    -h|--help)   usage; exit 0 ;;
    *)           warn "未知参数：$1"; usage; exit 1 ;;
  esac
done

case "$PORT" in
  ''|*[!0-9]*) die "--port 需要数字" ;;
esac

cd "$REPO_ROOT" || die "无法进入仓库根目录"
mkdir -p "$BUILD_DIR"

# 1. 取 IPA
if [ "$DO_BUILD" = 1 ]; then
  printf '\n%s▶ 先构建%s\n' "$C_BOLD" "$C_OFF"
  "$SCRIPT_DIR/release-ios.sh" --no-open -y || die "构建失败" 2
fi

if [ -z "$IPA_INPUT" ]; then
  IPA_INPUT=$(ls -t "$BUILD_DIR"/*.ipa 2>/dev/null | head -1 || true)
  [ -n "$IPA_INPUT" ] || die "Build/ 下没有 IPA，先跑 Scripts/release-ios.sh 或加 --build"
fi
[ -f "$IPA_INPUT" ] || die "IPA 不存在：$IPA_INPUT"
IPA_ABS=$(cd "$(dirname "$IPA_INPUT")" && pwd)/$(basename "$IPA_INPUT")
IPA_NAME=$(basename "$IPA_ABS")
IPA_SIZE=$(awk -v b="$(wc -c < "$IPA_ABS" | tr -d ' ')" 'BEGIN{printf "%.1f", b/1048576}')

# 2. 读版本（失败不影响主流程）
VER="?"; BUILD_NUM="?"
TMP_PLIST=$(mktemp -t sidestore-plist) || true
APP_DIR=$(unzip -Z1 "$IPA_ABS" 2>/dev/null | awk -F/ '$1=="Payload" && NF==3 && $3=="Info.plist" {print $2; exit}')
if [ -n "$APP_DIR" ] && unzip -p "$IPA_ABS" "Payload/$APP_DIR/Info.plist" > "$TMP_PLIST" 2>/dev/null; then
  VER=$(plutil -extract CFBundleShortVersionString raw -o - "$TMP_PLIST" 2>/dev/null || echo "?")
  BUILD_NUM=$(plutil -extract CFBundleVersion raw -o - "$TMP_PLIST" 2>/dev/null || echo "?")
fi
rm -f "$TMP_PLIST"

# 3. 局域网地址
LAN_IP=""
for i in en0 en1 en2; do
  LAN_IP=$(ipconfig getifaddr "$i" 2>/dev/null || true)
  [ -n "$LAN_IP" ] && break
done
if [ -z "$LAN_IP" ]; then
  LAN_IP=$(route -n get default 2>/dev/null | awk '/interface:/{print $2; exit}' || true)
  [ -n "$LAN_IP" ] && LAN_IP=$(ipconfig getifaddr "$LAN_IP" 2>/dev/null || true)
fi

# 4. 设备侧检查（有设备连着才有意义，失败只提示）
if command -v xcrun >/dev/null 2>&1 && [ -n "${DEVELOPER_DIR:-}" ]; then
  if xcrun devicectl device info apps --device "$(xcrun devicectl list devices 2>/dev/null | awk '/physical/ && !/unavailable|shutdown/ {print $3; exit}')" 2>/dev/null | grep -qi "$SIDESTORE_BUNDLE"; then
    ok "iPad 上已装 SideStore"
  else
    warn "没检测到 SideStore：先用 iloader 装好并完成初始化（配对文件 + VPN）"
  fi
fi

if [ "$DO_SERVE" = 0 ]; then
  [ -n "$LAN_IP" ] || die "拿不到局域网 IP，无法生成链接"
  printf '\n%s▶ 手动安装链接%s\n' "$C_BOLD" "$C_OFF"
  printf '  sidestore://install?url=http://%s:%s/%s\n' "$LAN_IP" "$PORT" "$IPA_NAME"
  printf '\n  （这是手动模式：脚本没起服务。想让脚本起服务并给出可点的落地页，去掉 --no-serve）\n'
  exit 0
fi

[ -n "$LAN_IP" ] || die "拿不到局域网 IP：iPad 和 Mac 需要在同一 Wi-Fi"

if lsof -nP -iTCP:"$PORT" -sTCP:LISTEN >/dev/null 2>&1; then
  die "端口 $PORT 已被占用（$(lsof -nP -iTCP:"$PORT" -sTCP:LISTEN 2>/dev/null | awk 'NR==2{print $1}')），换一个：--port 8000"
fi

# 5. 准备服务目录：IPA + 落地页
rm -rf "$SERVE_DIR"
mkdir -p "$SERVE_DIR"
ln "$IPA_ABS" "$SERVE_DIR/$IPA_NAME" 2>/dev/null || cp "$IPA_ABS" "$SERVE_DIR/$IPA_NAME"

IPA_URL="http://$LAN_IP:$PORT/$IPA_NAME"
SCHEME_URL="sidestore://install?url=$IPA_URL"

cat > "$SERVE_DIR/index.html" <<HTMLEOF
<!doctype html>
<html lang="zh-CN">
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>栞 Shiori · 安装到 SideStore</title>
<style>
  :root { color-scheme: light dark; }
  body { font: 16px/1.6 -apple-system, "PingFang SC", sans-serif; margin: 0;
         padding: 48px 24px; max-width: 560px; margin-inline: auto; }
  h1 { font-size: 28px; margin: 0 0 4px; }
  .meta { color: #888; margin: 0 0 32px; }
  a.btn { display: block; text-align: center; padding: 16px; border-radius: 14px;
          background: #0a84ff; color: #fff; text-decoration: none; font-weight: 600;
          font-size: 18px; }
  a.btn:active { opacity: .8; }
  .hint { color: #888; font-size: 14px; margin-top: 24px; }
  a.alt { color: #0a84ff; font-size: 14px; }
</style>
<h1>栞 Shiori</h1>
<p class="meta">版本 ${VER}（build ${BUILD_NUM}）· ${IPA_SIZE} MB</p>
<a class="btn" href="${SCHEME_URL}">在 SideStore 中安装</a>
<p class="hint">点上面按钮会跳进 SideStore，由它下载、签名并安装。<br>
按钮没反应就先打开一次 SideStore 再回来；实在不行点下面的直链，在「文件」里保存后用 SideStore 的 + 导入。</p>
<p><a class="alt" href="${IPA_URL}">直接下载 ${IPA_NAME}</a></p>
</html>
HTMLEOF

printf '\n%s━━ 在 iPad 上操作 ━━%s\n' "$C_BOLD" "$C_OFF"
printf '  1. 确认 iPad 和这台 Mac 连的是同一个 Wi-Fi\n'
printf '  2. iPad Safari 打开： %shttp://%s:%s/%s\n' "$C_BOLD" "$LAN_IP" "$PORT" "$C_OFF"
printf '  3. 点「在 SideStore 中安装」，按 SideStore 提示确认\n'
printf '\n  直达链接（可 AirDrop 给自己）：\n  %s\n' "$SCHEME_URL"
printf '\n  %s服务已启动，Ctrl-C 结束%s\n\n' "$C_DIM" "$C_OFF"

exec python3 -m http.server "$PORT" --bind 0.0.0.0 --directory "$SERVE_DIR"
