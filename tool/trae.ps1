param(
    [ValidateSet('run', 'build', 'test')][string]$Action = 'build',
    [switch]$Candidate,
    [switch]$NoPubGet,
    [string]$UpdatePubKey = $env:ASTRALIS_UPDATE_PUBKEY,
    [string]$UpdateManifestUrl = $env:ASTRALIS_UPDATE_MANIFEST_URL
)
$ErrorActionPreference = 'Stop'
Set-Location -LiteralPath (Split-Path -Parent $PSScriptRoot)

$sdk = $env:FLUTTER_ROOT
if (!$sdk) { $sdk = 'E:\AI\companion-sdk-3.50.2\flutter' }
$cache = "$sdk\bin\cache"
$engine = "$cache\artifacts\engine"
$flutter = "$sdk\bin\flutter.bat"
$env:Path = "$sdk\bin;D:\mingw64\bin;$env:Path"
if (!$env:PUB_CACHE) {
    $env:PUB_CACHE = "$env:LOCALAPPDATA\Temp\companion-mvp-toolchain\pub-cache"
}

function Invoke-BuildStep([string]$Program) {
    & $Program @args
    if ($LASTEXITCODE -ne 0) { throw "$Program failed ($LASTEXITCODE)" }
}

if (-not $NoPubGet) {
    Invoke-BuildStep $flutter --no-version-check pub get --offline
}
if ($Action -eq 'test') {
    Invoke-BuildStep $flutter analyze --no-pub
    Invoke-BuildStep $flutter test --no-pub --reporter expanded
    exit 0
}

# Reuse the two prebuilt Windows plugins and the runtime DLLs from the installed release.
# Rebuild these with MSVC before changing Flutter or native plugin versions.
$base = 'build/windows/x64/runner/Release'
$version = Select-String -Path pubspec.yaml -Pattern '^version: (\d+)\.(\d+)\.(\d+)\+(\d+)$'
if (!$version) { throw 'Expected a four-part version in pubspec.yaml.' }
$parts = $version.Matches[0].Groups
$out = if ($Candidate) { "build/candidate-$($parts[0].Value.Substring(9))" } else { 'build/trae' }
$dest = "$out/Release"
if (!(Test-Path "$base/companion.exe")) { throw "Missing runtime in $base. See README.md." }
if ((Get-FileHash "$base/flutter_windows.dll").Hash -ne (Get-FileHash "$engine/windows-x64-release/flutter_windows.dll").Hash) {
    throw 'The installed runtime and Flutter SDK do not match.'
}
if ($Action -eq 'run' -and (Get-Process companion -ErrorAction SilentlyContinue)) {
    throw 'Close the running AI companion before launching the TRAE build.'
}
New-Item -ItemType Directory -Force -Path "$dest/data/flutter_assets" | Out-Null

# Flutter test compiles the shaders and asset manifests without invoking Visual Studio.
Invoke-BuildStep $flutter test --no-pub --reporter expanded
$registrant = ([Uri](Resolve-Path '.dart_tool/flutter_build/dart_plugin_registrant.dart').Path).AbsoluteUri
$gitCommitRaw = (& git rev-parse HEAD 2>$null)
if ($LASTEXITCODE -ne 0 -or [string]::IsNullOrWhiteSpace($gitCommitRaw)) {
    throw "git rev-parse HEAD failed (exit=$LASTEXITCODE)."
}
$gitCommit = $gitCommitRaw.Trim()
if ($gitCommit -notmatch '^[0-9a-f]{40}$') {
    throw "git rev-parse HEAD returned invalid 40-char SHA: '$gitCommit'."
}
$gitStatusOut = (& git status --porcelain 2>$null)
if ($LASTEXITCODE -ne 0) {
    throw "git status --porcelain failed (exit=$LASTEXITCODE)."
}
$gitDirty = [bool]($gitStatusOut)
$gitDirtyStr = if ($gitDirty) { 'true' } else { 'false' }
$dartDefines = @(
    "-DASTRALIS_BUILD_COMMIT=$gitCommit",
    "-DASTRALIS_BUILD_GIT_DIRTY=$gitDirtyStr"
)
if ($UpdatePubKey) { $dartDefines += "-DASTRALIS_UPDATE_PUBKEY=$UpdatePubKey" }
if ($UpdateManifestUrl) { $dartDefines += "-DASTRALIS_UPDATE_MANIFEST_URL=$UpdateManifestUrl" }
Invoke-BuildStep "$cache/dart-sdk/bin/dartaotruntime.exe" `
    "$cache/dart-sdk/bin/snapshots/frontend_server_aot.dart.snapshot" `
    --sdk-root "$engine/common/flutter_patched_sdk_product/" --target=flutter --target-os windows `
    --aot --tfa --no-print-incremental-dependencies --verbosity=error `
    '-Ddart.vm.profile=false' '-Ddart.vm.product=true' '--delete-tostring-package-uri=dart:ui' `
    '--delete-tostring-package-uri=package:flutter' @dartDefines --packages .dart_tool/package_config.json `
    --source $registrant --source package:flutter/src/dart_plugin_registrant.dart `
    "-Dflutter.dart_plugin_registrant=$registrant" --output-dill "$out/app.dill" package:companion/main.dart
# Relative paths keep the Chinese workspace name out of gen_snapshot's arguments.
Invoke-BuildStep "$engine/windows-x64-release/gen_snapshot.exe" --deterministic --snapshot_kind=app-aot-elf `
    "--elf=$dest/data/app.so" --strip "$out/app.dill"

