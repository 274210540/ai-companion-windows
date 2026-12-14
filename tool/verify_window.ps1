param([string]$Bin='build/bridge')
$ErrorActionPreference='Stop'
$root=(Resolve-Path $Bin).Path
& "$env:WINDIR\Microsoft.NET\Framework64\v4.0.30319\csc.exe" /nologo /target:exe /platform:x64 /r:System.Windows.Forms.dll /r:System.Drawing.dll /r:System.Web.Extensions.dll "/out:$root\WindowFixture.exe" "$PSScriptRoot\fixtures\WindowFixture.cs"
if ($LASTEXITCODE -ne 0){throw 'fixture build'}
$info=Join-Path $root 'window.json'
$fixture=Start-Process -FilePath "$root\WindowFixture.exe" -WindowStyle Hidden -RedirectStandardOutput $info -PassThru
try {
 Start-Sleep -Milliseconds 850
 $target=Get-Content -Raw -LiteralPath $info | ConvertFrom-Json -AsHashtable
 if($target.pid -ne [string]$fixture.Id){throw 'mismatch'}
 function Invoke-TestControl([hashtable]$request) {
   $arg=$target.Clone()
   foreach($k in $request.Keys){$arg[$k]=$request[$k]}
   $result=$arg | ConvertTo-Json -Compress | & "$root\CompanionBridge.exe" | ConvertFrom-Json
   if($result.error){throw $result.error}
   return $result
 }
 $target.hash=(Invoke-TestControl @{op='grant'}).hash
 $nodes=(Invoke-TestControl @{op='inspect'}).nodes
 $nodes|Select-Object -First 9 name,type,actions | Format-Table | Out-String | Write-Output
 $image=Invoke-TestControl @{op='capture'}
 if($image.png.Length -lt 1000){throw 'empty window'}
 Write-Output "OCR: $($image.text.Substring(0,[Math]::Min(45,$image.text.Length)))"
 if($image.text -notmatch 'HELLO|WINDOW'){throw 'OCR text mismatch'}
 foreach($action in @('fill','click','down','protect')){
  $nodes=(Invoke-TestControl @{op='inspect'}).nodes
  Write-Output "checking $action"
  $node=if($action -eq 'protect'){$nodes|Where-Object name -eq 'Protect' | Select-Object -First 1}else{$nodes|Where-Object {$_.actions -contains $action} | Select-Object -First 1}
  if(!$node){throw "no $action"}
  if($action -eq 'protect'){$action='click'}
  $changed=Invoke-TestControl @{op='uia';id=$node.id;type=$node.type;name=$node.name;action=$action;value='Hello Note'}
  if(!$changed.ok){throw 'operation missing'}
  Start-Sleep -Milliseconds 200
  if($node.name -eq 'Apply' -and 'Hello Note' -notin (Invoke-TestControl @{op='inspect'}).nodes.name){throw 'edit not applied'}
 }
 $target.op='capture'
 $denied=$target|ConvertTo-Json -Compress | & "$root\CompanionBridge.exe" | ConvertFrom-Json
 if(!$denied.error -or $denied.png){throw 'sensitive control did not block capture'}
 Write-Output "Verified window, OCR, UIA, edit, button, scroll, sensitive denial"
}finally{if(!$fixture.HasExited){$fixture.Kill()}}
