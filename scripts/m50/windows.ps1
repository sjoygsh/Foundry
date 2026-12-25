# M50 on Windows/Vulkan (second3d.md §15), from M49's.
# `install` stages a relocated, read-only ReleaseSafe install.
# `desktop` runs the samples from that install, in the desktop session, from a scheduled task, each
# with and without synchronization validation. Its list is `$runs`, below: a new sample's go there.
# `suites` runs the tests a PC step owes: ReleaseSafe with the real DLLs, the Vulkan Debug suite under
# validation, and `courier` as separate processes over loopback. The null suite is the Mac's, on every
# commit; -PhaseEnd adds it here, once, at a phase's last milestone.
# Every part writes its seconds to times.tsv in the evidence directory: when, mode, part, seconds, result.
param(
    [Parameter(Mandatory=$true)][string]$Repo,
    [Parameter(Mandatory=$true)][string]$Zig,
    [Parameter(Mandatory=$true)][string]$Output,
    [ValidateSet('install','desktop','suites')][string]$Mode = 'install',
    # Where a run writes its logs, if not beside the install in $Output: so a second attempt keeps
    # the first's evidence and reuses its install.
    [string]$Evidence = '',
    # Only these parts (by name), for a second attempt at one that was interrupted.
    [string[]]$Only = @(),
    # The full suite on the null backends too: Step 14 of M50, and each phase's last milestone.
    [switch]$PhaseEnd,
    # Use only when the owner explicitly suspends the standing CPU cutoff.
    [switch]$IgnoreCpuLimit,
    # 2 while the owner may be playing; more only when they say the PC is free.
    [int]$Jobs = 2,
    # More only when the owner explicitly asks for it; the PC is theirs to play on.
    [ValidateSet('BelowNormal','Normal','High')][string]$Priority = 'BelowNormal'
)
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
$Repo = (Resolve-Path $Repo).Path
$Zig = (Resolve-Path $Zig).Path
$Output = [IO.Path]::GetFullPath($Output)
$Install = $Output
if ($Evidence) { $Output = [IO.Path]::GetFullPath($Evidence) }
# Through `-File`, a list arrives as one comma-joined string, which would match no part at all.
$Only = @($Only | ForEach-Object { $_ -split ',' } | Where-Object { $_ })
$current = [Diagnostics.Process]::GetCurrentProcess()
$current.PriorityClass = $Priority
function Assert-Idle {
    if ($IgnoreCpuLimit) { return }
    # A background program's spike is not somebody playing: look again before giving up.
    foreach ($try in 1..10) {
        $cpu = ((Get-Counter '\Processor(_Total)\% Processor Time' -SampleInterval 1 -MaxSamples 2).CounterSamples |
            Measure-Object CookedValue -Average).Average
        if ($cpu -le 50) { return }
        Start-Sleep -Seconds 3
    }
    throw 'PC exceeds the 50 percent cutoff'
}
# One line a part, a failed one's too: M51's design reads this file.
function Write-Time([string]$Name, [double]$Seconds, [string]$Result) {
    $line = @([DateTime]::UtcNow.ToString('s'), $Mode, $Name,
        $Seconds.ToString('0.0', [Globalization.CultureInfo]::InvariantCulture), $Result) -join "`t"
    Add-Content (Join-Path $Output 'times.tsv') $line -Encoding ASCII
}
function Run-Child([string]$Name, [string]$Exe, [string[]]$Arguments, [string]$Directory, [int]$Minutes = 40) {
    $stdout = Join-Path $Output "$Name.out.log"
    $stderr = Join-Path $Output "$Name.err.log"
    # A rerun after a later failure keeps what already passed, its evidence and its time.
    $passed = Join-Path $Output "$Name.passed"
    if (Test-Path $passed) { Write-Output "$Name passed earlier"; return }
    if ((Test-Path $stdout) -or (Test-Path $stderr)) { throw "Stale evidence: $Name" }
    $start = @{ FilePath=$Exe; WorkingDirectory=$Directory; PassThru=$true;
        RedirectStandardOutput=$stdout; RedirectStandardError=$stderr }
    if ($Arguments) { $start.ArgumentList = $Arguments }
    $began = [DateTime]::UtcNow
    $result = 'failed'
    $child = Start-Process @start
    try {
        $null = $child.Handle
        $child.PriorityClass = $Priority
        $deadline = $began.AddMinutes($Minutes)
        while (-not $child.WaitForExit(1000)) {
            if ([DateTime]::UtcNow -gt $deadline) { throw "Deadline: $Name" }
        }
        $child.WaitForExit()
        if ($child.ExitCode -ne 0) { throw "$Name exited $($child.ExitCode); see $stderr" }
        $result = 'passed'
    } finally {
        if (-not $child.HasExited) { & taskkill.exe /PID $child.Id /T /F | Out-Null }
        $child.Dispose()
        $seconds = ([DateTime]::UtcNow - $began).TotalSeconds
        Write-Time $Name $seconds $result
    }
    $line = "{0} passed in {1:n0} s" -f $Name, $seconds
    Set-Content $passed $line
    Write-Output $line
}
function Set-Layers([string]$Layers, [string]$Name) {
    if ($Layers -eq 'validation') {
        $env:VK_LOADER_LAYERS_DISABLE = '~implicit~'
        $env:VK_INSTANCE_LAYERS = 'VK_LAYER_KHRONOS_validation'
        $env:VK_LAYER_SETTINGS_PATH = $Output
        @('khronos_validation.validate_sync = true',
          'khronos_validation.report_flags = error,warn,info',
          "khronos_validation.log_filename = $(Join-Path $Output "$Name.validation.log")") |
            Set-Content (Join-Path $Output 'vk_layer_settings.txt') -Encoding ASCII
    } else {
        $env:VK_LOADER_LAYERS_DISABLE = '~all~'
        Remove-Item Env:VK_INSTANCE_LAYERS -ErrorAction SilentlyContinue
        Remove-Item Env:VK_LAYER_SETTINGS_PATH -ErrorAction SilentlyContinue
    }
}
function Assert-Clean([string]$Layers, [string]$Name) {
    if ($Layers -ne 'validation') { return }
    $validation = Join-Path $Output "$Name.validation.log"
    if (-not (Test-Path $validation)) { throw "Validation log absent: $Name" }
    if (Select-String -Path $validation -Pattern 'Validation Error|Validation Warning|VUID-|SYNC-HAZARD' -Quiet) {
        throw "Validation not clean: $Name"
    }
}
function Expect-Lines([string]$Name, [string[]]$Patterns) {
    $text = Get-Content (Join-Path $Output "$Name.err.log") -Raw
    foreach ($pattern in $Patterns) {
        if ($text -notmatch $pattern) { throw "Incomplete evidence: $Name lacks '$pattern'" }
    }
}
function Hash-Tree([string]$Root) {
    Get-ChildItem $Root -File -Recurse | ForEach-Object {
        "$($_.FullName.Substring($Root.Length)) $((Get-FileHash $_.FullName -Algorithm SHA256).Hash)"
    } | Sort-Object
}
function Clear-Foundry {
    Get-ChildItem Env: | Where-Object { $_.Name -like 'FOUNDRY_*' } | ForEach-Object { Remove-Item "Env:$($_.Name)" }
}
Assert-Idle
[IO.Directory]::CreateDirectory($Output) | Out-Null
$env:PATH = "C:\VulkanSDK\1.4.357.0\Bin;$env:PATH"
$env:VK_LOADER_LAYERS_DISABLE = '~implicit~'
# Elevated SSH ignores the loader filter; disable the installed implicit layers themselves.
$env:DISABLE_RTSS_LAYER = '1'
$env:DISABLE_VK_LAYER_VALVE_steam_overlay_1 = '1'
$env:DISABLE_VK_LAYER_VALVE_steam_fossilize_1 = '1'
$j = "-j$Jobs"
if ($Mode -eq 'install') {
    Run-Child 'install' $Zig @('build','install','-Drhi=vulkan','-Doptimize=ReleaseSafe',$j,'--summary','line','--prefix',(Join-Path $Output 'stage')) $Repo 120
    $relocated = Join-Path $Output 'relocated'
    if (Test-Path $relocated) { throw 'Stale relocated install' }
    Move-Item (Join-Path $Output 'stage') $relocated
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent().Name
    & icacls $relocated /deny "${identity}:(OI)(CI)(WD,AD,WA,WEA,DC,DE)" /T /Q | Out-Null
    if ($LASTEXITCODE -ne 0) { throw 'Read-only ACL failed' }
    Hash-Tree $relocated | Set-Content (Join-Path $Output 'installed.sha256')
    Write-Output 'Relocated install finished.'
    return
}
if ($Mode -eq 'suites') {
    $suites = @(
        @{ name='release'; minutes=120; steps=@('sandbox3d-test','sandbox3d-gardener-test','sandbox3d-tinker-test','script-test','script-engine-test','script-hostile-test','script-integration-test','abi-test','abi-v10-test','integration-test','-Drhi=vulkan','-Doptimize=ReleaseSafe') },
        # The Vulkan test binaries require validation, synchronization included, themselves (AGENTS.md).
        # `test` here is the whole suite but for the tests that need the null renderer.
        @{ name='vulkan-debug'; minutes=120; steps=@('test','vulkan-test','-Drhi=vulkan') },
        # Not `sandbox-net-matrix`: `test` has just run it.
        @{ name='courier'; minutes=60; steps=@('sandbox-net-proof','-Dplatform=null','-Drhi=null') }
    )
    if ($PhaseEnd) { $suites += @{ name='null-debug'; minutes=120; steps=@('test','-Dplatform=null','-Drhi=null') } }
    foreach ($suite in $suites) {
        if ($Only -and ($Only -notcontains $suite.name)) { continue }
        Run-Child $suite.name $Zig (@('build') + $suite.steps + @($j,'--summary','line')) $Repo $suite.minutes
    }
    Write-Output 'Native suites finished.'
    return
}

