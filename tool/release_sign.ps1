param(
    [string]$PrivateKeyPath,
    [string]$PublicKeyPath,
    [string]$ReleaseBaseUrl = 'https://github.com/274210540/ai-companion-windows/releases/download',
    [string]$Channel = 'stable',
    [string]$MinAppVersion = '',
    [switch]$BootstrapRelease,
    [string]$UpdatePubKey = $env:ASTRALIS_UPDATE_PUBKEY,
    [string]$UpdateManifestUrl = $env:ASTRALIS_UPDATE_MANIFEST_URL,
    [string]$NotesPath = '',
    [string]$CandidateDir = '',
    [string]$OutputDir = 'build/release-dist',
    [switch]$DryRun,
    [switch]$SkipBuild
)
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
Set-Location -LiteralPath $root

$utf8NoBom = New-Object System.Text.UTF8Encoding($false)
$sdk = if ($env:FLUTTER_ROOT) { $env:FLUTTER_ROOT } else { 'E:\AI\companion-sdk-3.50.2\flutter' }
$dart = Join-Path $sdk 'bin\dart.bat'
if (-not (Test-Path -LiteralPath $dart)) { $dart = 'dart' }
if (!$env:PUB_CACHE) { $env:PUB_CACHE = "$env:LOCALAPPDATA\Temp\companion-mvp-toolchain\pub-cache" }

function Compare-Semver([string]$A, [string]$B) {
    $pa = $A.Split('.') | ForEach-Object { [int]$_ }
    $pb = $B.Split('.') | ForEach-Object { [int]$_ }
    for ($i = 0; $i -lt 3; $i++) {
        if ($pa[$i] -ne $pb[$i]) { return $pa[$i].CompareTo($pb[$i]) }
    }
    return 0
}

if ($Channel -ne 'stable' -and $Channel -ne 'beta') {
    throw "Invalid Channel (expected stable|beta): $Channel"
}

$verMatch = Select-String -Path 'pubspec.yaml' -Pattern '^version: (\d+\.\d+\.\d+)\+(\d+)$'
if (!$verMatch) { throw 'Expected semver+build in pubspec.yaml.' }
$version = $verMatch.Matches[0].Groups[1].Value
$buildNum = [int]$verMatch.Matches[0].Groups[2].Value
$fullVer = "$version+$buildNum"

$schemaMatch = Select-String -Path 'lib/store.dart' -Pattern 'static const schemaVersion = (\d+);'
if (!$schemaMatch) { throw 'Unable to determine database schema version.' }
$schemaVersion = [int]$schemaMatch.Matches[0].Groups[1].Value

$gitCommitRaw = (& git rev-parse HEAD 2>$null)
if ($LASTEXITCODE -ne 0 -or [string]::IsNullOrWhiteSpace($gitCommitRaw)) {
    throw "git rev-parse HEAD failed (exit=$LASTEXITCODE)."
}
$commitSha = $gitCommitRaw.Trim()
if ($commitSha -notmatch '^[0-9a-f]{40}$') {
    throw "git rev-parse HEAD returned invalid 40-char SHA: '$commitSha'."
}
$gitStatusOut = (& git status --porcelain 2>$null)
if ($LASTEXITCODE -ne 0) {
    throw "git status --porcelain failed (exit=$LASTEXITCODE)."
}
$gitDirty = [bool]($gitStatusOut)

$derivedPubB64 = ''
$derivedPubFp = ''

