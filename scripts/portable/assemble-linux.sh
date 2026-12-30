#!/usr/bin/env bash
# 把 tauri 产出的 .deb 解包并重排为免安装布局，注入启动器与配置模板，打成 tar.gz。
#
# 为什么从 deb 解包而不是手工 cp：Tauri 在 Linux 上把资源根解析为 exe_dir/../lib/<productName>
# （本例是带空格的 "DSH Tauri"），deb 里的目录名就是权威答案，照搬最不容易错。
#
# 布局（Tauri 的 Linux resource_dir = bin/../lib/<productName>）：
#   dsh-tauri-offline/
#     bin/deepseek-harness-desktop
#     lib/<productName>/{runtime,resources,icons}
#     launch.mjs  start.sh  check-deps.sh  config/providers.jsonc  README-离线部署.md  OFFLINE-BUILD.json
#
# usage: assemble-linux.sh --deb <file.deb> --out <dist-dir> [--version X] [--dsh-tag T] [--source-ref R]
set -euo pipefail

repo="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
templates="$repo/scripts/portable/templates"
name="dsh-tauri-offline"

deb=""
out=""
version=""
dsh_tag=""
source_ref=""
while [ "$#" -gt 0 ]; do
  case "$1" in
    --deb) deb="$2"; shift 2 ;;
    --out) out="$2"; shift 2 ;;
    --version) version="$2"; shift 2 ;;
    --dsh-tag) dsh_tag="$2"; shift 2 ;;
    --source-ref) source_ref="$2"; shift 2 ;;
    *) echo "usage: $(basename "$0") --deb <file.deb> --out <dist-dir> [--version X] [--dsh-tag T] [--source-ref R]" >&2; exit 2 ;;
  esac
done
[ -f "$deb" ] || { echo "::error::--deb must point to the built .deb, got '${deb}'" >&2; exit 2; }
[ -n "$out" ] || { echo "::error::--out is required" >&2; exit 2; }
command -v dpkg-deb >/dev/null 2>&1 || { echo "::error::dpkg-deb is required to unpack the deb" >&2; exit 1; }
[ -n "$version" ] || version="$(node -p "require('$repo/package.json').version")"

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
dpkg-deb -x "$deb" "$work/root"

# 主程序：deb 装在 /usr/bin/<name>
mapfile -d '' binaries < <(find "$work/root/usr/bin" -maxdepth 1 -type f -print0)
[ "${#binaries[@]}" -eq 1 ] || { echo "::error::expected exactly one file under usr/bin, found ${#binaries[@]}" >&2; exit 1; }
binname="$(basename "${binaries[0]}")"

# 资源根：usr/lib 下含 resources/manifest.jsonc 的那个目录（Tauri 以 productName 命名）
pkglib=""
for dir in "$work/root/usr/lib"/*/; do
  if [ -f "${dir}resources/manifest.jsonc" ]; then pkglib="${dir%/}"; break; fi
done
[ -n "$pkglib" ] || { echo "::error::no usr/lib/*/resources/manifest.jsonc in the deb" >&2; exit 1; }
pkgname="$(basename "$pkglib")"
echo "deb layout: usr/bin/$binname + usr/lib/$pkgname"

stage="$work/$name"
mkdir -p "$stage/bin" "$stage/lib/$pkgname" "$stage/config"
cp -a "${binaries[0]}" "$stage/bin/$binname"
cp -a "$pkglib/." "$stage/lib/$pkgname/"
cp "$repo/scripts/portable/launch.mjs" "$stage/launch.mjs"
cp "$templates/start.sh" "$stage/start.sh"
cp "$templates/check-deps.sh" "$stage/check-deps.sh"
cp "$templates/providers.jsonc" "$stage/config/providers.jsonc"
cp "$repo/docs/OFFLINE-BUNDLE.zh.md" "$stage/README-离线部署.md"
chmod +x "$stage/start.sh" "$stage/check-deps.sh" "$stage/bin/$binname"
cat > "$stage/OFFLINE-BUILD.json" <<EOF
{
  "app": "DSH Tauri",
  "layout": "portable-tar.gz",
  "platform": "linux",
  "arch": "$(uname -m)",
  "glibcMax": "2.28",
  "version": "$version",
  "dshCoreTag": "$dsh_tag",
  "sourceRef": "$source_ref",
  "builtAt": "$(date -u +%Y-%m-%dT%H:%M:%SZ)"
}
EOF

