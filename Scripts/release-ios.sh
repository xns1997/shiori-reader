#!/bin/bash
#
# release-ios.sh — 一键打包 IPA 并交给 Sideloadly 签名安装
#
# 分四段执行：
#   1. 预检    Xcode / 工程 / Sideloadly / 已缓存的 Apple ID / 已连接设备
#   2. 构建    xcodebuild archive（CODE_SIGNING_ALLOWED=NO）→ 打包 Payload/ → Build/Shiori-iOS-X.Y.Z.ipa
#   3. 校验    IPA 结构、版本号、可执行文件（ASCII 名 + Mach-O arm64）、体积、SHA-256
#   4. 交付    用 open 把 IPA 交给 Sideloadly（Sideloadly 没有 CLI，这是它唯一的对外入口）
#
# 常用：
#   Scripts/release-ios.sh                     # 构建 + 打包 + 打开 Sideloadly
#   Scripts/release-ios.sh --auto-start        # 再尝试自动点击 Start 并等待结果（实验性）
#   Scripts/release-ios.sh --renew             # 免费证书 7 天到期：复用 Build/ 最新 IPA 只重签
#   Scripts/release-ios.sh --ipa xxx.ipa       # 指定现成 IPA，跳过构建
#
# 退出码：0 成功 / 1 用法或预检失败 / 2 构建失败 / 3 产物校验失败 / 4 侧载失败
#
set -euo pipefail

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
REPO_ROOT=$(cd "$SCRIPT_DIR/.." && pwd)

PROJECT="Shiori.xcodeproj"
PBXPROJ="$PROJECT/project.xcproj"
SCHEME="Shiori"
APP_NAME="Shiori"
BUNDLE_ID_HINT="app.shiori.narou"
BUILD_DIR="Build"
ARCHIVE="$BUILD_DIR/Shiori-iOS.xcarchive"
LOG_DIR="$BUILD_DIR/logs"
TMP_DIR="$BUILD_DIR/.release-tmp"
SIDELOADLY_APP="${SIDELOADLY_APP:-/Applications/Sideloadly.app}"
SIDELOADLY_SUPPORT="$HOME/Library/Application Support/sideloadly"
SIDELOADLY_DB="$SIDELOADLY_SUPPORT/installations.db"

# 选项默认值
IPA_INPUT=""
AUTO_START=0
DO_OPEN=1
DRY_RUN=0
ASSUME_YES=0
KEEP_ARCHIVE=0
WAIT_TIMEOUT=300

# ---------- 输出 ----------
if [ -t 1 ]; then
  C_OFF=$'\033[0m'; C_BOLD=$'\033[1m'; C_DIM=$'\033[2m'
  C_RED=$'\033[31m'; C_GREEN=$'\033[32m'; C_YELLOW=$'\033[33m'; C_BLUE=$'\033[34m'
else
  C_OFF=""; C_BOLD=""; C_DIM=""; C_RED=""; C_GREEN=""; C_YELLOW=""; C_BLUE=""
fi

step() { printf '\n%s▶ %s%s\n' "$C_BOLD" "$*" "$C_OFF"; }
ok()   { printf '  %s✓%s %s\n' "$C_GREEN" "$C_OFF" "$*"; }
info() { printf '  %s·%s %s\n' "$C_DIM" "$C_OFF" "$*"; }
warn() { printf '  %s!%s %s\n' "$C_YELLOW" "$C_OFF" "$*" >&2; }
fail() { printf '  %s✗%s %s\n' "$C_RED" "$C_OFF" "$*" >&2; }

die() {
  local code=${2:-1}
  fail "$1"
  exit "$code"
}

on_error() {
  local line=$1
  fail "意外中断（第 $line 行），日志：${LOG_FILE:-无}"
  exit 1
}
trap 'on_error $LINENO' ERR

cleanup() {
  [ "$KEEP_ARCHIVE" = 1 ] || rm -rf "$TMP_DIR"
}
trap cleanup EXIT

