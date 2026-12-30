# 把 tauri 编译产物按 tauri.conf.json 的 bundle.resources 映射组装为免安装布局，
# 注入启动器与配置模板，打成 zip。Windows 上 Tauri 的 resource_dir 就是主程序所在目录，
# 所以 NSIS 安装器把资源全部放在 exe 旁边，这里照搬同一映射即可。
#
# 布局：
#   DSH-Tauri-Offline/
#     deepseek-harness-desktop.exe
#     runtime/win32-x64/...          resources/{manifest.jsonc,npm,pnpm,dsh}          icons/32x32.png
#     launch.mjs  start.bat  启动.bat  config/providers.jsonc  README-离线部署.md  OFFLINE-BUILD.json
#
# usage: assemble-windows.ps1 -ReleaseDir <target/release> -SrcTauri <src-tauri> -OutDir <dist>
#                                [-Version X] [-DshTag T] [-SourceRef R]
param(
  [Parameter(Mandatory)] [string] $ReleaseDir,
  [Parameter(Mandatory)] [string] $SrcTauri,
  [Parameter(Mandatory)] [string] $OutDir,
  [string] $Version = '',
  [string] $DshTag = '',
  [string] $SourceRef = ''
)

$ErrorActionPreference = 'Stop'
$repo = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path
$templates = Join-Path $repo 'scripts\portable\templates'
$packageName = 'DSH-Tauri-Offline'
if (-not $Version) { $Version = (Get-Content (Join-Path $repo 'package.json') -Raw | ConvertFrom-Json).version }
# 后面用 FullName.Substring 量相对路径，根目录必须是绝对的。
$OutDir = [IO.Path]::GetFullPath($OutDir)

function Write-BatchFile([string] $Source, [string] $Destination) {
  # cmd.exe 解析 .bat 要求 CRLF；模板在仓库里是 LF。
  $text = [IO.File]::ReadAllText($Source) -replace "`r?`n", "`r`n"
  [IO.File]::WriteAllText($Destination, $text, [Text.Encoding]::ASCII)
}

$stage = Join-Path $OutDir "stage\$packageName"
if (Test-Path $stage) { Remove-Item $stage -Recurse -Force }
New-Item -ItemType Directory -Path $stage -Force | Out-Null

# 1. 主程序
$exe = Join-Path $ReleaseDir 'deepseek-harness-desktop.exe'
if (-not (Test-Path $exe)) { throw "main binary not found: $exe" }
Copy-Item $exe $stage

# 2. 资源：按 bundle.resources 的 映射逐项拷贝（目录 → 拷内容到目标目录；文件 → 拷到目标路径）
$conf = Get-Content (Join-Path $SrcTauri 'tauri.conf.json') -Raw | ConvertFrom-Json -AsHashtable
foreach ($source in $conf.bundle.resources.Keys) {
  $from = Join-Path $SrcTauri $source
  $to = Join-Path $stage $conf.bundle.resources[$source]
  if (Test-Path $from -PathType Container) {
    New-Item -ItemType Directory -Path $to -Force | Out-Null
    Copy-Item -Path (Join-Path $from '*') -Destination $to -Recurse -Force
  }
  elseif (Test-Path $from -PathType Leaf) {
    New-Item -ItemType Directory -Path (Split-Path $to) -Force | Out-Null
    Copy-Item $from $to -Force
  }
  else { throw "bundle.resources source is missing: $from" }
}

# 3. 启动器与模板
Copy-Item (Join-Path $repo 'scripts\portable\launch.mjs') $stage
Write-BatchFile (Join-Path $templates 'start.bat') (Join-Path $stage 'start.bat')
Copy-Item (Join-Path $stage 'start.bat') (Join-Path $stage '启动.bat')
New-Item -ItemType Directory -Path (Join-Path $stage 'config') -Force | Out-Null
Copy-Item (Join-Path $templates 'providers.jsonc') (Join-Path $stage 'config\providers.jsonc')
Copy-Item (Join-Path $repo 'docs\OFFLINE-BUNDLE.zh.md') (Join-Path $stage 'README-离线部署.md')
@{
  app = 'DSH Tauri'
  layout = 'portable-zip'
  platform = 'windows'
  arch = 'x64'
  version = $Version
  dshCoreTag = $DshTag
  sourceRef = $SourceRef
  builtAt = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
} | ConvertTo-Json | Set-Content (Join-Path $stage 'OFFLINE-BUILD.json') -Encoding utf8

