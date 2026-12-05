#!/bin/bash
#
# test-hygiene.sh — enforce one test target and capture memory evidence.
#
#   Scripts/test-hygiene.sh preflight mac
#   Scripts/test-hygiene.sh preflight sim
#   Scripts/test-hygiene.sh memory [pid|process-name] [--leaks]
#
# "mac" means one Shiori.app test window and zero booted simulators.
# "sim" means one booted simulator and zero Mac Shiori test windows.
set -euo pipefail

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
REPO_ROOT=$(cd "$SCRIPT_DIR/.." && pwd)
cd "$REPO_ROOT"

if [ -z "${DEVELOPER_DIR:-}" ] && [ -d /Applications/Xcode.app/Contents/Developer ]; then
  export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
fi

usage() {
  cat <<'EOF'
用法：
  Scripts/test-hygiene.sh preflight mac|sim
  Scripts/test-hygiene.sh memory [pid|process-name] [--leaks]

preflight mac  要求 0 台已启动模拟器 + 恰好 1 个 Mac 测试窗口
preflight sim  要求恰好 1 台已启动模拟器 + 0 个 Mac 测试窗口
memory         记录 vmmap summary 与 footprint；--leaks 额外运行 leaks
EOF
}

booted_sims() {
  xcrun simctl list devices 2>/dev/null | awk '/\(Booted\)/ { count++ } END { print count + 0 }'
}

mac_apps() {
  { pgrep -f "Build/Products/Debug/Shiori.app/Contents/MacOS/Shiori" 2>/dev/null || true; } | wc -l | tr -d ' '
}

sim_apps() {
  { pgrep -f "Debug-iphonesimulator/Shiori.app/Shiori" 2>/dev/null || true; } | wc -l | tr -d ' '
}

preflight() {
  local mode=${1:-}
  local sims macs simapps
  sims=$(booted_sims)
  macs=$(mac_apps)
  simapps=$(sim_apps)

  case "$mode" in
    mac)
      [ "$sims" -eq 0 ] || {
        echo "✗ 还有 $sims 台模拟器处于 Booted。先执行：xcrun simctl shutdown all" >&2
        exit 1
      }
      [ "$macs" -eq 1 ] || {
        echo "✗ Mac 测试窗口数量应为 1，实际 $macs。先关闭旧实例，再启动一个。" >&2
        exit 1
      }
      echo "✓ 测试环境唯一：0 台模拟器，1 个 Mac 测试窗口"
      ;;
    sim)
      [ "$macs" -eq 0 ] || {
        echo "✗ 还有 $macs 个 Mac 测试窗口。先关闭它们，再运行模拟器。" >&2
        exit 1
      }
      [ "$sims" -eq 1 ] || {
        echo "✗ 已启动模拟器数量应为 1，实际 $sims。先执行：xcrun simctl shutdown all，再只启动一台。" >&2
        exit 1
      }
      [ "$simapps" -le 1 ] || {
        echo "✗ 模拟器内有 $simapps 个 Shiori 进程，关闭重复实例。" >&2
        exit 1
      }
      echo "✓ 测试环境唯一：1 台模拟器，0 个 Mac 测试窗口"
      ;;
    *)
      usage
      exit 1
      ;;
  esac
}

memory() {
  local target=${1:-Shiori}
  local leaks_flag=${2:-}
  local pid

  if [[ "$target" =~ ^[0-9]+$ ]]; then
    pid=$target
  else
    pid=$(pgrep -x "$target" | head -1 || true)
  fi
  [ -n "$pid" ] || { echo "✗ 找不到进程：$target" >&2; exit 1; }
  kill -0 "$pid" 2>/dev/null || { echo "✗ 进程不可用：$pid" >&2; exit 1; }

  mkdir -p Build/logs
  local log="Build/logs/memory-$(date +%Y%m%d-%H%M%S)-${pid}.txt"
  {
    echo "target=$target pid=$pid date=$(date '+%Y-%m-%d %H:%M:%S %Z')"
    echo
    echo "===== vmmap -summary ====="
    vmmap -summary "$pid" 2>&1
    echo
    echo "===== footprint ====="
    footprint -p "$pid" 2>&1
    if [ "$leaks_flag" = "--leaks" ]; then
      echo
      echo "===== leaks -q ====="
      leaks -q "$pid" 2>&1
    fi
  } | tee "$log"

  echo
  echo "✓ 内存记录：$log"
}

case "${1:-}" in
  preflight) shift; preflight "${1:-}" ;;
  memory) shift; memory "${@:-Shiori}" ;;
  -h|--help|help|'') usage ;;
  *) usage; exit 1 ;;
esac
