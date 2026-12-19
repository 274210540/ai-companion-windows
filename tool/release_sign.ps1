param(
    [string]$PrivateKeyPath,
    [string]$PublicKeyPath,
    [string]$ReleaseBaseUrl = 'https://github.com/OWNER/REPO/releases/download',
    [string]$Channel = 'stable',
    [string]$NotesPath = '',
    [switch]$DryRun,
    [switch]$SkipBuild
)
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
Set-Location -LiteralPath $root

$sdk = if ($env:FLUTTER_ROOT) { $env:FLUTTER_ROOT } else { 'E:\AI\companion-sdk-3.50.2\flutter' }
$dart = Join-Path $sdk 'bin\dart.bat'
if (!$env:PUB_CACHE) { $env:PUB_CACHE = "$env:LOCALAPPDATA\Temp\companion-mvp-toolchain\pub-cache" }

$verMatch = Select-String -Path 'pubspec.yaml' -Pattern '^version: (\d+\.\d+\.\d+)\+(\d+)$'
if (!$verMatch) { throw 'Expected semver+build in pubspec.yaml.' }
$version = $verMatch.Matches[0].Groups[1].Value
$buildNum = [int]$verMatch.Matches[0].Groups[2].Value
$fullVer = "$version+$buildNum"
$candDir = "build/candidate-$fullVer/Release"

# Strict pipeline order: 1. Test -> 2. Build -> 3. Zip -> 4. SHA-256 -> 5. Sign -> 6. Verify -> 7. Index
if (!$SkipBuild) {
    & "$PSScriptRoot\trae.ps1" -Action test
    if ($LASTEXITCODE -ne 0) { throw 'Tests failed.' }
    & "$PSScriptRoot\trae.ps1" -Action build -Candidate
    if ($LASTEXITCODE -ne 0) { throw 'Candidate build failed.' }
}

if (!(Test-Path "$candDir/companion.exe") -or !(Test-Path "$candDir/updater.exe")) {
    throw "Missing release binaries in $candDir"
}

$distDir = 'build/release-dist'
New-Item -ItemType Directory -Force -Path $distDir | Out-Null
$zipPath = Join-Path $distDir "ai-companion-$version-win-x64.zip"
if (Test-Path $zipPath) { Remove-Item $zipPath -Force }
Add-Type -AssemblyName System.IO.Compression.FileSystem
[System.IO.Compression.ZipFile]::CreateFromDirectory((Resolve-Path $candDir).Path, (Join-Path (Resolve-Path $distDir).Path "ai-companion-$version-win-x64.zip"))
$sha256 = (Get-FileHash -Algorithm SHA256 -LiteralPath $zipPath).Hash.ToLower()
$sizeBytes = (Get-Item -LiteralPath $zipPath).Length

$notes = if ($NotesPath -and (Test-Path $NotesPath)) { Get-Content $NotesPath -Raw -Encoding UTF8 } else { "## v$version`n- Signed release build $fullVer." }
$indexPath = Join-Path $distDir 'release-index.json'
@{
    channel = $Channel
    version = $version
    build = $buildNum
    published_at = (Get-Date).ToUniversalTime().ToString('o')
    min_app_version = '0.11.0'
    schema_version = 14
    package_url = "$ReleaseBaseUrl/v$version/ai-companion-$version-win-x64.zip"
    sha256 = $sha256
    size_bytes = $sizeBytes
    notes_md = $notes
} | ConvertTo-Json -Depth 4 | Set-Content -Path $indexPath -Encoding UTF8

if (!$PrivateKeyPath -or !$PublicKeyPath) {
    if ($DryRun) {
        $tmpPriv = Join-Path $env:TEMP "astralis-ephemeral-priv-$PID.b64"
        $tmpPub = Join-Path $env:TEMP "astralis-ephemeral-pub-$PID.b64"
        try {
            & $dart run tool/ed25519_sign.dart keygen $tmpPriv $tmpPub
            & $dart run tool/ed25519_sign.dart sign $tmpPriv $indexPath
            & $dart run tool/ed25519_sign.dart verify $tmpPub $indexPath
            if ($LASTEXITCODE -ne 0) { throw 'DryRun signature verification failed.' }
            Write-Output "DRYRUN_SIGNED_OK sha256=$sha256 size=$sizeBytes"
        } finally {
            Remove-Item $tmpPriv,$tmpPub -ErrorAction SilentlyContinue
        }
        exit 0
    }
    throw 'PrivateKeyPath and PublicKeyPath are required unless -DryRun is set.'
}

& $dart run tool/ed25519_sign.dart sign $PrivateKeyPath $indexPath
& $dart run tool/ed25519_sign.dart verify $PublicKeyPath $indexPath
if ($LASTEXITCODE -ne 0) { throw 'Manifest signature verification failed.' }
Write-Output "SIGNED_RELEASE_READY $zipPath sha256=$sha256 size=$sizeBytes"
