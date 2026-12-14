$ErrorActionPreference='Stop'
$root=Join-Path $PSScriptRoot '../build/bridge-fixture'
& "$PSScriptRoot/../windows/bridge/build.ps1" -Destination $root -Fixture
[void][IO.Directory]::CreateDirectory("$root/fixture")
Copy-Item "$PSScriptRoot/fixtures/index.html" "$root/fixture/index.html" -Force
$info=[Diagnostics.ProcessStartInfo]::new()
$info.FileName=(Resolve-Path "$root/CompanionBridge.exe").Path
$info.UseShellExecute=$false
$info.CreateNoWindow=$true
$info.RedirectStandardInput=$true
$info.RedirectStandardOutput=$true
$info.StandardOutputEncoding=[Text.UTF8Encoding]::new($false)
$proc=[Diagnostics.Process]::Start($info)
function Invoke-BridgeRequest($request){
 $json=ConvertTo-Json -InputObject $request -Compress
 $bytes=[Text.Encoding]::UTF8.GetBytes($json+[Environment]::NewLine)
 $proc.StandardInput.BaseStream.Write($bytes,0,$bytes.Length)
 $proc.StandardInput.BaseStream.Flush()
 $reply=$proc.StandardOutput.ReadLineAsync()
 if(!$reply.Wait(20000) -or !$reply.Result){throw 'No reply'}
 return ($reply.Result|ConvertFrom-Json)
}
function Read-FixturePage(){
 for($i=0;$i -lt 20;$i++){
  Start-Sleep -Milliseconds 200
  $page=Invoke-BridgeRequest @{op='page'}
  if($page.ok){return $page}
 }
 throw "Page failed $($page.error)"
}
try{
 $origin='https://fixture.example'
 $start=Invoke-BridgeRequest @{op='open';origin=$origin;url="$origin/index.html"}
 if(!$start.title){throw $start.error}
 $page=Read-FixturePage
 if(($page|ConvertTo-Json -Depth 6) -match 'FORBIDDEN|Private|Blocked site' -or $page.nodes.Count -ne 3){throw "Field filtering failed $($page.text) $($page.nodes.name)"}
 $fill=@{op='webAct';token=$page.token;id='0';action='fill';value='Hello'}
 $reply=Invoke-BridgeRequest $fill
 if(!$reply.ok){throw "Cannot fill $($reply.error)"}
 if(!(Invoke-BridgeRequest $fill).error){throw 'Replay accepted'}
 $page=Read-FixturePage
 if($page.text -notmatch 'Hello'){throw 'Missing filled text'}
 if(!(Invoke-BridgeRequest @{op='webAct';token=$page.token;id='1';action='click'}).ok){throw 'Click failed'}
 $page=Read-FixturePage
 if($page.text -notmatch 'Done'){throw 'Missing click effect'}
 if(!(Invoke-BridgeRequest @{op='webAct';token=$page.token;id='2';action='click'}).ok){throw 'Link failed'}
 $page=Read-FixturePage
 if($page.text -notmatch 'Bridge test page'){throw 'Navigation failed'}
 if(!(Invoke-BridgeRequest @{op='back'}).title){throw 'Back failed'}
 'PASS WebView2 isolated site, page text, password exclusion, origin filtering, fill, click, replay denial, navigation'
}finally{
 $proc.StandardInput.Close()
 if(!$proc.WaitForExit(3000)){$proc.Kill()}
 $proc.Dispose()
}