# ---------- 用法 ----------
usage() {
  cat <<'EOF'
release-ios.sh — 打包 IPA 并交给 Sideloadly 签名安装

用法：Scripts/release-ios.sh [选项]

构建相关
  --ipa <路径>        使用现成 IPA，跳过构建（7 天到期重签时用）
  --renew             同上，自动挑选 Build/ 下最新的 .ipa
  --keep-archive      保留 xcarchive 与临时目录（排查问题时用）
  -y, --yes           覆盖已有 IPA 时不再询问（CI 用）
  -n, --dry-run       只打印将执行的命令，不落盘

Sideloadly 相关
  --no-open           只打包，不启动 Sideloadly
  --auto-start        实验性：用 AppleScript 自动点 Start 并轮询结果
                      需要「系统设置 → 隐私与安全性 → 辅助功能」授权终端
  --timeout <秒>      等待签名完成的超时，默认 300

其它
  -h, --help          显示本帮助

流程：预检 → archive → 打包 Payload → 校验 → 交给 Sideloadly
EOF
}

# ---------- 参数 ----------
while [ $# -gt 0 ]; do
  case "$1" in
    --ipa)        IPA_INPUT=${2:-}; shift 2 || die "--ipa 缺少路径" 1 ;;
    --renew)      IPA_INPUT="__latest__"; shift ;;
    --keep-archive) KEEP_ARCHIVE=1; shift ;;
    --no-open)    DO_OPEN=0; shift ;;
    --auto-start) AUTO_START=1; shift ;;
    --timeout)    WAIT_TIMEOUT=${2:-}; shift 2 || die "--timeout 缺少数值" 1 ;;
    -y|--yes)     ASSUME_YES=1; shift ;;
    -n|--dry-run) DRY_RUN=1; shift ;;
    -h|--help)    usage; exit 0 ;;
    *)            fail "未知参数：$1"; usage; exit 1 ;;
  esac
done

case "$WAIT_TIMEOUT" in
  ''|*[!0-9]*) die "--timeout 需要正整数秒" 1 ;;
esac

run() {
  if [ "$DRY_RUN" = 1 ]; then
    printf '  %s[dry-run]%s %s\n' "$C_DIM" "$C_OFF" "$*"
    return 0
  fi
  "$@"
}

confirm() {
  [ "$ASSUME_YES" = 1 ] && return 0
  [ -t 0 ] || return 1
  local reply
  printf '  %s?%s %s [y/N] ' "$C_YELLOW" "$C_OFF" "$1"
  read -r reply
  case "$reply" in y|Y|yes|YES) return 0 ;; *) return 1 ;; esac
}

# ---------- 1. 预检 ----------
require_developer_dir() {
  if [ -z "${DEVELOPER_DIR:-}" ]; then
    if [ -d /Applications/Xcode.app/Contents/Developer ]; then
      export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
      info "DEVELOPER_DIR 未设置，已自动指向 /Applications/Xcode.app"
    fi
  fi
  command -v xcodebuild >/dev/null 2>&1 || die "找不到 xcodebuild，请安装 Xcode" 1
  if ! xcodebuild -version >/dev/null 2>&1; then
    die "xcodebuild 不可用：$(xcodebuild -version 2>&1 | tail -1)
     请执行：export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
     （或在 Xcode → Settings → Locations 里选择命令行工具）" 1
  fi
  XCODE_VERSION=$(xcodebuild -version | head -1 | awk '{print $2}')
}

preflight() {
  step "1/4 预检"
  cd "$REPO_ROOT" || die "无法进入仓库根目录：$REPO_ROOT" 1
  [ -d "$PROJECT" ] || die "当前目录不是 Shiori 仓库（缺少 ${PROJECT}）" 1
  [ -f "$PBXPROJ" ] || die "缺少工程文件 $PBXPROJ" 1

  require_developer_dir
  ok "Xcode ${XCODE_VERSION}（DEVELOPER_DIR=${DEVELOPER_DIR}）"

  mkdir -p "$LOG_DIR"
  LOG_FILE="$LOG_DIR/release-$(date +%Y%m%d-%H%M%S).log"
  : > "$LOG_FILE"
  info "日志：$LOG_FILE"

  if [ -d "$SIDELOADLY_APP" ]; then
    SL_VERSION=$(defaults read "$SIDELOADLY_APP/Contents/Info.plist" CFBundleShortVersionString 2>/dev/null || echo "?")
    ok "Sideloadly ${SL_VERSION}（${SIDELOADLY_APP}）"
  else
    warn "未找到 Sideloadly：${SIDELOADLY_APP}（可用 SIDELOADLY_APP 指定路径）"
  fi
}