# P0 #2: Production signing strictly forbids -SkipBuild, custom -CandidateDir, dirty tree, missing manifest URL, or mismatched pubkey.
if (-not $DryRun) {
    if ($SkipBuild) { throw 'Production signing forbids -SkipBuild; build freshly from clean HEAD.' }
    if ($CandidateDir) { throw 'Production signing forbids overriding -CandidateDir.' }
    if ($gitDirty) { throw 'Production signing requires a clean git working tree (git status --porcelain is non-empty).' }
    if (-not $PrivateKeyPath -or -not $PublicKeyPath) { throw 'PrivateKeyPath and PublicKeyPath are required for production signing.' }
    if (-not (Test-Path -LiteralPath $PrivateKeyPath -PathType Leaf)) { throw "PrivateKeyPath not found: $PrivateKeyPath" }
    if (-not (Test-Path -LiteralPath $PublicKeyPath -PathType Leaf)) { throw "PublicKeyPath not found: $PublicKeyPath" }
    if ([string]::IsNullOrWhiteSpace($UpdateManifestUrl)) {
        throw 'Production signing requires -UpdateManifestUrl (HTTPS pinned update index URL).'
    }
    $mUri = $null
    if (-not [Uri]::TryCreate($UpdateManifestUrl.Trim(), [UriKind]::Absolute, [ref]$mUri) -or $mUri.Scheme -ne 'https' -or [string]::IsNullOrWhiteSpace($mUri.Host)) {
        throw "Production signing requires a valid HTTPS -UpdateManifestUrl: '$UpdateManifestUrl'."
    }
    $UpdateManifestUrl = $UpdateManifestUrl.Trim()
    $derivedPubB64 = ([System.IO.File]::ReadAllText((Resolve-Path -LiteralPath $PublicKeyPath).Path, [System.Text.Encoding]::UTF8)).TrimStart([char]0xFEFF).Trim()
    $rawPubBytes = [System.Convert]::FromBase64String($derivedPubB64)
    if ($rawPubBytes.Length -ne 32) {
        throw "PublicKeyPath must contain a 32-byte Ed25519 public key (got $($rawPubBytes.Length) bytes)."
    }
    $shaPub = [System.Security.Cryptography.SHA256]::Create()
    try {
        $derivedPubFp = ([System.BitConverter]::ToString($shaPub.ComputeHash($rawPubBytes))).Replace('-', '').ToLowerInvariant()
    } finally { $shaPub.Dispose() }
    if (-not [string]::IsNullOrWhiteSpace($UpdatePubKey) -and $UpdatePubKey.Trim() -ne $derivedPubB64) {
        throw 'Provided -UpdatePubKey does not match the Ed25519 public key in -PublicKeyPath.'
    }
    $UpdatePubKey = $derivedPubB64
}

# P1 #5: Explicit min_app_version policy separating bootstrap vs regular upgrade.
if ([string]::IsNullOrWhiteSpace($MinAppVersion)) {
    if ($BootstrapRelease -or $DryRun) {
        $MinAppVersion = $version
    } else {
        throw 'Regular release signing requires explicit -MinAppVersion (supported older version), or pass -BootstrapRelease.'
    }
}
if ($MinAppVersion -notmatch '^\d+\.\d+\.\d+$') {
    throw "Invalid MinAppVersion format (expected strict semver): $MinAppVersion"
}
if ((Compare-Semver $MinAppVersion $version) -gt 0) {
    throw "MinAppVersion ($MinAppVersion) must be <= target version ($version)."
}

$candDir = if ($CandidateDir) { $CandidateDir } else { "build/candidate-$fullVer/Release" }

if (!$SkipBuild) {
    & "$PSScriptRoot\trae.ps1" -Action test
    if ($LASTEXITCODE -ne 0) { throw 'Tests failed.' }
    $buildArgs = @{ Action = 'build'; Candidate = $true }
    if ($UpdatePubKey) { $buildArgs['UpdatePubKey'] = $UpdatePubKey }
    if ($UpdateManifestUrl) { $buildArgs['UpdateManifestUrl'] = $UpdateManifestUrl }
    & "$PSScriptRoot\trae.ps1" @buildArgs
    if ($LASTEXITCODE -ne 0) { throw 'Candidate build failed.' }
}

if (!(Test-Path -LiteralPath "$candDir/Astralis.exe") -or !(Test-Path -LiteralPath "$candDir/companion.exe") -or !(Test-Path -LiteralPath "$candDir/updater.exe")) {
    throw "Missing release binaries in $candDir"
}

$verifyArgs = @{
    ExpectedVersion   = $version
    ExpectedBuild     = $buildNum
    ExpectedSchema    = $schemaVersion
    ExpectedCommitSha = $commitSha
}
if (-not $DryRun) { $verifyArgs['RequireCleanGit'] = $true }
if ($UpdatePubKey) { $verifyArgs['ExpectedPubKeyB64'] = $UpdatePubKey }
if ($UpdateManifestUrl) { $verifyArgs['ExpectedManifestUrl'] = $UpdateManifestUrl }

