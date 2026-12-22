param(
    [Parameter(Mandatory=$true)][string]$BundlePath,
    [string]$Sha256File = '',
    [string]$IndexPath = '',
    [string]$PublicKeyPath = '',
    [string]$ExpectedVersion = '',
    [int]$ExpectedBuild = 0,
    [int]$ExpectedSchema = 0,
    [string]$ExpectedCommitSha = '',
    [switch]$RequireCleanGit,
    [string]$ExpectedPubKeyB64 = '',
    [string]$ExpectedManifestUrl = '',
    [switch]$DirectoryMode
)
$ErrorActionPreference = 'Stop'

# Explicit top-level runtime whitelist (P1 #9)
$allowedTopFiles = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
foreach ($n in @(
    'Astralis.exe',
    'companion.exe',
    'updater.exe',
    'CompanionBridge.exe',
    'flutter_windows.dll',
    'flutter_secure_storage_windows_plugin.dll',
    'file_selector_windows_plugin.dll',
    'sqlite3.dll',
    'WebView2Loader.dll',
    'Microsoft.Web.WebView2.Core.dll',
    'Microsoft.Web.WebView2.WinForms.dll',
    'msvcp140.dll',
    'vcruntime140.dll',
    'vcruntime140_1.dll',
    'LUCIDE-LICENSE.txt',
    'WebView2-LICENSE.txt',
    'WebView2-NOTICE.txt',
    '使用说明.md',
    'release-build-info.json'
)) { [void]$allowedTopFiles.Add($n) }

$allowedTopDirs = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
foreach ($d in @('data', 'web_ui', 'DocumentTools')) { [void]$allowedTopDirs.Add($d) }

# Required actual files (never directory placeholders) (P1 #8)
$requiredFiles = @(
    'Astralis.exe',
    'companion.exe',
    'updater.exe',
    'CompanionBridge.exe',
    'flutter_windows.dll',
    'flutter_secure_storage_windows_plugin.dll',
    'file_selector_windows_plugin.dll',
    'sqlite3.dll',
    'WebView2Loader.dll',
    'Microsoft.Web.WebView2.Core.dll',
    'Microsoft.Web.WebView2.WinForms.dll',
    'data/app.so',
    'data/icudtl.dat',
    'data/flutter_assets/NativeAssetsManifest.json',
    'web_ui/index.html',
    'DocumentTools/DocumentTools.exe',
    'DocumentTools/_internal/base_library.zip',
    'release-build-info.json'
)

$forbiddenSegments = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
foreach ($s in @(
    'userdata', 'profiles', 'backups', 'exports', 'custom_media',
    'portable.flag', 'profiles_index.json', 'update_state.json', '.env'
)) { [void]$forbiddenSegments.Add($s) }

$forbiddenSuffixPattern = '(\.sqlite3(-wal|-shm)?|\.sqlite(-wal|-shm)?|\.db(-wal|-shm)?|\.aipartner\.zip|\.key|\.pem|\.pfx|\.p12|\.b64)$'
$reservedDevices = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
foreach ($r in @(
    'CON','PRN','AUX','NUL',
    'COM1','COM2','COM3','COM4','COM5','COM6','COM7','COM8','COM9',
    'LPT1','LPT2','LPT3','LPT4','LPT5','LPT6','LPT7','LPT8','LPT9'
)) { [void]$reservedDevices.Add($r) }

$maxExtractBytes = [int64](2L * 1024L * 1024L * 1024L)
$maxEntries = 5000
$maxBuildInfoBytes = [int64](2L * 1024L * 1024L)   # 2 MB
$maxAppSoBytes = [int64](64L * 1024L * 1024L)      # 64 MB
$maxCompanionExeBytes = [int64](32L * 1024L * 1024L) # 32 MB