# 读取版本号：优先 xcodebuild（与构建实际用的一致），失败时退回解析 xcproj
read_versions() {
  local out
  out=$(xcodebuild -project "$PROJECT" -scheme "$SCHEME" \
        -destination 'generic/platform=iOS' -showBuildSettings 2>/dev/null || true)
  if [ -n "$out" ]; then
    MARKETING_VERSION=$(printf '%s\n' "$out" | awk -F' = ' '/^ *MARKETING_VERSION = /{print $2; exit}')
    CURRENT_PROJECT_VERSION=$(printf '%s\n' "$out" | awk -F' = ' '/^ *CURRENT_PROJECT_VERSION = /{print $2; exit}')
    PRODUCT_BUNDLE_IDENTIFIER=$(printf '%s\n' "$out" | awk -F' = ' '/^ *PRODUCT_BUNDLE_IDENTIFIER = /{print $2; exit}')
  fi
  if [ -z "${MARKETING_VERSION:-}" ]; then
    info "xcodebuild -showBuildSettings 不可用（可能离线），改为解析 $PBXPROJ"
    MARKETING_VERSION=$(sed -n 's/.*"MARKETING_VERSION"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' "$PBXPROJ" | head -1)
    CURRENT_PROJECT_VERSION=$(sed -n 's/.*"CURRENT_PROJECT_VERSION"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' "$PBXPROJ" | head -1)
    PRODUCT_BUNDLE_IDENTIFIER=$(sed -n 's/.*"PRODUCT_BUNDLE_IDENTIFIER"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' "$PBXPROJ" | head -1)
  fi
  [ -n "${MARKETING_VERSION:-}" ] || die "读不到 MARKETING_VERSION，工程文件结构可能已变" 1
  [ -n "${CURRENT_PROJECT_VERSION:-}" ] || die "读不到 CURRENT_PROJECT_VERSION" 1
  [ -n "${PRODUCT_BUNDLE_IDENTIFIER:-}" ] || PRODUCT_BUNDLE_IDENTIFIER="$BUNDLE_ID_HINT"
  ok "版本 $MARKETING_VERSION (build $CURRENT_PROJECT_VERSION) · Bundle ID $PRODUCT_BUNDLE_IDENTIFIER"
}

# ---------- 2. 构建与打包 ----------
build_archive() {
  step "2/4 构建（未签名 archive）"
  run rm -rf "$ARCHIVE"
  local start=$SECONDS
  if [ "$DRY_RUN" = 1 ]; then
    printf '  %s[dry-run]%s xcodebuild archive -project %s -scheme %s -configuration Release ' "$C_DIM" "$C_OFF" "$PROJECT" "$SCHEME"
    printf -- "-destination 'generic/platform=iOS' -archivePath %s CODE_SIGNING_ALLOWED=NO\n" "$ARCHIVE"
  else
    if ! xcodebuild archive \
          -project "$PROJECT" \
          -scheme "$SCHEME" \
          -configuration Release \
          -destination 'generic/platform=iOS' \
          -archivePath "$ARCHIVE" \
          CODE_SIGNING_ALLOWED=NO \
          -quiet > "$LOG_FILE" 2>&1; then
      fail "archive 失败，最后 40 行日志："
      tail -40 "$LOG_FILE" >&2
      exit 2
    fi
  fi
  ok "archive 完成（$((SECONDS - start))s）"
  if grep -qE "warning: .*unassigned children" "$LOG_FILE" 2>/dev/null; then
    warn "asset catalog 有 unassigned children 警告，检查 AppIcon"
  fi

  APP_BUNDLE="$ARCHIVE/Products/Applications/$APP_NAME.app"
  [ "$DRY_RUN" = 1 ] || [ -d "$APP_BUNDLE" ] || die "archive 里没有 $APP_NAME.app" 2
  ok "产物：$APP_BUNDLE"
}

