param([Parameter(Mandatory=$true)][string]$Destination)
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$fx = Join-Path $env:WINDIR 'Microsoft.NET\Framework64\v4.0.30319'
$destPath = (Resolve-Path $Destination).Path
$verLine = Select-String -Path (Join-Path $root 'pubspec.yaml') -Pattern '^version: (\d+)\.(\d+)\.(\d+)\+(\d+)$'
if (!$verLine) { throw 'Expected four-part version in pubspec.yaml.' }
$m = $verLine.Matches[0].Groups
$asmVer = "$($m[1].Value).$($m[2].Value).$($m[3].Value).$($m[4].Value)"
$tmpInfo = Join-Path $env:TEMP "astralis-updater-info-$PID.cs"
@"
using System.Reflection;
[assembly: AssemblyTitle("Astralis Updater")]
[assembly: AssemblyProduct("星澜 · Astralis")]
[assembly: AssemblyVersion("$asmVer")]
[assembly: AssemblyFileVersion("$asmVer")]
"@ | Set-Content -Path $tmpInfo -Encoding UTF8

$src = Join-Path $PSScriptRoot 'Updater.cs'
$out = Join-Path $destPath 'updater.exe'
$icon = Join-Path $root 'windows\runner\resources\app_icon.ico'
try {
    & "$fx\csc.exe" /nologo /target:exe /platform:x64 /optimize+ /codepage:65001 `
        "/win32icon:$icon" `
        /reference:System.IO.Compression.dll `
        /reference:System.IO.Compression.FileSystem.dll `
        /reference:System.Web.Extensions.dll `
        "/out:$out" $src $tmpInfo
    if ($LASTEXITCODE -ne 0) { throw "Updater compilation failed ($LASTEXITCODE)" }
} finally {
    Remove-Item $tmpInfo -ErrorAction SilentlyContinue
}
Write-Output "Built $out (version $asmVer)"