# 3.5 Electron 分发经过 electron-rs 品牌化：electron.exe 已被改名为 <app_name>.exe，
# 真名记录在分发目录 electron-rs.json 的 binary 字段（应用运行时也按它解析）。
# 这里把二进制统一归一回 electron.exe 并同步改写标记，让 start.bat 的查找、
# 启动器路径与应用的 electron_binary() 三方保持一致。
$runtimeRoot = Join-Path $stage 'runtime'
if (-not (Test-Path $runtimeRoot -PathType Container)) { throw "runtime directory is missing after resources copy: $runtimeRoot" }
foreach ($tripleDir in Get-ChildItem $runtimeRoot -Directory) {
  $markerPath = Join-Path $tripleDir.FullName 'electron-rs.json'
  if (-not (Test-Path $markerPath -PathType Leaf)) { throw "electron-rs.json marker is missing in $($tripleDir.FullName)" }
  $marker = Get-Content $markerPath -Raw | ConvertFrom-Json -AsHashtable
  $binaryRel = $marker['binary']
  if (-not $binaryRel) { throw "marker has no binary field: $markerPath" }
  $branded = Join-Path $tripleDir.FullName $binaryRel
  if (-not (Test-Path $branded -PathType Leaf)) { throw "marker binary is missing: $branded" }
  $electronPath = Join-Path $tripleDir.FullName 'electron.exe'
  if ($binaryRel -ne 'electron.exe') {
    Move-Item -LiteralPath $branded -Destination $electronPath -Force
    $marker['binary'] = 'electron.exe'
    $marker | ConvertTo-Json -Depth 10 | Set-Content $markerPath -Encoding utf8
    Write-Host "electron binary normalized: $($binaryRel) -> electron.exe (in $($tripleDir.Name))"
  }
}

# 4. 布局断言：离线包首次启动全靠这些入口就地可用，缺一个就会被当成"依赖缺失"转去联网。
$res = Join-Path $stage 'resources'
foreach ($entry in @('manifest.jsonc', 'npm\bin\npm-cli.js', 'pnpm\bin\pnpm.cjs', 'dsh\core.asar')) {
  if (-not (Test-Path (Join-Path $res $entry))) { throw "bundled entry is missing: resources\$entry" }
}
if (-not (Select-String -Path (Join-Path $res 'manifest.jsonc') -Pattern '"managedRoot":\s*"\$Resources/' -Quiet)) {
  throw 'manifest.jsonc was not rewritten to $Resources/...'
}
$electron = Get-ChildItem $runtimeRoot -Recurse -Depth 1 -File -Filter 'electron.exe'
if (@($electron).Count -ne 1) {
  Write-Host '--- runtime tree (diagnostics) ---'
  Get-ChildItem $runtimeRoot | ForEach-Object {
    Write-Host "  $($_.Name)/"
    if ($_.PSIsContainer) { Get-ChildItem $_.FullName | Select-Object -First 15 | ForEach-Object { Write-Host "    $($_.Name)" } }
  }
  throw "expected exactly one runtime\<triple>\electron.exe, found $(@($electron).Count)"
}
Write-Host "electron runtime: $($electron[0].FullName.Substring($stage.Length + 1))"

# 5. 自检：用随包 Electron（Node 模式）跑一遍启动器，再用 start.bat 本身走一遍 dry-run（验证 .bat 的目录探测）。
$env:DSH_PORTABLE_ROOT = $stage
$env:DSH_HOME = Join-Path $OutDir 'selfcheck-home'
$env:ELECTRON_RUN_AS_NODE = '1'
# electron.exe 是 GUI 子系统程序：& 直接调用不等待、$LASTEXITCODE 未设置就返回。
# 输出必须接进管道（Out-String）才会同步等待进程退出并拿到退出码。
$selfcheck = (& $electron[0].FullName (Join-Path $stage 'launch.mjs') --dry-run 2>&1 | Out-String)
if ($LASTEXITCODE -ne 0) { throw "launcher self-check exited $LASTEXITCODE`n$($selfcheck)" }
if ($selfcheck -notmatch 'DSH_PROVIDER_') { throw "launcher self-check did not report provider env vars:`n$($selfcheck)" }
Remove-Item Env:ELECTRON_RUN_AS_NODE
$batCheck = (& cmd.exe /c "`"$stage\start.bat`" --dry-run" 2>&1 | Out-String)
if ($LASTEXITCODE -ne 0) { throw "start.bat dry-run exited $LASTEXITCODE`n$($batCheck)" }
if ($batCheck -notmatch '- insert:') { throw "start.bat dry-run did not render provider entries:`n$($batCheck)" }
Write-Host 'launcher self-check ok'

# 6. zip。用系统自带 bsdtar：非 ASCII 文件名带 UTF-8 标记，Explorer 解压不会乱码。
New-Item -ItemType Directory -Path $OutDir -Force | Out-Null
$zip = Join-Path $OutDir "DSH-Tauri-Offline_${Version}_win10-x64.zip"
if (Test-Path $zip) { Remove-Item $zip -Force }
& tar.exe -a -c -f $zip -C (Split-Path $stage) $packageName
if ($LASTEXITCODE -ne 0) { throw "tar.exe exited $LASTEXITCODE" }
Write-Host "portable archive: $zip ($([Math]::Round((Get-Item $zip).Length / 1MB)) MiB)"
