$ErrorActionPreference = 'Stop'
Set-Location (Join-Path $PSScriptRoot '..')
flutter build windows --release
if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
$release = Resolve-Path 'build/windows/x64/runner/Release'
if (!(Test-Path (Join-Path $release 'tvsi-player.exe'))) { throw 'Player executable missing' }
# Ship a static Windows FFmpeg build with DirectShow camera support.
$ffmpeg = $env:TVSI_FFMPEG_EXE
if (!$ffmpeg -and $env:ChocolateyInstall) {
    $chocoPackage = Join-Path $env:ChocolateyInstall 'lib/ffmpeg/tools'
    if (Test-Path $chocoPackage) {
        $ffmpeg = Get-ChildItem $chocoPackage -Recurse -Filter ffmpeg.exe | Select-Object -First 1 -ExpandProperty FullName
    }
}
if (!$ffmpeg) { $ffmpeg = (Get-Command ffmpeg.exe -ErrorAction Stop).Source }
Copy-Item $ffmpeg (Join-Path $release 'ffmpeg.exe') -Force
$distribution = Split-Path (Split-Path $ffmpeg -Parent) -Parent
Get-ChildItem $distribution -File -Filter 'LICENSE*' | ForEach-Object {
    Copy-Item $_.FullName (Join-Path $release ('FFmpeg-' + $_.Name)) -Force
}
$devices = & (Join-Path $release 'ffmpeg.exe') -hide_banner -devices 2>&1 | Out-String
if ($LASTEXITCODE -ne 0 -or $devices -notmatch 'dshow') { throw 'FFmpeg with DirectShow input is required' }
# Bundle the redistributable MSVC runtime alongside Flutter and libmpv.
$vswhere = Join-Path ${env:ProgramFiles(x86)} 'Microsoft Visual Studio/Installer/vswhere.exe'
$vs = & $vswhere -latest -products '*' -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath
$crt = Get-ChildItem "$vs/VC/Redist/MSVC/*/x64/Microsoft.VC*.CRT" -Directory | Sort-Object FullName -Descending | Select-Object -First 1
if (!$crt) { throw 'Visual C++ redistributable runtime missing' }
Copy-Item "$($crt.FullName)/*.dll" $release -Force
New-Item 'build/demo' -ItemType Directory -Force | Out-Null
Compress-Archive -Path "$release/*" -DestinationPath 'build/demo/tvsi-player-windows-x64.zip' -Force
Write-Output 'build/demo/tvsi-player-windows-x64.zip'