# Pre-zip directory verification (checks whitelist, forbidden files, compiled metadata, PE version)
& "$PSScriptRoot\verify_release_bundle.ps1" -BundlePath $candDir -DirectoryMode @verifyArgs
if ($LASTEXITCODE -ne 0) { throw 'Pre-zip bundle directory verification failed.' }

# Double-check runtime compiled metadata emitted by companion.exe --print-build-info
$rtInfoFile = Join-Path $env:TEMP "astralis-rt-buildinfo-$PID.json"
try {
    $compFull = (Resolve-Path -LiteralPath "$candDir/companion.exe").Path
    $p = Start-Process -FilePath $compFull -ArgumentList "--print-build-info=$rtInfoFile" -WorkingDirectory (Split-Path -Parent $compFull) -Wait -PassThru -NoNewWindow
    if ($p.ExitCode -ne 0 -or !(Test-Path -LiteralPath $rtInfoFile)) {
        throw "companion.exe --print-build-info failed (exit=$($p.ExitCode))."
    }
    $rtInfo = [System.IO.File]::ReadAllText($rtInfoFile, [System.Text.Encoding]::UTF8).TrimStart([char]0xFEFF) | ConvertFrom-Json
    if ([string]$rtInfo.version -ne $version -or [int]$rtInfo.build -ne $buildNum -or [int]$rtInfo.schemaVersion -ne $schemaVersion -or [string]$rtInfo.commitSha -ne $commitSha) {
        throw "Runtime companion.exe build info mismatch: $($rtInfo | ConvertTo-Json -Compress)"
    }
    if (-not $DryRun -and [bool]$rtInfo.gitDirty) {
        throw 'Runtime companion.exe reports gitDirty=true; refusing production signing.'
    }
    $embeddedPubFp = [string]$rtInfo.updatePubKeySha256
    $embeddedUrl = [string]$rtInfo.updateManifestUrl
} finally {
    Remove-Item -LiteralPath $rtInfoFile -Force -ErrorAction SilentlyContinue
}

New-Item -ItemType Directory -Force -Path $OutputDir | Out-Null
$zipName = "Astralis-$version-Windows-x64.zip"
$zipPath = Join-Path $OutputDir $zipName
$shaFilePath = "$zipPath.sha256"
$indexPath = Join-Path $OutputDir 'release-index.json'
if (Test-Path -LiteralPath $zipPath) { Remove-Item -LiteralPath $zipPath -Force }

Add-Type -AssemblyName System.IO.Compression.FileSystem
$candResolved = (Resolve-Path -LiteralPath $candDir).Path
$distResolved = (Resolve-Path -LiteralPath $OutputDir).Path
[System.IO.Compression.ZipFile]::CreateFromDirectory(
    $candResolved,
    (Join-Path $distResolved $zipName),
    [System.IO.Compression.CompressionLevel]::Optimal,
    $false
)

$sha256 = (Get-FileHash -Algorithm SHA256 -LiteralPath $zipPath).Hash.ToLowerInvariant()
$sizeBytes = (Get-Item -LiteralPath $zipPath).Length
[System.IO.File]::WriteAllText((Join-Path $distResolved "$zipName.sha256"), "$sha256  $zipName`n", $utf8NoBom)

$notes = if ($NotesPath -and (Test-Path -LiteralPath $NotesPath)) {
    ([System.IO.File]::ReadAllText((Resolve-Path -LiteralPath $NotesPath).Path, [System.Text.Encoding]::UTF8)).TrimStart([char]0xFEFF)
} else {
    "## v$version`n- Signed release build $fullVer (Schema v$schemaVersion)."
}

$baseTrimmed = $ReleaseBaseUrl.TrimEnd('/')
$manifestObj = [ordered]@{
    channel         = $Channel
    version         = $version
    build           = $buildNum
    published_at    = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
    min_app_version = $MinAppVersion
    schema_version  = $schemaVersion
    package_url     = "$baseTrimmed/v$version/$zipName"
    sha256          = $sha256
    size_bytes      = [int64]$sizeBytes
    notes_md        = $notes
}
[System.IO.File]::WriteAllText((Join-Path $distResolved 'release-index.json'), ($manifestObj | ConvertTo-Json -Depth 4), $utf8NoBom)

