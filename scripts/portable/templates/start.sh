#!/usr/bin/env bash
# DSH Tauri 离线便携包（Linux / 银河麒麟 aarch64）启动入口。
#
#   ./start.sh                 预置 config/providers.jsonc 里的模型提供商并启动
#   ./start.sh --apply-only    只预置配置，不启动
#   ./start.sh --dry-run       打印将要写入的配置，不落盘
#   ./start.sh --foreground    前台运行，继承终端输出（看日志用）
#   ./start.sh check-deps      检查系统缺少的共享库并给出安装命令
#   ./start.sh fix-sandbox     给 chrome-sandbox 加 SUID（需要 sudo；仅在 Electron 报沙箱错误时使用）
#
# 数据目录默认 ~/.dsh，可用环境变量 DSH_HOME 覆盖。
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
say() { echo "[DSH Offline] $*"; }
die() { echo "[DSH Offline] $*" >&2; exit 1; }

case "${1:-}" in
  check-deps)
    exec bash "$root/check-deps.sh"
    ;;
  fix-sandbox)
    sandbox=""
    for candidate in "$root"/lib/*/runtime/linux-*/chrome-sandbox; do
      if [ -f "$candidate" ]; then sandbox="$candidate"; break; fi
    done
    [ -n "$sandbox" ] || die "包内没有 chrome-sandbox，无法修复。"
    if [ "$(stat -c %u "$sandbox")" = "0" ] && [ -u "$sandbox" ]; then
      say "chrome-sandbox 已是 root 所有并带 SUID，无需处理。"
      exit 0
    fi
    say "将执行（需要 sudo）：chown root:root 与 chmod 4755"
    say "  $sandbox"
    sudo chown root:root "$sandbox"
    sudo chmod 4755 "$sandbox"
    say "完成。请重新运行 ./start.sh"
    exit 0
    ;;
esac

# 随包 Electron 运行时位于 lib/<productName>/runtime/<platform>-<arch>/electron；
# 它同时是 Node 运行时，用来执行 launch.mjs，不依赖系统里有没有 Node。
electron=""
for candidate in "$root"/lib/*/runtime/linux-*/electron; do
  if [ -x "$candidate" ]; then electron="$candidate"; break; fi
done
[ -n "$electron" ] || die "找不到随包 Electron 运行时（lib/*/runtime/linux-*/electron），包可能不完整。"

binary="$root/bin/deepseek-harness-desktop"
[ -x "$binary" ] || die "找不到主程序 $binary，包可能不完整。"

export DSH_PORTABLE_ROOT="$root"
export DSH_PORTABLE_BINARY="$binary"
ELECTRON_RUN_AS_NODE=1 exec "$electron" "$root/launch.mjs" "$@"
