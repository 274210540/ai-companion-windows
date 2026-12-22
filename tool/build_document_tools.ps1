param([Parameter(Mandatory=$true)][string]$Destination)
$ErrorActionPreference = 'Stop'
$root = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
$target = [IO.Path]::GetFullPath($Destination)
$build = Join-Path $root 'build'
if (!$target.StartsWith($build + '\', [StringComparison]::OrdinalIgnoreCase)) {
    throw 'DocumentTools destination must be inside the project build directory.'
}
[void][IO.Directory]::CreateDirectory($target)
$current = Get-Item -LiteralPath $target
while ($current.FullName.StartsWith($build, [StringComparison]::OrdinalIgnoreCase)) {
    if ($current.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw 'DocumentTools destination contains a link.' }
    if ($current.FullName -eq $build) { break }
    $current = $current.Parent
}
$existing = Join-Path $target 'DocumentTools'
if ((Test-Path -LiteralPath $existing) -and (
    (Get-Item -LiteralPath $existing).Attributes -band [IO.FileAttributes]::ReparsePoint -or
    (Get-ChildItem -LiteralPath $existing -Recurse -Force | Where-Object { $_.Attributes -band [IO.FileAttributes]::ReparsePoint }))) {
    throw 'Existing DocumentTools contains a link.'
}
$python = if ($env:ASTRALIS_DOCUMENT_PYTHON) { $env:ASTRALIS_DOCUMENT_PYTHON } else { 'python' }
$oldPythonPath = $env:PYTHONPATH
$localDeps = Join-Path $build 'document-build-deps'
if (Test-Path -LiteralPath $localDeps) {
    $env:PYTHONPATH = if ($oldPythonPath) { "$localDeps;$oldPythonPath" } else { $localDeps }
}
try {
    $meta = @('python-docx','openpyxl','Pillow','pypdf','lxml','et-xmlfile','typing-extensions','PyInstaller')
    & $python -B (Join-Path $PSScriptRoot 'test_document_edit.py')
    if ($LASTEXITCODE -ne 0) { throw 'DocumentTools tests failed.' }
    $flags = @()
    foreach ($name in $meta) { $flags += '--copy-metadata'; $flags += $name }
    $runtimeLicense = & $python -c "import sys,pathlib; print(pathlib.Path(sys.base_prefix)/'LICENSE.txt')"
    if ($LASTEXITCODE -ne 0 -or !(Test-Path -LiteralPath $runtimeLicense)) { throw 'Python runtime license missing.' }
    & $python -m PyInstaller --noconfirm --onedir --name DocumentTools --distpath $target `
        --workpath (Join-Path $build 'document-worker') --specpath (Join-Path $build 'document-worker') `
        @flags (Join-Path $PSScriptRoot 'document_edit.py')
    if ($LASTEXITCODE -ne 0 -or !(Test-Path -LiteralPath (Join-Path $target 'DocumentTools/DocumentTools.exe'))) {
        throw 'DocumentTools build failed. Install tool/document_requirements.txt into the selected Python environment.'
    }
    Copy-Item -LiteralPath $runtimeLicense -Destination (Join-Path $target 'DocumentTools/Python-LICENSE.txt') -Force
} finally {
    $env:PYTHONPATH = $oldPythonPath
}