function Assert-SafeRelativePath([string]$RawPath, [bool]$IsDir) {
    if ([string]::IsNullOrEmpty($RawPath)) { throw 'Empty archive/bundle path.' }
    if ($RawPath.StartsWith('/') -or $RawPath.StartsWith('\')) {
        throw "Absolute path forbidden: $RawPath"
    }
    foreach ($ch in $RawPath.ToCharArray()) {
        if ([int]$ch -lt 32 -or $ch -in @('<','>',':','"','|','?','*')) {
            throw "Illegal character in path: $RawPath"
        }
    }
    $norm = $RawPath.Replace('\', '/')
    if ($IsDir) { $norm = $norm.TrimEnd('/') }
    if ([string]::IsNullOrEmpty($norm)) { throw "Invalid path: $RawPath" }
    $segs = $norm.Split('/')
    foreach ($seg in $segs) {
        if ([string]::IsNullOrEmpty($seg)) { throw "Empty path segment forbidden: $RawPath" }
        if ($seg -eq '.' -or $seg -eq '..') { throw "Traversal segment forbidden: $RawPath" }
        if ($seg.EndsWith(' ') -or $seg.EndsWith('.')) { throw "Trailing space or dot forbidden on Windows: $RawPath" }
        $baseName = ($seg -split '\.')[0]
        if ($reservedDevices.Contains($baseName)) { throw "Windows reserved device name forbidden: $RawPath" }
        if ($forbiddenSegments.Contains($seg) -or $seg.StartsWith('.env.', [System.StringComparison]::OrdinalIgnoreCase)) {
            throw "Forbidden private/userdata path segment: $RawPath"
        }
    }
    if ($norm -match $forbiddenSuffixPattern) {
        throw "Forbidden private/database/key extension: $RawPath"
    }
    # Top-level whitelist
    $top = $segs[0]
    if ($segs.Count -eq 1 -and -not $IsDir) {
        if (-not $allowedTopFiles.Contains($top)) {
            throw "Unlisted top-level file blocked by runtime whitelist: $RawPath"
        }
    } else {
        if (-not $allowedTopDirs.Contains($top)) {
            throw "Unlisted top-level directory blocked by runtime whitelist: $RawPath"
        }
    }
    return $norm
}

function Compare-Semver([string]$A, [string]$B) {
    $pa = $A.Split('.') | ForEach-Object { [int]$_ }
    $pb = $B.Split('.') | ForEach-Object { [int]$_ }
    for ($i = 0; $i -lt 3; $i++) {
        if ($pa[$i] -ne $pb[$i]) { return $pa[$i].CompareTo($pb[$i]) }
    }
    return 0
}

function Get-BytesSha256Hex([byte[]]$Bytes) {
    $sha = [System.Security.Cryptography.SHA256]::Create()
    try {
        return ([System.BitConverter]::ToString($sha.ComputeHash($Bytes))).Replace('-', '').ToLowerInvariant()
    } finally { $sha.Dispose() }
}

function Get-PubKeyFingerprintB64([string]$PubB64) {
    if ([string]::IsNullOrWhiteSpace($PubB64)) { return '' }
    $raw = [System.Convert]::FromBase64String($PubB64.Trim())
    if ($raw.Length -ne 32) { throw "Invalid Ed25519 public key length: $($raw.Length)" }
    return (Get-BytesSha256Hex $raw)
}

function Extract-AppSoMetadata([byte[]]$AppSoBytes) {
    # Scan raw ASCII bytes for ASTRALIS_META_V1|...|END
    $text = [System.Text.Encoding]::ASCII.GetString($AppSoBytes)
    $m = [regex]::Match($text, 'ASTRALIS_META_V1\|([^|\x00]*\|)*END')
    if (-not $m.Success) {
        throw 'data/app.so is missing embedded ASTRALIS_META_V1 metadata marker.'
    }
    $meta = @{}
    $inner = $m.Value.Substring('ASTRALIS_META_V1|'.Length)
    $inner = $inner.Substring(0, $inner.Length - '|END'.Length)
    foreach ($kv in $inner.Split('|')) {
        $eq = $kv.IndexOf('=')
        if ($eq -gt 0) {
            $k = $kv.Substring(0, $eq)
            $v = $kv.Substring($eq + 1)
            $meta[$k] = $v
        }
    }
    return $meta
}

function Verify-CompiledMetadata(
    [byte[]]$AppSoBytes,
    [string]$BuildInfoJson,
    [string]$CompanionExePath,
    [hashtable]$FileHashes
) {
    $meta = Extract-AppSoMetadata $AppSoBytes
    $info = $BuildInfoJson.TrimStart([char]0xFEFF) | ConvertFrom-Json

    if ($meta['ver'] -ne [string]$info.version) {
        throw "Compiled app.so version ($($meta['ver'])) != release-build-info.json ($($info.version))."
    }
    if ($meta['build'] -ne [string]$info.build) {
        throw "Compiled app.so build ($($meta['build'])) != release-build-info.json ($($info.build))."
    }
    if ($meta['schema'] -ne [string]$info.schema_version) {
        throw "Compiled app.so schema ($($meta['schema'])) != release-build-info.json ($($info.schema_version))."
    }
    if ($meta['commit'] -ne [string]$info.commit_sha) {
        throw "Compiled app.so commit ($($meta['commit'])) != release-build-info.json ($($info.commit_sha))."
    }
    $metaDirty = ($meta['dirty'] -eq 'true')
    if ($metaDirty -ne [bool]$info.git_dirty) {
        throw "Compiled app.so git_dirty ($metaDirty) != release-build-info.json ($($info.git_dirty))."
    }
    $metaPubFp = Get-PubKeyFingerprintB64 $meta['pub']
    if ($metaPubFp -ne ([string]$info.update_pubkey_sha256).ToLowerInvariant()) {
        throw "Compiled app.so pubkey fingerprint ($metaPubFp) != release-build-info.json ($($info.update_pubkey_sha256))."
    }
    if ($meta['url'] -ne [string]$info.update_manifest_url) {
        throw "Compiled app.so manifest URL ($($meta['url'])) != release-build-info.json ($($info.update_manifest_url))."
    }

    # Verify PE FileVersionInfo of companion.exe
    if ($CompanionExePath -and (Test-Path -LiteralPath $CompanionExePath -PathType Leaf)) {
        $fvi = [System.Diagnostics.FileVersionInfo]::GetVersionInfo($CompanionExePath)
        $peVer = "$($fvi.FileMajorPart).$($fvi.FileMinorPart).$($fvi.FileBuildPart)"
        if ($peVer -ne $meta['ver'] -or $fvi.FilePrivatePart -ne [int]$meta['build']) {
            throw "companion.exe PE version ($peVer+$($fvi.FilePrivatePart)) != compiled app.so ($($meta['ver'])+$($meta['build']))."
        }
    }

    # Verify COMPLETE file hash inventory recorded in release-build-info.json (P0 #2)
    if ($null -eq $info.files) {
        throw 'release-build-info.json is missing required files inventory.'
    }
    $recorded = New-Object 'System.Collections.Generic.Dictionary[string,string]' ([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($prop in $info.files.PSObject.Properties) {
        $k = $prop.Name.Replace('\', '/')
        $val = ([string]$prop.Value).ToLowerInvariant()
        if ($val -notmatch '^[0-9a-f]{64}$') {
            throw "Invalid SHA-256 hash in release-build-info.json for $k`: $val"
        }
        $recorded[$k] = $val
    }
    if ($recorded.Count -eq 0) {
        throw 'release-build-info.json files inventory must not be empty.'
    }
    foreach ($kv in $FileHashes.GetEnumerator()) {
        $k = $kv.Key
        if (-not $recorded.ContainsKey($k)) {
            throw "Bundle contains file not recorded in release-build-info.json: $k"
        }
        if ($recorded[$k] -ne $kv.Value) {
            throw "File hash mismatch vs release-build-info.json for $k ($($kv.Value) != $($recorded[$k]))."
        }
    }
    foreach ($rk in $recorded.Keys) {
        if (-not $FileHashes.ContainsKey($rk)) {
            throw "release-build-info.json references missing bundle file: $rk"
        }
    }

    # Verify caller expectations
    if ($ExpectedVersion -and $meta['ver'] -ne $ExpectedVersion) {
        throw "Compiled version ($($meta['ver'])) != ExpectedVersion ($ExpectedVersion)."
    }
    if ($ExpectedBuild -gt 0 -and [int]$meta['build'] -ne $ExpectedBuild) {
        throw "Compiled build ($($meta['build'])) != ExpectedBuild ($ExpectedBuild)."
    }
    if ($ExpectedSchema -gt 0 -and [int]$meta['schema'] -ne $ExpectedSchema) {
        throw "Compiled schema ($($meta['schema'])) != ExpectedSchema ($ExpectedSchema)."
    }
    if ($ExpectedCommitSha) {
        if ($ExpectedCommitSha -notmatch '^[0-9a-f]{40}$') {
            throw "ExpectedCommitSha must be a 40-char lowercase SHA: $ExpectedCommitSha"
        }
        if ($meta['commit'] -ne $ExpectedCommitSha) {
            throw "Compiled commit ($($meta['commit'])) != ExpectedCommitSha ($ExpectedCommitSha)."
        }
    }
    if ($RequireCleanGit) {
        if ($meta['commit'] -notmatch '^[0-9a-f]{40}$') {
            throw "Bundle commit SHA is invalid for clean release verification: $($meta['commit'])"
        }
        if ($metaDirty) {
            throw 'Bundle was compiled from a dirty git working tree; refusing clean-release verification.'
        }
    }
    if ($ExpectedPubKeyB64) {
        $expFp = Get-PubKeyFingerprintB64 $ExpectedPubKeyB64
        if ($metaPubFp -ne $expFp) {
            throw "Compiled update pubkey ($metaPubFp) != ExpectedPubKeyB64 ($expFp)."
        }
    }
    if ($ExpectedManifestUrl -and $meta['url'] -ne $ExpectedManifestUrl.Trim()) {
        throw "Compiled update manifest URL ($($meta['url'])) != ExpectedManifestUrl ($ExpectedManifestUrl)."
    }
    return $meta
}

$seenFiles = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
$seenDirs = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
$explicitDirs = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
$hasDocPythonDll = $false
$appSoBytes = $null
$buildInfoJson = $null
$fileHashes = @{}

function Register-PathNode([string]$Norm, [bool]$IsDir) {
    $parts = $Norm.Split('/')
    if ($IsDir) {
        if ($seenFiles.Contains($Norm)) { throw "Bundle file/directory collision: $Norm" }
        for ($i = 0; $i -lt $parts.Length - 1; $i++) {
            $anc = ($parts[0..$i] -join '/')
            if ($seenFiles.Contains($anc)) { throw "Bundle file collides with parent directory: $Norm" }
            [void]$seenDirs.Add($anc)
        }
        if (-not $explicitDirs.Add($Norm)) { throw "Bundle duplicate/case-colliding directory: $Norm" }
        [void]$seenDirs.Add($Norm)
    } else {
        if ($seenDirs.Contains($Norm)) { throw "Bundle directory/file collision: $Norm" }
        if (-not $seenFiles.Add($Norm)) { throw "Bundle duplicate/case-colliding file: $Norm" }
        for ($i = 0; $i -lt $parts.Length - 1; $i++) {
            $anc = ($parts[0..$i] -join '/')
            if ($seenFiles.Contains($anc)) { throw "Bundle file collides with parent directory: $Norm" }
            [void]$seenDirs.Add($anc)
        }
    }
}

if ($DirectoryMode) {
    $resolved = (Resolve-Path -LiteralPath $BundlePath).Path
    $items = Get-ChildItem -LiteralPath $resolved -Recurse -Force
    foreach ($it in $items) {
        if ($it.Attributes -band [System.IO.FileAttributes]::ReparsePoint) {
            throw "Bundle directory contains forbidden symlink/reparse point: $($it.FullName)"
        }
        $rel = $it.FullName.Substring($resolved.Length).TrimStart('\', '/').Replace('\', '/')
        $isDir = $it.PSIsContainer
        $norm = Assert-SafeRelativePath -RawPath $rel -IsDir $isDir
        Register-PathNode -Norm $norm -IsDir $isDir
        if (-not $isDir) {
            if ($norm -match '^DocumentTools/_internal/python3\d*\.dll$') { $hasDocPythonDll = $true }
            if ($norm -ieq 'release-build-info.json' -and $it.Length -gt $maxBuildInfoBytes) {
                throw "release-build-info.json exceeds 2 MB limit ($($it.Length) bytes)."
            }
            if ($norm -ieq 'data/app.so' -and $it.Length -gt $maxAppSoBytes) {
                throw "data/app.so exceeds 64 MB limit ($($it.Length) bytes)."
            }
            if ($norm -ieq 'companion.exe' -and $it.Length -gt $maxCompanionExeBytes) {
                throw "companion.exe exceeds 32 MB limit ($($it.Length) bytes)."
            }
            if ($norm -ine 'release-build-info.json') {
                $fileHashes[$norm] = (Get-FileHash -Algorithm SHA256 -LiteralPath $it.FullName).Hash.ToLowerInvariant()
            }
        }
    }
    foreach ($req in $requiredFiles) {
        if (-not $seenFiles.Contains($req)) {
            throw "Bundle directory missing required file: $req"
        }
    }
    if (-not $hasDocPythonDll) {
        throw 'Bundle directory missing DocumentTools/_internal/python3*.dll runtime.'
    }
    $appSoBytes = [System.IO.File]::ReadAllBytes((Join-Path $resolved 'data\app.so'))
    $buildInfoJson = [System.IO.File]::ReadAllText((Join-Path $resolved 'release-build-info.json'), [System.Text.Encoding]::UTF8)
    $meta = Verify-CompiledMetadata -AppSoBytes $appSoBytes -BuildInfoJson $buildInfoJson -CompanionExePath (Join-Path $resolved 'companion.exe') -FileHashes $fileHashes
    Write-Output "BUNDLE_DIR_VERIFIED $resolved files=$($seenFiles.Count) ver=$($meta['ver'])+$($meta['build']) schema=$($meta['schema']) commit=$($meta['commit']) dirty=$($meta['dirty'])"
    exit 0
}

Add-Type -AssemblyName System.IO.Compression
Add-Type -AssemblyName System.IO.Compression.FileSystem
$zipFull = (Resolve-Path -LiteralPath $BundlePath).Path
$zipFs = New-Object System.IO.FileStream($zipFull, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::Read)
$tmpCompExe = $null
try {
    $zip = New-Object System.IO.Compression.ZipArchive($zipFs, [System.IO.Compression.ZipArchiveMode]::Read, $true)
    try {
        $totalBytes = [int64]0
        $entryCount = 0
        $buf = New-Object byte[] 65536
        foreach ($e in $zip.Entries) {
            $raw = $e.FullName
            if ([string]::IsNullOrEmpty($raw)) { continue }
            $entryCount++
            if ($entryCount -gt $maxEntries) {
                throw "ZIP exceeds maximum allowed entry count ($maxEntries)."
            }
            $isDir = $raw.EndsWith('/') -or $raw.EndsWith('\')
            # Reject Unix symlink (0xA000 << 16) or Windows reparse point (0x0400)
            $unixType = (($e.ExternalAttributes -shr 16) -band 0xF000)
            $winAttr = ($e.ExternalAttributes -band 0x0400)
            if ($unixType -eq 0xA000 -or $winAttr -ne 0) {
                throw "ZIP contains forbidden symlink/reparse entry: $raw"
            }
            $norm = Assert-SafeRelativePath -RawPath $raw -IsDir $isDir
            Register-PathNode -Norm $norm -IsDir $isDir
            if ($isDir) { continue }
            if ($norm -match '^DocumentTools/_internal/python3\d*\.dll$') { $hasDocPythonDll = $true }

            # Stream entry to count ACTUAL uncompressed bytes & compute full-inventory SHA-256 (P0 #2, P1 #8)
            $needHash = ($norm -ine 'release-build-info.json')
            $keepBytes = ($norm -ieq 'data/app.so' -or $norm -ieq 'release-build-info.json')
            $extractComp = ($norm -ieq 'companion.exe')
            $entryLimit = if ($norm -ieq 'release-build-info.json') { $maxBuildInfoBytes }
                          elseif ($norm -ieq 'data/app.so') { $maxAppSoBytes }
                          elseif ($norm -ieq 'companion.exe') { $maxCompanionExeBytes }
                          else { $maxExtractBytes }
            $entryBytes = [int64]0
            $ms = if ($keepBytes) { New-Object System.IO.MemoryStream } else { $null }
            $shaAlg = if ($needHash) { [System.Security.Cryptography.SHA256]::Create() } else { $null }
            $compFs = $null
            if ($extractComp) {
                $tmpCompExe = Join-Path ([System.IO.Path]::GetTempPath()) ("astralis-verify-comp-" + [guid]::NewGuid().ToString('N') + ".exe")
                $compFs = [System.IO.File]::Create($tmpCompExe)
            }
            try {
                $es = $e.Open()
                try {
                    while (($n = $es.Read($buf, 0, $buf.Length)) -gt 0) {
                        $totalBytes += $n
                        $entryBytes += $n
                        if ($totalBytes -gt $maxExtractBytes) {
                            throw 'ZIP actual uncompressed stream exceeds 2 GB limit.'
                        }
                        if ($entryBytes -gt $entryLimit) {
                            throw "ZIP entry $norm exceeds per-file safety limit ($entryLimit bytes)."
                        }
                        if ($ms) { $ms.Write($buf, 0, $n) }
                        if ($shaAlg) { [void]$shaAlg.TransformBlock($buf, 0, $n, $null, 0) }
                        if ($compFs) { $compFs.Write($buf, 0, $n) }
                    }
                    if ($shaAlg) {
                        [void]$shaAlg.TransformFinalBlock($buf, 0, 0)
                        $fileHashes[$norm] = ([System.BitConverter]::ToString($shaAlg.Hash)).Replace('-', '').ToLowerInvariant()
                    }
                    if ($norm -ieq 'data/app.so') { $appSoBytes = $ms.ToArray() }
                    if ($norm -ieq 'release-build-info.json') { $buildInfoJson = [System.Text.Encoding]::UTF8.GetString($ms.ToArray()) }
                } finally { $es.Dispose() }
            } finally {
                if ($ms) { $ms.Dispose() }
                if ($shaAlg) { $shaAlg.Dispose() }
                if ($compFs) { $compFs.Dispose() }
            }
        }
        foreach ($req in $requiredFiles) {
            if (-not $seenFiles.Contains($req)) {
                throw "ZIP missing required file: $req"
            }
        }
        if (-not $hasDocPythonDll) {
            throw 'ZIP missing DocumentTools/_internal/python3*.dll runtime.'
        }
    } finally { $zip.Dispose() }

    $meta = Verify-CompiledMetadata -AppSoBytes $appSoBytes -BuildInfoJson $buildInfoJson -CompanionExePath $tmpCompExe -FileHashes $fileHashes

    $zipFs.Position = 0
    $shaAlgZip = [System.Security.Cryptography.SHA256]::Create()
    try {
        $actualSha = ([System.BitConverter]::ToString($shaAlgZip.ComputeHash($zipFs))).Replace('-', '').ToLowerInvariant()
    } finally { $shaAlgZip.Dispose() }
    $actualSize = $zipFs.Length
} finally {
    $zipFs.Dispose()
    if ($tmpCompExe -and (Test-Path -LiteralPath $tmpCompExe)) {
        Remove-Item -LiteralPath $tmpCompExe -Force -ErrorAction SilentlyContinue
    }
}

$zipName = [System.IO.Path]::GetFileName($zipFull)

if ($Sha256File) {
    $shaLine = ([System.IO.File]::ReadAllText((Resolve-Path -LiteralPath $Sha256File).Path, [System.Text.Encoding]::UTF8)).TrimStart([char]0xFEFF).Trim()
    if ($shaLine -notmatch '^([0-9a-fA-F]{64})\s+\*?(.+)$') {
        throw "Invalid .sha256 file format: $shaLine"
    }
    $expectedHash = $Matches[1].ToLowerInvariant()
    $expectedName = $Matches[2].Trim()
    if ($expectedHash -ne $actualSha) {
        throw "ZIP SHA-256 mismatch against $Sha256File ($actualSha != $expectedHash)"
    }
    if ($expectedName -ne $zipName) {
        throw "ZIP filename mismatch in $Sha256File ($expectedName != $zipName)"
    }
}

if ($IndexPath) {
    $idxText = ([System.IO.File]::ReadAllText((Resolve-Path -LiteralPath $IndexPath).Path, [System.Text.Encoding]::UTF8)).TrimStart([char]0xFEFF)
    $idx = $idxText | ConvertFrom-Json
    if (($idx.sha256).ToString().ToLowerInvariant() -ne $actualSha) {
        throw 'ZIP SHA-256 mismatch against release-index.json'
    }
    if ([int64]$idx.size_bytes -ne $actualSize) {
        throw "ZIP size mismatch against release-index.json ($actualSize != $($idx.size_bytes))"
    }
    if ([string]$idx.version -ne $meta['ver'] -or [int]$idx.build -ne [int]$meta['build'] -or [int]$idx.schema_version -ne [int]$meta['schema']) {
        throw "release-index.json metadata ($($idx.version)+$($idx.build) s$($idx.schema_version)) != compiled bundle ($($meta['ver'])+$($meta['build']) s$($meta['schema']))."
    }
    if ((Compare-Semver ([string]$idx.min_app_version) ([string]$idx.version)) -gt 0) {
        throw "release-index.json min_app_version ($($idx.min_app_version)) > version ($($idx.version))."
    }
    if ($idx.package_url -match '/releases/latest/') {
        throw 'release-index.json package_url must not use /releases/latest/.'
    }
    if ($PublicKeyPath) {
        $sdk = if ($env:FLUTTER_ROOT) { $env:FLUTTER_ROOT } else { 'E:\AI\companion-sdk-3.50.2\flutter' }
        $dart = Join-Path $sdk 'bin\dart.bat'
        if (-not (Test-Path -LiteralPath $dart)) {
            $dartCmd = Get-Command dart -ErrorAction SilentlyContinue
            $dart = if ($dartCmd) { $dartCmd.Source } else { '' }
        }
        if ($dart) {
            if (!$env:PUB_CACHE) { $env:PUB_CACHE = "$env:LOCALAPPDATA\Temp\companion-mvp-toolchain\pub-cache" }
            & $dart run tool/ed25519_sign.dart verify $PublicKeyPath $IndexPath
        } else {
            & node tool/ed25519_sign.mjs verify $PublicKeyPath $IndexPath
        }
        if ($LASTEXITCODE -ne 0) {
            throw 'release-index.json Ed25519 verification failed.'
        }
    }
}

Write-Output "BUNDLE_ZIP_VERIFIED $zipName sha256=$actualSha size=$actualSize ver=$($meta['ver'])+$($meta['build']) schema=$($meta['schema']) commit=$($meta['commit']) dirty=$($meta['dirty'])"
