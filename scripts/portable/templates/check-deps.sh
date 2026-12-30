#!/usr/bin/env bash
# DSH Tauri 离线便携包（Linux）——系统依赖自检。
#
# 用 ldd 扫描包内全部 ELF（主程序、Electron 运行时、原生模块），列出当前系统缺少的共享库，
# 并按包管理器给出安装命令：Debian 系（麒麟桌面版 / Ubuntu）用 apt，Red Hat 系（麒麟高级服务器版 /
# CentOS / openEuler）用 dnf / yum。最后顺带报告 Electron 沙箱的两个前提。
#
# 退出码：0 = 没有缺失；1 = 有缺失的库。
set -uo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# soname → (Debian 系包名, Red Hat 系包名)。只收录 Electron / Tauri / Node 原生模块常见的依赖；
# 表外的 soname 也会列出，只是给不出精确包名。
suggest() {
  case "$1" in
    libgtk-3.so.0|libgdk-3.so.0) echo "libgtk-3-0|gtk3" ;;
    libgdk_pixbuf-2.0.so.0) echo "libgdk-pixbuf2.0-0|gdk-pixbuf2" ;;
    libpango-1.0.so.0|libpangocairo-1.0.so.0|libpangoft2-1.0.so.0) echo "libpango-1.0-0|pango" ;;
    libcairo.so.2) echo "libcairo2|cairo" ;;
    libatk-1.0.so.0) echo "libatk1.0-0|atk" ;;
    libatk-bridge-2.0.so.0) echo "libatk-bridge2.0-0|at-spi2-atk" ;;
    libatspi.so.0) echo "libatspi2.0-0|at-spi2-core" ;;
    libcups.so.2) echo "libcups2|cups-libs" ;;
    libdrm.so.2) echo "libdrm2|libdrm" ;;
    libxkbcommon.so.0) echo "libxkbcommon0|libxkbcommon" ;;
    libXcomposite.so.1) echo "libxcomposite1|libXcomposite" ;;
    libXdamage.so.1) echo "libxdamage1|libXdamage" ;;
    libXfixes.so.3) echo "libxfixes3|libXfixes" ;;
    libXrandr.so.2) echo "libxrandr2|libXrandr" ;;
    libXext.so.6) echo "libxext6|libXext" ;;
    libX11.so.6) echo "libx11-6|libX11" ;;
    libxcb.so.1) echo "libxcb1|libxcb" ;;
    libXtst.so.6) echo "libxtst6|libXtst" ;;
    libXss.so.1) echo "libxss1|libXScrnSaver" ;;
    libxshmfence.so.1) echo "libxshmfence1|libxshmfence" ;;
    libgbm.so.1) echo "libgbm1|mesa-libgbm" ;;
    libasound.so.2) echo "libasound2|alsa-lib" ;;
    libnss3.so|libnssutil3.so|libsmime3.so) echo "libnss3|nss" ;;
    libnspr4.so) echo "libnspr4|nspr" ;;
    libdbus-1.so.3) echo "libdbus-1-3|dbus-libs" ;;
    libexpat.so.1) echo "libexpat1|expat" ;;
    libglib-2.0.so.0|libgio-2.0.so.0|libgobject-2.0.so.0|libgmodule-2.0.so.0) echo "libglib2.0-0|glib2" ;;
    libudev.so.1) echo "libudev1|systemd-libs" ;;
    libssl.so.1.1|libcrypto.so.1.1) echo "libssl1.1|openssl-libs" ;;
    libnotify.so.4) echo "libnotify4|libnotify" ;;
    libappindicator3.so.1) echo "libappindicator3-1|libappindicator-gtk3" ;;
    libwayland-client.so.0|libwayland-cursor.so.0|libwayland-egl.so.1) echo "libwayland-client0|libwayland-client" ;;
    *) echo "|" ;;
  esac
}

command -v ldd >/dev/null 2>&1 || { echo "[DSH Offline] 系统里没有 ldd（binutils），无法做依赖自检。" >&2; exit 2; }