package_ipa() {
  step "打包 IPA"
  IPA_PATH="${IPA_OUT:-$BUILD_DIR/Shiori-iOS-$MARKETING_VERSION.ipa}"
  case "$IPA_PATH" in
    /*) IPA_ABS="$IPA_PATH" ;;
    *)  IPA_ABS="$REPO_ROOT/$IPA_PATH" ;;
  esac
  if [ -f "$IPA_PATH" ] && [ "$DRY_RUN" = 0 ]; then
    if ! confirm "覆盖已存在的 $IPA_PATH ？"; then
      die "已放弃覆盖（提示：发布新版本前请把 CURRENT_PROJECT_VERSION 加 1）" 1
    fi
  fi

  run rm -rf "$TMP_DIR"
  run mkdir -p "$TMP_DIR/Payload"
  run cp -R "$APP_BUNDLE" "$TMP_DIR/Payload/"
  run find "$TMP_DIR/Payload" -name '.DS_Store' -delete
  run rm -rf "$TMP_DIR/Payload/$APP_NAME.app/_CodeSignature"

  if [ "$DRY_RUN" = 0 ]; then
    ( cd "$TMP_DIR" && zip -qry "$IPA_ABS" Payload \
        -x '*.DS_Store' -x '__MACOSX/*' ) >> "$LOG_FILE" 2>&1 \
      || die "zip 打包失败" 2
  fi
  ok "输出：$IPA_PATH"
}

# ---------- 3. 校验 ----------
verify_ipa() {
  local ipa="$1" strict="$2"
  local dir app name exe plist short build ident min_os arch bytes

  step "3/4 校验产物"
  if [ "$DRY_RUN" = 1 ]; then info "[dry-run] 跳过校验"; return 0; fi
  [ -f "$ipa" ] || die "IPA 不存在：$ipa" 3

  dir="$TMP_DIR/check"
  rm -rf "$dir"; mkdir -p "$dir"
  unzip -q "$ipa" -d "$dir" || die "IPA 解压失败（文件可能损坏）：$ipa" 3

  [ -d "$dir/Payload" ] || die "IPA 缺少顶层 Payload/" 3
  local apps
  apps=$(find "$dir/Payload" -maxdepth 1 -name '*.app' | wc -l | tr -d ' ')
  [ "$apps" = 1 ] || die "Payload/ 下的 .app 数量为 ${apps}，应为 1" 3

  app=$(find "$dir/Payload" -maxdepth 1 -name '*.app' | head -1)
  name=$(basename "$app")
  case "$name" in
    ""|.*) die "无法识别 .app 名称" 3 ;;
    *[!A-Za-z0-9._-]*) die "可执行包名「${name}」含非 ASCII 字符，Sideloadly 会报 bundle_main_missing" 3 ;;
  esac

  plist="$app/Info.plist"
  [ -f "$plist" ] || die "$name 缺少 Info.plist" 3
  exe=$(plutil -extract CFBundleExecutable raw -o - "$plist" 2>/dev/null || true)
  [ -n "$exe" ] || die "Info.plist 缺少 CFBundleExecutable" 3
  [ -f "$app/$exe" ] || die "缺少可执行文件 $name/$exe" 3

  arch=$(lipo -archs "$app/$exe" 2>/dev/null || echo "?")
  case "$arch" in *arm64*) ok "可执行文件 ${exe}（${arch}）" ;; *) die "架构异常：$arch" 3 ;; esac

  short=$(plutil -extract CFBundleShortVersionString raw -o - "$plist" 2>/dev/null || true)
  build=$(plutil -extract CFBundleVersion raw -o - "$plist" 2>/dev/null || true)
  ident=$(plutil -extract CFBundleIdentifier raw -o - "$plist" 2>/dev/null || true)
  min_os=$(plutil -extract MinimumOSVersion raw -o - "$plist" 2>/dev/null || true)

  if [ "$strict" = 1 ]; then
    [ "$short" = "$MARKETING_VERSION" ] || die "版本不符：Info.plist=${short}，工程=$MARKETING_VERSION" 3
    [ "$build" = "$CURRENT_PROJECT_VERSION" ] || die "构建号不符：Info.plist=${build}，工程=$CURRENT_PROJECT_VERSION" 3
    ok "版本 $short (build $build) 与工程一致"
  else
    if [ "$short" = "$MARKETING_VERSION" ] && [ "$build" = "$CURRENT_PROJECT_VERSION" ]; then
      ok "版本 $short (build $build) 与工程一致"
    else
      warn "IPA 版本 $short (build $build) 与工程 $MARKETING_VERSION (build $CURRENT_PROJECT_VERSION) 不一致"
    fi
  fi
  ok "Bundle ID $ident · 最低系统 iOS $min_os"

  if codesign -dv "$app" >/dev/null 2>&1; then
    info "含签名：$(codesign -dv "$app" 2>&1 | awk -F= '/^Authority=/{print $2; exit}' || true)（Sideloadly 会重新签名）"
  else
    ok "未签名（交给 Sideloadly 重签）"
  fi

  [ -f "$app/embedded.mobileprovision" ] && warn "包内已有 mobileprovision，Sideloadly 会替换"

  local junk
  junk=$(cd "$dir" && find . -name '__MACOSX' -o -name '.DS_Store' | head -3)
  [ -z "$junk" ] || warn "IPA 内有冗余文件：$junk"

  bytes=$(wc -c < "$ipa" | tr -d ' ')
  IPA_BYTES=$bytes
  ok "体积 $(awk -v b="$bytes" 'BEGIN{printf "%.1f MB", b/1048576}')"
  IPA_SHA=$(shasum -a 256 "$ipa" | awk '{print $1}')
  ok "SHA-256 ${IPA_SHA:0:16}…"
}

# ---------- Sideloadly 状态 ----------
sql() {
  [ -f "$SIDELOADLY_DB" ] || { printf ''; return 0; }
  sqlite3 "file:$SIDELOADLY_DB?mode=ro" "$1" 2>/dev/null || printf ''
}

mask_email() {
  case "$1" in
    *@*) local head=${1%%@*} tail=${1#*@}
         printf '%s***@%s' "${head:0:2}" "$tail" ;;
    *)   printf '***' ;;
  esac
}

report_cert_state() {
  local cert email epoch ttl last_err days
  cert=$(ls "$SIDELOADLY_SUPPORT"/cert-*.pem 2>/dev/null | head -1 || true)
  if [ -n "$cert" ]; then
    email=$(basename "$cert" .pem); email=${email#cert-}
    ok "已缓存 Apple ID：$(mask_email "$email")（复用证书，无需再输密码）"
  else
    warn "没有已缓存的 Apple ID：首次运行需在 Sideloadly 里登录一次"
  fi

  epoch=$(sql "select strftime('%s', coalesce(updated_at, created_at)) from installations
               where final_bundle_id like '$BUNDLE_ID_HINT%' and deleted_at is null
               order by coalesce(updated_at, created_at) desc limit 1;")
  ttl=$(sql "select ifnull(known_ttl, 7) from installations
             where final_bundle_id like '$BUNDLE_ID_HINT%' and deleted_at is null
             order by coalesce(updated_at, created_at) desc limit 1;")
  last_err=$(sql "select ifnull(last_error,'') from installations
                  where final_bundle_id like '$BUNDLE_ID_HINT%' and deleted_at is null
                  order by coalesce(updated_at, created_at) desc limit 1;")

  if [ -n "$epoch" ]; then
    [ -n "$ttl" ] || ttl=7
    days=$(( (epoch + ttl * 86400 - $(date +%s)) / 86400 ))
    local when
    when=$(date -r "$epoch" '+%Y-%m-%d %H:%M' 2>/dev/null || echo "$epoch")
    if [ "$days" -lt 0 ]; then
      warn "上次安装：${when}（${ttl} 天证书已过期 ${days#-} 天，需要重签）"
    elif [ "$days" -eq 0 ]; then
      warn "上次安装：${when}（${ttl} 天证书今天到期，尽快重签）"
    else
      ok "上次安装：${when}（${ttl} 天证书，还剩 $days 天）"
    fi
    if [ -n "$last_err" ]; then
      warn "上次记录的失败原因：$last_err"
    fi
  else
    info "Sideloadly 里还没有本 App 的安装记录"
  fi
  return 0
}

report_devices() {
  command -v xcrun >/dev/null 2>&1 || return 0
  local out count
  out=$(xcrun devicectl list devices 2>/dev/null || true)
  [ -n "$out" ] || return 0
  count=$(printf '%s\n' "$out" | awk '/physical/ && !/unavailable|shutdown|disconnected|simulated/ {c++} END{print c+0}')
  if [ "$count" -gt 0 ]; then
    ok "已连接真机 $count 台"
  else
    warn "没有检测到已连接的真机（用数据线连接，或 Sideloadly 里走 Wi-Fi）"
  fi
}

# ---------- 4. 交付给 Sideloadly ----------
accessibility_ok() {
  osascript -e 'tell application "System Events" to get name of first application process' >/dev/null 2>&1
}

auto_start() {
  osascript - "$@" <<'APPLESCRIPT' 2>/dev/null || echo "applescript-error"
on run argv
  set appName to item 1 of argv
  tell application "System Events"
    if not (exists process appName) then return "no-process"
    tell process appName
      set frontmost to true
      set deadline to (current date) + 20
      repeat
        if (count of windows) > 0 then exit repeat
        if (current date) > deadline then return "no-window"
        delay 0.5
      end repeat
      try
        set startBtn to first button of (entire contents of window 1) whose name is "Start"
      on error
        try
          set startBtn to first button of window 1 whose name is "Start"
        on error
          return "no-start-button"
        end try
      end try
      if not (enabled of startBtn) then return "start-disabled"
      click startBtn
      return "clicked"
    end tell
  end tell
end run
APPLESCRIPT
}

sideload() {
  step "4/4 交给 Sideloadly"
  if [ "$DRY_RUN" = 1 ]; then info "[dry-run] 跳过"; return 0; fi
  [ -d "$SIDELOADLY_APP" ] || die "未安装 Sideloadly（${SIDELOADLY_APP}）" 4

  report_cert_state
  report_devices

  local before_ts
  before_ts=$(sql "select ifnull(max(coalesce(updated_at, created_at)),'') from installations;")

  if [ "$DO_OPEN" = 1 ]; then
    open -a "$SIDELOADLY_APP" "$IPA_ABS" >> "$LOG_FILE" 2>&1 \
      || die "无法启动 Sideloadly" 4
    ok "已把 IPA 交给 Sideloadly"
    info "若窗口里 IPA 一栏为空，直接把 $IPA_PATH 拖进去即可（Sideloadly 无 CLI）"
  else
    info "--no-open：IPA 就绪，手动拖入 Sideloadly"
    return 0
  fi

  if [ "$AUTO_START" = 0 ]; then
    cat <<EOF

  ${C_BOLD}接下来 3 步（约 30 秒）：${C_OFF}
    1. 确认 Device 是你的 iPad/iPhone，Apple ID 已选好
    2. 点 ${C_BOLD}Start${C_OFF}，如需密码就输入（免费账号建议用 App 专用密码）
    3. 进度跑完，设备上出现「栞」图标

  想让它自动点 Start：加 --auto-start（需给终端开辅助功能权限）
EOF
    return 0
  fi

  if ! accessibility_ok; then
    warn "没有辅助功能权限，无法自动点击 Start"
    warn "授权路径：系统设置 → 隐私与安全性 → 辅助功能 → 勾选你的终端（iTerm / 终端.app）"
    info "IPA 已经在 Sideloadly 里，手动点一次 Start 即可"
    return 0
  fi

  info "尝试自动点击 Start（实验性）…"
  local result
  result=$(auto_start "Sideloadly")
  case "$result" in
    clicked) ok "已点击 Start，等待签名安装（最多 ${WAIT_TIMEOUT}s）" ;;
    start-disabled)
      warn "Start 按钮是灰的：多半是 IPA 没载入或设备没连上"
      info "请手动把 IPA 拖进窗口，确认设备出现后再点 Start"
      return 0 ;;
    no-start-button)
      warn "没找到 Start 按钮（Sideloadly 界面可能已改版）"
      info "请手动点 Start。如长期失效，请反馈 Sideloadly 版本号"
      return 0 ;;
    *)
      warn "自动点击失败：$result"
      info "请手动点 Start"
      return 0 ;;
  esac

  local waited=0 after_ts
  while [ "$waited" -lt "$WAIT_TIMEOUT" ]; do
    sleep 3; waited=$((waited + 3))
    after_ts=$(sql "select ifnull(max(coalesce(updated_at, created_at)),'') from installations;")
    [ -n "$after_ts" ] && [ "$after_ts" != "$before_ts" ] && break
  done

  if [ -z "${after_ts:-}" ] || [ "$after_ts" = "$before_ts" ]; then
    warn "等不到完成信号（可能卡在密码/双重认证，或仍在安装）"
    info "看一眼 Sideloadly 窗口；装好后重新运行本脚本可查看证书剩余天数"
    exit 4
  fi

  sleep 2
  local err
  err=$(sql "select ifnull(last_error,'') from installations
             where final_bundle_id like '$BUNDLE_ID_HINT%' and deleted_at is null
             order by coalesce(updated_at, created_at) desc limit 1;")
  if [ -n "$err" ]; then
    fail "Sideloadly 报告失败：$err"
    exit 4
  fi
  ok "签名安装完成"
  report_cert_state
}

# ---------- 主流程 ----------
main() {
  preflight
  read_versions

  local make_build=1
  if [ -n "$IPA_INPUT" ]; then
    make_build=0
    if [ "$IPA_INPUT" = "__latest__" ]; then
      IPA_INPUT=$(ls -t "$BUILD_DIR"/*.ipa 2>/dev/null | head -1 || true)
      [ -n "$IPA_INPUT" ] || die "Build/ 下没有 IPA，无法 --renew" 1
      ok "复用最新 IPA：$IPA_INPUT"
    fi
    [ -f "$IPA_INPUT" ] || die "IPA 不存在：$IPA_INPUT" 1
    IPA_PATH="$IPA_INPUT"
  fi

  [ "$DRY_RUN" = 1 ] || mkdir -p "$TMP_DIR"

  if [ "$make_build" = 1 ]; then
    build_archive
    package_ipa
    verify_ipa "$IPA_PATH" 1
  else
    step "2/4 跳过构建"
    info "使用现有 IPA：$IPA_PATH"
    verify_ipa "$IPA_PATH" 0
  fi

  IPA_ABS=$(cd "$(dirname "$IPA_PATH")" && pwd)/$(basename "$IPA_PATH")
  sideload

  # 汇总
  printf '\n%s━━ 完成 ━━%s\n' "$C_BOLD" "$C_OFF"
  printf '  产物   %s\n' "$IPA_PATH"
  printf '  版本   %s (build %s)\n' "$MARKETING_VERSION" "$CURRENT_PROJECT_VERSION"
  [ -n "${IPA_BYTES:-}" ] && printf '  体积   %s\n' "$(awk -v b="$IPA_BYTES" 'BEGIN{printf "%.1f MB", b/1048576}')"
  [ -n "${IPA_SHA:-}" ] && printf '  SHA256 %s\n' "$IPA_SHA"
  printf '  日志   %s\n' "$LOG_FILE"
  printf '\n  首次安装后记得信任证书：设置 → 通用 → VPN与设备管理 → 开发者 App\n'
}

main "$@"
