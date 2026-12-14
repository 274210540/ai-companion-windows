param([Parameter(Mandatory=$true)][string]$Destination,[switch]$Fixture)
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
$cache=[IO.Path]::GetFullPath((Join-Path $PSScriptRoot '../../build'))
[void][IO.Directory]::CreateDirectory($cache)
$archive=Join-Path $cache 'webview2-1.0.3537.50.zip'
if(!(Test-Path -LiteralPath $archive)){
 Invoke-WebRequest -UseBasicParsing -Uri 'https://api.nuget.org/v3-flatcontainer/microsoft.web.webview2/1.0.3537.50/microsoft.web.webview2.1.0.3537.50.nupkg' -OutFile $archive
}
if((Get-FileHash -LiteralPath $archive).Hash -ne '5EA526BBD728ADDA0DA4D31219267E96460494A427E4894C4E09D9F320F4B9AA'){throw 'WebView2 SDK checksum failed.'}
Add-Type -AssemblyName System.IO.Compression.FileSystem
$package=[IO.Compression.ZipFile]::OpenRead($archive)
try {
 foreach($file in 'lib/net462/Microsoft.Web.WebView2.Core.dll','lib/net462/Microsoft.Web.WebView2.WinForms.dll','runtimes/win-x64/native/WebView2Loader.dll','LICENSE.txt','NOTICE.txt'){
   $name=[IO.Path]::GetFileName($file)
   if($file.EndsWith('.txt')){$name="WebView2-$name"}
   $target=Join-Path $Destination $name
   [IO.Compression.ZipFileExtensions]::ExtractToFile($package.GetEntry($file),$target,$true)
   if($file.StartsWith('lib/')){$refs+=$target}
 }
} finally {$package.Dispose()}
$options=@("/resource:$PSScriptRoot\Browser.js,CompanionBrowser.js")
if($Fixture){
 if((Split-Path -Leaf $Destination) -ne 'bridge-fixture'){throw 'Use an isolated fixture directory.'}
 $options+='/define:BRIDGE_TEST'
}
$sources=(Get-ChildItem -LiteralPath $PSScriptRoot -Filter '*.cs').FullName
$references=$refs | ForEach-Object { "/reference:$_" }
& "$fx\csc.exe" /nologo /target:exe /platform:x64 /optimize+ /codepage:65001 "/out:$Destination\CompanionBridge.exe" $options $references $sources
if($LASTEXITCODE -ne 0){throw 'Bridge compilation failed.'}