@"
#define FLUTTER_VERSION_MAJOR $($parts[1].Value)
#define FLUTTER_VERSION_MINOR $($parts[2].Value)
#define FLUTTER_VERSION_PATCH $($parts[3].Value)
#define FLUTTER_VERSION_BUILD $($parts[4].Value)
#define FLUTTER_VERSION "$($parts[0].Value.Substring(9))"
#include "Runner.rc"
1 24 "runner.exe.manifest"
"@ | Set-Content "$out/app.rc" -Encoding Ascii
Push-Location windows/runner
try {
    Invoke-BuildStep windres.exe '-I.' -i "../../$out/app.rc" -o "../../$out/app.o" -O coff
} finally { Pop-Location }
$wrapper = "$engine/windows-x64/cpp_client_wrapper"
$plugins = 'windows/flutter/ephemeral/.plugin_symlinks'
Invoke-BuildStep g++.exe '-specs=tool/runner.specs' -std=c++17 -O2 -s -mwindows -municode `
    -DUNICODE -D_UNICODE -DNOMINMAX -DNDEBUG -static -Iwindows -Iwindows/runner `
    "-I$engine/windows-x64" "-I$wrapper/include" "-I$plugins/file_selector_windows/windows/include" `
    "-I$plugins/flutter_secure_storage_windows/windows/include" -include windows.h -include shellapi.h `
    windows/runner/main.cpp windows/runner/utils.cpp windows/runner/flutter_window.cpp `
    windows/runner/win32_window.cpp windows/flutter/generated_plugin_registrant.cc `
    "$wrapper/core_implementations.cc" "$wrapper/standard_codec.cc" "$wrapper/flutter_engine.cc" `
    "$wrapper/flutter_view_controller.cc" "$out/app.o" "$base/flutter_windows.dll" `
    "$base/flutter_secure_storage_windows_plugin.dll" "$base/file_selector_windows_plugin.dll" `
    -ldwmapi -lole32 -lshell32 -ladvapi32 -o "$dest/companion.exe"

Copy-Item "$base/*.dll", "$base/*.txt" -Destination $dest -Force
# Take the bundled manual from the current source, not the previous build.
Get-ChildItem "$base/*.md" -File | ForEach-Object {
    Copy-Item -LiteralPath $_.Name -Destination $dest -Force
}
Copy-Item "$base/data/icudtl.dat" -Destination "$dest/data" -Force
Copy-Item 'build/unit_test_assets/*' -Destination "$dest/data/flutter_assets" -Recurse -Force
# The test runner writes absolute paths. The release manifest resolves sqlite3.dll beside the EXE.
Copy-Item "$base/data/flutter_assets/NativeAssetsManifest.json" -Destination "$dest/data/flutter_assets" -Force
& "$PSScriptRoot/../windows/bridge/build.ps1" -Destination (Resolve-Path $dest).Path
& "$PSScriptRoot/../windows/astralis_shell/build.ps1" -Destination (Resolve-Path $dest).Path
& "$PSScriptRoot/../windows/updater/build.ps1" -Destination (Resolve-Path $dest).Path
& "$PSScriptRoot/build_document_tools.ps1" -Destination (Resolve-Path $dest).Path
New-Item -ItemType Directory -Force -Path "$dest/web_ui" | Out-Null
Copy-Item 'web_ui/*' -Destination "$dest/web_ui" -Recurse -Force
$schemaMatch = Select-String -Path 'lib/store.dart' -Pattern 'static const schemaVersion = (\d+);'
$schemaVer = if ($schemaMatch) { [int]$schemaMatch.Matches[0].Groups[1].Value } else { 0 }
$pubKeyFp = ''
if ($UpdatePubKey) {
    $rawPub = [System.Convert]::FromBase64String($UpdatePubKey.Trim())
    $shaAlg = [System.Security.Cryptography.SHA256]::Create()
    try {
        $pubKeyFp = ([System.BitConverter]::ToString($shaAlg.ComputeHash($rawPub))).Replace('-', '').ToLowerInvariant()
    } finally { $shaAlg.Dispose() }
}
$destAbs = (Resolve-Path -LiteralPath $dest).Path
$fileHashes = [ordered]@{}
Get-ChildItem -LiteralPath $destAbs -Recurse -File -Force |
    Sort-Object { $_.FullName.Substring($destAbs.Length).TrimStart('\', '/').Replace('\', '/') } |
    ForEach-Object {
        $rel = $_.FullName.Substring($destAbs.Length).TrimStart('\', '/').Replace('\', '/')
        if ($rel -ieq 'release-build-info.json') { return }
        $fileHashes[$rel] = (Get-FileHash -Algorithm SHA256 -LiteralPath $_.FullName).Hash.ToLowerInvariant()
    }
$buildInfo = [ordered]@{
    version              = "$($parts[1].Value).$($parts[2].Value).$($parts[3].Value)"
    build                = [int]$parts[4].Value
    schema_version       = $schemaVer
    commit_sha           = $gitCommit
    git_dirty            = $gitDirty
    update_pubkey_sha256 = $pubKeyFp
    update_manifest_url  = if ($UpdateManifestUrl) { $UpdateManifestUrl.Trim() } else { '' }
    file_count           = $fileHashes.Count
    files                = $fileHashes
}
$utf8NoBom = New-Object System.Text.UTF8Encoding($false)
[System.IO.File]::WriteAllText((Join-Path $destAbs 'release-build-info.json'), ($buildInfo | ConvertTo-Json -Depth 4), $utf8NoBom)
Write-Host "Built $dest/companion.exe (commit=$gitCommit dirty=$gitDirtyStr schema=$schemaVer)"
if ($Action -eq 'run') {
    Start-Process -FilePath (Resolve-Path "$dest/companion.exe").Path -WorkingDirectory (Resolve-Path $dest).Path
}