# `=()` 不能省：bash 在 set -u 下把只 declare 不赋值的数组当成未设置。
declare -A missing=()
scanned=0
while IFS= read -r -d '' file; do
  # 只看 ELF：按魔数判断，避免对 .js / .json 之类的资源调 ldd
  [ "$(head -c 4 "$file" 2>/dev/null | od -An -tx1 | tr -d ' \n')" = "7f454c46" ] || continue
  scanned=$((scanned + 1))
  while IFS= read -r soname; do
    [ -n "$soname" ] || continue
    missing["$soname"]+="${file#"$root"/}"$'\n'
  done < <(ldd "$file" 2>/dev/null | awk '/not found/ { print $1 }')
done < <(find "$root/bin" "$root/lib" -type f -print0 2>/dev/null)

if [ "${#missing[@]}" -eq 0 ]; then
  echo "[DSH Offline] 依赖自检通过：扫描了 $scanned 个 ELF 文件，没有缺失的共享库。"
else
  echo "[DSH Offline] 扫描了 $scanned 个 ELF 文件，缺少以下共享库："
  echo
  printf '%-28s %-22s %s\n' "共享库" "Debian 系包名" "Red Hat 系包名"
  deb_pkgs=()
  rpm_pkgs=()
  for soname in $(printf '%s\n' "${!missing[@]}" | sort); do
    IFS='|' read -r deb rpm <<<"$(suggest "$soname")"
    printf '%-28s %-22s %s\n' "$soname" "${deb:-(未知)}" "${rpm:-(未知)}"
    [ -n "$deb" ] && deb_pkgs+=("$deb")
    [ -n "$rpm" ] && rpm_pkgs+=("$rpm")
  done
  echo
  echo "被谁需要（前几条）："
  for soname in $(printf '%s\n' "${!missing[@]}" | sort); do
    printf '  %s <- %s\n' "$soname" "$(printf '%s' "${missing[$soname]}" | head -n 2 | tr '\n' ' ')"
  done
  echo
  if command -v apt-get >/dev/null 2>&1; then
    echo "安装（Debian 系 / 麒麟桌面版，需要 root 或 sudo）："
    [ "${#deb_pkgs[@]}" -gt 0 ] && echo "  apt install ${deb_pkgs[*]}"
  fi
  if command -v dnf >/dev/null 2>&1; then
    echo "安装（Red Hat 系 / 麒麟高级服务器版，需要 root）："
    [ "${#rpm_pkgs[@]}" -gt 0 ] && echo "  dnf install ${rpm_pkgs[*]}"
  elif command -v yum >/dev/null 2>&1; then
    echo "安装（Red Hat 系 / 麒麟高级服务器版，需要 root）："
    [ "${#rpm_pkgs[@]}" -gt 0 ] && echo "  yum install ${rpm_pkgs[*]}"
  fi
  echo "表中标为（未知）的库，可用 apt-file search <soname> 或 dnf provides \"*/<soname>\" 查包名。"
fi

echo
echo "Electron 沙箱前提（二选一即可）："
userns="$(cat /proc/sys/user/max_user_namespaces 2>/dev/null || echo '?')"
echo "  - 内核允许非特权用户命名空间：max_user_namespaces=$userns（0 表示被禁用；麒麟默认通常允许）"
if [ -r /proc/sys/kernel/unprivileged_userns_clone ]; then
  echo "  - kernel.unprivileged_userns_clone=$(cat /proc/sys/kernel/unprivileged_userns_clone)"
fi
sandbox=""
for candidate in "$root"/lib/*/runtime/linux-*/chrome-sandbox; do
  [ -f "$candidate" ] && sandbox="$candidate" && break
done
if [ -n "$sandbox" ]; then
  if [ -u "$sandbox" ]; then
    echo "  - chrome-sandbox 带 SUID root：是"
  else
    echo "  - chrome-sandbox 带 SUID root：否（需要时执行 ./start.sh fix-sandbox）"
  fi
fi

[ "${#missing[@]}" -eq 0 ]
