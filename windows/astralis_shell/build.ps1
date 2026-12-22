param([Parameter(Mandatory=$true)][string]$Destination)
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$fx = Join-Path $env:WINDIR 'Microsoft.NET\Framework64\v4.0.30319'
$destPath = (Resolve-Path $Destination).Path
$coreDll = Join-Path $destPath 'Microsoft.Web.WebView2.Core.dll'
$winDll = Join-Path $destPath 'Microsoft.Web.WebView2.WinForms.dll'
if (!(Test-Path $coreDll) -or !(Test-Path $winDll)) {
    throw "Missing WebView2 DLLs in $destPath"
}
$icon = Join-Path $root 'windows\runner\resources\app_icon.ico'
$src = Join-Path $PSScriptRoot 'AstralisShell.cs'
$out = Join-Path $destPath 'Astralis.exe'
$verLine = Select-String -Path (Join-Path $root 'pubspec.yaml') -Pattern '^version: (\d+)\.(\d+)\.(\d+)\+(\d+)$'
if (!$verLine) { throw 'Expected four-part version in pubspec.yaml.' }
$m = $verLine.Matches[0].Groups
$asmVer = "$($m[1].Value).$($m[2].Value).$($m[3].Value).$($m[4].Value)"
$tmpInfo = Join-Path $env:TEMP "astralis-shell-info-$PID.cs"
@"
using System.Reflection;
[assembly: AssemblyTitle("星澜 · Astralis")]
[assembly: AssemblyProduct("星澜 · Astralis")]
[assembly: AssemblyVersion("$asmVer")]
[assembly: AssemblyFileVersion("$asmVer")]
"@ | Set-Content -Path $tmpInfo -Encoding UTF8
try {
    & "$fx\csc.exe" /nologo /target:winexe /platform:x64 /optimize+ /codepage:65001 `
        "/win32icon:$icon" `
        "/reference:$coreDll" `
        "/reference:$winDll" `
        /reference:System.Drawing.dll `
        /reference:System.Windows.Forms.dll `
        /reference:System.Net.Http.dll `
        /reference:System.Web.Extensions.dll `
        "/out:$out" $src $tmpInfo
    if ($LASTEXITCODE -ne 0) { throw "AstralisShell compilation failed ($LASTEXITCODE)" }
} finally {
    Remove-Item $tmpInfo -ErrorAction SilentlyContinue
}
Write-Output "Built $out (version $asmVer)"
