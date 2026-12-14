$ErrorActionPreference='Stop'
$root=Join-Path $PSScriptRoot '../build/bridge-fixture'
& "$PSScriptRoot/../windows/bridge/build.ps1" -Destination $root -Fixture
$reply=@('{"op":"voice"}','{"op":"start"}','{"op":"stop"}') | & "$root/CompanionBridge.exe" | ForEach-Object { $_ | ConvertFrom-Json }
if(!$reply[0].ready -or !$reply[1].recording -or !$reply[2].text){throw ($reply | ConvertTo-Json)}
$reply|ConvertTo-Json
