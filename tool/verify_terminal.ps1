param([string]$Bin='build/bridge')
$ErrorActionPreference='Stop'
$root=(Resolve-Path $Bin).Path
$exe=Join-Path $root 'CompanionBridge.exe'
function Invoke-TerminalSample([string]$scriptText) {
  $request=@{op='powershell';command=$scriptText;directory=$root}
  $reply=$request | ConvertTo-Json -Compress | & $exe | ConvertFrom-Json
  if ($reply.error){throw $reply.error}
  return $reply
}
$sample=Invoke-TerminalSample ('1..4 | ForEach-Object { $_ * $_ }'+"`r`n"+'Write-Output "测试输出"')
if($sample.exitCode -ne 0 -or $sample.output -notmatch '16\s+测试输出'){throw 'PowerShell UTF-8 pipeline failed'}
$fault=Invoke-TerminalSample 'Write-Error "sample error"; exit 7'
if($fault.exitCode -eq 0 -or $fault.errorText -notmatch 'sample error'){throw 'PowerShell error propagation failed'}
$info=[Diagnostics.ProcessStartInfo]::new()
$info.FileName=$exe
$info.UseShellExecute=$false
$info.CreateNoWindow=$true
$info.RedirectStandardInput=$true
$info.RedirectStandardOutput=$true
$proc=[Diagnostics.Process]::Start($info)
$marker=Join-Path $root ('test-child-'+[guid]::NewGuid().ToString('N')+'.txt')
try{
  $cmd='[IO.File]::WriteAllText("'+$marker.Replace('"','""')+'", [string]$PID); Start-Sleep -Seconds 10'
  $request=@{op='powershell';command=$cmd;directory=$root} | ConvertTo-Json -Compress
  $bytes=[Text.Encoding]::UTF8.GetBytes($request+[Environment]::NewLine)
  $proc.StandardInput.BaseStream.Write($bytes,0,$bytes.Length)
  $proc.StandardInput.BaseStream.Flush()
  for($i=0;$i -lt 50;$i++){
    Start-Sleep -Milliseconds 100
    if(Test-Path -LiteralPath $marker){break}
  }
  $child=Get-Process -Id ([int](Get-Content -Raw -LiteralPath $marker))
  if($child.ProcessName -ne 'powershell'){throw 'unexpected test child'}
  $proc.Kill()
  if(!$proc.WaitForExit(3000) -or !$child.WaitForExit(3000)){throw 'cancellation failed'}
  'PASS PowerShell pipeline, UTF-8, stderr, nonzero exit and cancellation'
}finally{
  if(!$proc.HasExited){$proc.Kill()}
  $proc.Dispose()
  if(Test-Path -LiteralPath $marker){Remove-Item -LiteralPath $marker}
}
