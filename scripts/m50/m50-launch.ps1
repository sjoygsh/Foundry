# M50 Step 14, from M49's. Runs windows.ps1 -Mode desktop in the owner's desktop session from a scheduled task, waits for it,
# and prints its transcript. The task is unregistered after.
# -IgnoreCpuLimit only when the owner explicitly suspends the standing CPU cutoff.
# -Tag names a second launch beside the first, which needs an -Evidence of its own.
param([string]$Tag = '', [string]$Evidence = '', [string]$Install = 'out', [string[]]$Only = @(), [int]$Minutes = 120, [switch]$IgnoreCpuLimit, [string]$Priority = 'BelowNormal')
$ErrorActionPreference = 'Stop'
$root = Join-Path $env:USERPROFILE 'm50'
$script = Join-Path $root 'windows.ps1'
$done = Join-Path $root "desktop$Tag.done"
$log = Join-Path $root "desktop$Tag.transcript.txt"
Remove-Item $done, $log -ErrorAction SilentlyContinue
$zig = Join-Path $env:USERPROFILE '.local\zig\zig-x86_64-windows-0.16.0\zig.exe'
$repo = Join-Path $env:USERPROFILE 'src\Foundry-m50'
$out = Join-Path $root $Install
# The Mac's players, copied beside the scripts.
$extra = " -Mac '$(Join-Path $root 'mac')'"
if ($Evidence) { $extra += " -Evidence '$(Join-Path $root $Evidence)'" }
if ($IgnoreCpuLimit) { $extra += ' -IgnoreCpuLimit' }
$extra += " -Priority $Priority"
# Through `-File`, a list arrives as one comma-joined string, which would match no run at all.
$Only = @($Only | ForEach-Object { $_ -split ',' } | Where-Object { $_ })
if ($Only) { $extra += " -Only " + (($Only | ForEach-Object { "'$_'" }) -join ',') }
$body = "Start-Transcript -Path '$log' -Force | Out-Null; try { & '$script' -Repo '$repo' -Zig '$zig' -Output '$out' -Mode desktop$extra } catch { Write-Output `"DESKTOP FAILED: `$_`" } finally { Stop-Transcript | Out-Null; Set-Content '$done' 'done' }"
$wrapper = Join-Path $root "desktop$Tag-task.ps1"
Set-Content $wrapper $body -Encoding UTF8
$user = (Get-CimInstance Win32_ComputerSystem).UserName
$action = New-ScheduledTaskAction -Execute 'powershell.exe' -Argument "-NoProfile -ExecutionPolicy Bypass -WindowStyle Minimized -File `"$wrapper`""
$principal = New-ScheduledTaskPrincipal -UserId $user -LogonType Interactive -RunLevel Limited
$name = "FoundryM50Desktop$Tag"
Unregister-ScheduledTask -TaskName $name -Confirm:$false -ErrorAction SilentlyContinue
Register-ScheduledTask -TaskName $name -Action $action -Principal $principal | Out-Null
Start-ScheduledTask -TaskName $name
$deadline = (Get-Date).AddMinutes($Minutes)
while (-not (Test-Path $done)) {
    if ((Get-Date) -gt $deadline) { Write-Output 'launcher deadline'; break }
    Start-Sleep -Seconds 10
}
Unregister-ScheduledTask -TaskName $name -Confirm:$false -ErrorAction SilentlyContinue
if (Test-Path $log) { Get-Content $log | Select-String -NotMatch '^\*{5,}|^(Start|End) time|^Username|^RunAs|^Configuration|^Machine|^Host Application|^Process ID|^PSVersion|^PSEdition|^PSCompatible|^BuildVersion|^CLRVersion|^WSManStack|^PSRemoting|^SerializationVersion|^Windows PowerShell transcript' }
