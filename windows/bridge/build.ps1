param([Parameter(Mandatory=$true)][string]$Destination)
$ErrorActionPreference='Stop'
$fx=Join-Path $env:WINDIR 'Microsoft.NET\Framework64\v4.0.30319'
$meta=Join-Path $env:WINDIR 'System32\WinMetadata'
$rt=(Get-ChildItem "$env:WINDIR\Microsoft.NET\assembly\GAC_MSIL\System.Runtime.WindowsRuntime\*\System.Runtime.WindowsRuntime.dll" | Select-Object -First 1).FullName
if (!$rt) {throw 'Windows Runtime support is missing.'}
[void][IO.Directory]::CreateDirectory($Destination)
$refs=@("$fx\WPF\UIAutomationClient.dll","$fx\WPF\UIAutomationTypes.dll","$fx\WPF\WindowsBase.dll","$fx\WPF\System.Speech.dll","$fx\System.Web.Extensions.dll","$fx\System.Windows.Forms.dll","$fx\System.Drawing.dll",$rt)
foreach($lib in 'System.Runtime','System.Runtime.InteropServices.WindowsRuntime','System.Threading.Tasks','System.Collections','System.IO'){
 $refs+=(Get-ChildItem "$env:WINDIR\Microsoft.NET\assembly\GAC_MSIL\$lib\*\$lib.dll" | Select-Object -First 1).FullName
}
foreach($lib in 'Foundation','Globalization','Storage','Media','Graphics','System'){
 $refs+=Join-Path $meta "Windows.$lib.winmd"
}
$sources=(Get-ChildItem -LiteralPath $PSScriptRoot -Filter '*.cs').FullName
$references=$refs | ForEach-Object { "/reference:$_" }
& "$fx\csc.exe" /nologo /target:exe /platform:x64 /optimize+ /codepage:65001 "/out:$Destination\CompanionBridge.exe" $references $sources
if($LASTEXITCODE -ne 0){throw 'Bridge compilation failed.'}