function Write-Provenance([string]$SigningFp, [bool]$IsDryRun) {
    $provObj = [ordered]@{
        version                  = $version
        build                    = $buildNum
        schema_version           = $schemaVersion
        channel                  = $Channel
        min_app_version          = $MinAppVersion
        bootstrap_release        = [bool]$BootstrapRelease
        commit_sha               = $commitSha
        git_dirty                = $gitDirty
        dry_run                  = $IsDryRun
        zip_name                 = $zipName
        zip_sha256               = $sha256
        zip_size_bytes           = [int64]$sizeBytes
        package_url              = $manifestObj.package_url
        update_pubkey_sha256     = $embeddedPubFp
        update_manifest_url      = $embeddedUrl
        signing_pubkey_fp        = $SigningFp
        generated_at_utc         = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
    }
    [System.IO.File]::WriteAllText((Join-Path $distResolved 'release-provenance.json'), ($provObj | ConvertTo-Json -Depth 4), $utf8NoBom)
}

if (!$PrivateKeyPath -or !$PublicKeyPath) {
    $tmpPriv = Join-Path $env:TEMP "astralis-ephemeral-priv-$PID.b64"
    $tmpPub = Join-Path $env:TEMP "astralis-ephemeral-pub-$PID.b64"
    try {
        & $dart run tool/ed25519_sign.dart keygen $tmpPriv $tmpPub
        if ($LASTEXITCODE -ne 0) { throw 'DryRun keygen failed.' }
        $fp = (& $dart run tool/ed25519_sign.dart fingerprint $tmpPub).Trim()
        if ($LASTEXITCODE -ne 0) { throw 'DryRun fingerprint failed.' }
        & $dart run tool/ed25519_sign.dart sign $tmpPriv $indexPath
        if ($LASTEXITCODE -ne 0) { throw 'DryRun sign failed.' }
        & "$PSScriptRoot\verify_release_bundle.ps1" -BundlePath $zipPath -Sha256File $shaFilePath -IndexPath $indexPath -PublicKeyPath $tmpPub @verifyArgs
        if ($LASTEXITCODE -ne 0) { throw 'DryRun bundle verification failed.' }
        Write-Provenance -SigningFp $fp -IsDryRun $true
        Write-Output "DRYRUN_SIGNED_OK zip=$zipPath sha256=$sha256 size=$sizeBytes git_dirty=$gitDirty signing_pubkey_sha256=$fp"
    } finally {
        Remove-Item -LiteralPath $tmpPriv, $tmpPub -Force -ErrorAction SilentlyContinue
    }
    exit 0
}

$fp = (& $dart run tool/ed25519_sign.dart fingerprint $PublicKeyPath).Trim().ToLowerInvariant()
if ($LASTEXITCODE -ne 0) { throw 'Public key fingerprint failed.' }
if (-not $DryRun) {
    if ($embeddedPubFp.ToLowerInvariant() -ne $derivedPubFp -or $fp -ne $embeddedPubFp) {
        throw "Signing public key fingerprint ($fp) != embedded app.so fingerprint ($embeddedPubFp) / PublicKeyPath ($derivedPubFp)."
    }
    if ($embeddedUrl -ne $UpdateManifestUrl) {
        throw "Embedded manifest URL ($embeddedUrl) != -UpdateManifestUrl ($UpdateManifestUrl)."
    }
}
& $dart run tool/ed25519_sign.dart sign $PrivateKeyPath $indexPath
if ($LASTEXITCODE -ne 0) { throw 'Manifest signing failed.' }
& "$PSScriptRoot\verify_release_bundle.ps1" -BundlePath $zipPath -Sha256File $shaFilePath -IndexPath $indexPath -PublicKeyPath $PublicKeyPath @verifyArgs
if ($LASTEXITCODE -ne 0) { throw 'Signed release bundle verification failed.' }
Write-Provenance -SigningFp $fp -IsDryRun $false
Write-Output "SIGNED_RELEASE_READY $zipPath sha256=$sha256 size=$sizeBytes signing_pubkey_sha256=$fp"
