# 校验免安装布局与 NSIS 安装器实际落盘一致：静默安装到临时目录，比对文件清单。
#
# 便携包的文件是从 target/release + bundle.resources 映射手工组装的；这里用真正的安装器兜底——
# 任何布局偏差（Tauri 升级后资源位置变了、映射理解错了）都会在这里暴露，而不是在用户机器上
# 表现为"首次启动去联网下载依赖"。
#
# usage: verify-windows-layout.ps1 -Installer <setup.exe> -Portable <DSH-Tauri-Offline dir>
param(
  [Parameter(Mandatory)] [string] $Installer,
  [Parameter(Mandatory)] [string] $Portable
)

$ErrorActionPreference = 'Stop'
# 两个根都要绝对路径：下面的相对路径靠 FullName.Substring 量出来。
$Portable = (Resolve-Path $Portable).Path
$Installer = (Resolve-Path $Installer).Path
# 便携包独有、安装器里没有的文件。
$portableOnly = @('launch.mjs', 'start.bat', '启动.bat', 'offline-build.json', 'readme-离线部署.md', 'config\providers.jsonc')
# 安装器独有。
$installerOnly = @('uninstall.exe')

$target = Join-Path $env:RUNNER_TEMP 'nsis-install'
if (Test-Path $target) { Remove-Item $target -Recurse -Force }
# 每用户安装、静默、不建快捷方式。/D= 必须是最后一个参数且不能带引号（NSIS 约定），RUNNER_TEMP 下无空格。
$process = Start-Process -FilePath $Installer -ArgumentList "/S /NS /D=$target" -Wait -PassThru
if ($process.ExitCode -ne 0) { throw "silent install failed with exit code $($process.ExitCode)" }

function Get-RelativeFiles([string] $Root) {
  $files = @(Get-ChildItem $Root -Recurse -File -Force |
    ForEach-Object { $_.FullName.Substring($Root.Length).TrimStart('\').ToLowerInvariant() })
  # Electron 分发按品牌命名（electron-rs.json 的 binary 字段）：NSIS 安装器原样保留
  # 品牌名，便携包统一归一成 electron.exe。两边语义相同，比较前按标记归一化。
  foreach ($markerFile in @(Get-ChildItem (Join-Path $Root 'runtime') -Recurse -Filter 'electron-rs.json' -File -ErrorAction SilentlyContinue)) {
    $marker = Get-Content $markerFile.FullName -Raw | ConvertFrom-Json
    if (-not $marker.binary) { continue }
    $relDir = $markerFile.DirectoryName.Substring($Root.Length).TrimStart('\')
    $branded = ($relDir + '\' + $marker.binary).ToLowerInvariant()
    $normalized = ($relDir + '\electron.exe').ToLowerInvariant()
    $files = @($files | ForEach-Object { if ($_ -eq $branded) { $normalized } else { $_ } })
  }
  $files | Sort-Object
}

$installed = Get-RelativeFiles $target | Where-Object { $_ -notin $installerOnly }
$portable = Get-RelativeFiles $Portable | Where-Object { $_ -notin $portableOnly }
$diff = Compare-Object $installed $portable
if ($diff) {
  $lines = $diff | ForEach-Object { "$($_.SideIndicator) $($_.InputObject)" }
  throw "portable layout differs from the NSIS installer (<= installer only, => portable only):`n$($lines -join "`n")"
}
Write-Host "layout verified against NSIS installer: $(@($portable).Count) files match"

# 收尾：静默卸载，别把注册表项留在 runner 上（尽力而为）。
$uninstaller = Join-Path $target 'uninstall.exe'
if (Test-Path $uninstaller) { Start-Process -FilePath $uninstaller -ArgumentList '/S' -Wait -ErrorAction SilentlyContinue }