# electron-rs 会把 electron 品牌化重命名（真名记录在 electron-rs.json 的 binary 字段，
# 应用运行时也按标记解析）。这里统一归一回 electron 并同步改写标记，与 start.sh、
# launch.mjs 的查找路径保持一致。
for triple_dir in "$stage/lib/$pkgname/runtime"/*/; do
  [ -d "$triple_dir" ] || continue
  marker="$triple_dir/electron-rs.json"
  if [ -f "$marker" ]; then
    branded="$(node -e 'const m = require(process.argv[1]); if (!m.binary) process.exit(3); process.stdout.write(m.binary)' "$marker" 2>/dev/null)" \
      || { echo "::error::electron-rs.json has no readable binary field: $marker" >&2; exit 1; }
    if [ "$branded" != "electron" ] && [ -e "$triple_dir/$branded" ]; then
      mv "$triple_dir/$branded" "$triple_dir/electron"
      node -e 'const fs = require("node:fs"); const p = process.argv[1]; const m = JSON.parse(fs.readFileSync(p, "utf8")); m.binary = "electron"; fs.writeFileSync(p, JSON.stringify(m, null, 2) + "\n")' "$marker"
      echo "electron binary normalized: $branded -> electron (in $(basename "$triple_dir"))"
    elif [ ! -e "$triple_dir/electron" ]; then
      echo "::error::marker binary is missing: $triple_dir/$branded" >&2; exit 1
    fi
  elif [ ! -e "$triple_dir/electron" ]; then
    echo "::error::no electron binary or electron-rs.json in $triple_dir" >&2; exit 1
  fi
done

# 布局断言：离线包首次启动全靠这些入口就地可用，缺一个就会被当成"依赖缺失"转去联网。
res="$stage/lib/$pkgname/resources"
for entry in "$res/manifest.jsonc" "$res/npm/bin/npm-cli.js" "$res/pnpm/bin/pnpm.cjs" "$res/dsh/core.asar"; do
  [ -e "$entry" ] || { echo "::error::bundled entry is missing: ${entry#"$stage"/}" >&2; exit 1; }
done
grep -Eq '"managedRoot":[[:space:]]*"\$Resources/' "$res/manifest.jsonc" \
  || { echo "::error::manifest.jsonc was not rewritten to \$Resources/..." >&2; exit 1; }
mapfile -d '' electrons < <(find "$stage/lib/$pkgname/runtime" -maxdepth 2 -type f -name electron -print0)
[ "${#electrons[@]}" -eq 1 ] || { echo "::error::expected exactly one runtime/<platform>-<arch>/electron, found ${#electrons[@]}" >&2; exit 1; }
[ -e "${electrons[0]%/*}/chrome-sandbox" ] || { echo "::error::chrome-sandbox is missing next to the Electron runtime" >&2; exit 1; }
echo "electron runtime: ${electrons[0]#"$stage"/}"

# 自检：用随包 Electron（Node 模式）跑一遍启动器，保证模板配置与启动器在目标运行时下可用。
DSH_PORTABLE_ROOT="$stage" DSH_HOME="$work/home" ELECTRON_RUN_AS_NODE=1 \
  "${electrons[0]}" "$stage/launch.mjs" --dry-run > "$work/selfcheck.log"
grep -q '^# 将导出的环境变量：DSH_PROVIDER_' "$work/selfcheck.log" \
  || { echo "::error::launcher self-check did not report provider env vars:" >&2; cat "$work/selfcheck.log" >&2; exit 1; }
grep -q '^- insert:' "$work/selfcheck.log" \
  || { echo "::error::launcher self-check did not render provider entries:" >&2; cat "$work/selfcheck.log" >&2; exit 1; }
echo "launcher self-check ok"

mkdir -p "$out"
archive="$out/DSH-Tauri-Offline_${version}_linux-$(uname -m).tar.gz"
tar -czf "$archive" -C "$work" "$name"
echo "portable archive: $archive ($(du -h "$archive" | cut -f1))"