$relocated = Join-Path $Install 'relocated'
$env:PATH = "$env:SystemRoot\System32;$env:SystemRoot"
# A private scratch user-data root, not the player's ambient mods or preferences.
$env:APPDATA = Join-Path $Output 'user'
[IO.Directory]::CreateDirectory($env:APPDATA) | Out-Null
Clear-Foundry
$failed = @()
foreach ($layers in @('validation','off')) {
    $suffix = if ($layers -eq 'validation') { '-validation' } else { '' }
    # Each run: its program, its environment without the FOUNDRY_ prefix, and the lines its log must
    # hold. `saves` names a variable that is given a directory of the run's own.
    $runs = @(
        @{ name='sandbox'; exe='sandbox'; set=@{ SANDBOX_FRAMES='600' }; want=@() },
        @{ name='room'; exe='room'; set=@{ ROOM_FRAMES='600' }; want=@() },
        @{ name='sandbox3d'; exe='sandbox3d'; set=@{ SANDBOX3D_FRAMES='600' }; saves='SANDBOX3D_SAVE_DIR'; want=@('stopped after 600 frames') },
        @{ name='sandbox3d-tour'; exe='sandbox3d'; set=@{ SANDBOX3D_WALK='tour' }; saves='SANDBOX3D_SAVE_DIR'; want=@('tour: pass') },
        @{ name='court-win'; exe='court'; set=@{ COURT_PLAY='win' }; saves='COURT_SAVE_DIR'; want=@("play 'win': (\d+) of \1 step") },
        @{ name='court-menus'; exe='court'; set=@{ COURT_PLAY='menus' }; saves='COURT_SAVE_DIR'; want=@("play 'menus': (\d+) of \1 step") }
        # A new sample's runs go here, one line each.
    )
    foreach ($run in $runs) {
        $name = "$($run.name)$suffix"
        if ($Only -and ($Only -notcontains $name)) { continue }
        try {
            Assert-Idle
            Set-Layers $layers $name
            Clear-Foundry
            foreach ($entry in $run.set.GetEnumerator()) { Set-Item "Env:FOUNDRY_$($entry.Key)" $entry.Value }
            if ($run.saves) {
                $dir = Join-Path $Output "$name.saves"
                [IO.Directory]::CreateDirectory($dir) | Out-Null
                Set-Item "Env:FOUNDRY_$($run.saves)" $dir
            }
            Run-Child $name (Join-Path $relocated "bin\$($run.exe).exe") $null $relocated 10
            Expect-Lines $name $run.want
            $bad = Select-String -Path (Join-Path $Output "$name.err.log") -Pattern '^error' | Select-Object -First 1
            if ($bad) { throw "Errors in ${name}: $($bad.Line)" }
            Assert-Clean $layers $name
        } catch {
            Write-Output "FAILED $name : $_"
            $failed += $name
        }
    }
}
Clear-Foundry
if (Compare-Object (Get-Content (Join-Path $Install 'installed.sha256')) (Hash-Tree $relocated)) { throw 'Install changed' }
if ($failed) { throw "Desktop runs failed: $($failed -join ', ')" }
Write-Output 'Desktop proofs passed.'
