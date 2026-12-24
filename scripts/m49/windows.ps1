# M49 Step 14: `gardener` on Windows/Vulkan (lua-3d.md §§1, 13), from M48's.
# `install` stages a relocated, read-only ReleaseSafe install.
# `desktop` runs in the desktop session, from a scheduled task, from that install, each run with and
# without synchronization validation: the sample with no mods; `gardener` with every grant and every
# button pressed, from nearby, with none, under limits below its needs, and beside `tinker`, the
# orbiter and `plinth`; saved, restarted and loaded to the same bytes; the Mac's save loaded and re-saved
# on the same frame, which must be the Mac's bytes; edited as it runs, in a copy that may be written; and
# the tour with all four mods. The runs without validation are read against §13's budgets for the A750.
# `suites` runs the native suites under validation; the sample's, the scripts', the ABI's and the
# integration tests at ReleaseSafe with the real DLLs; and `courier` as separate processes over loopback.
param(
    [Parameter(Mandatory=$true)][string]$Repo,
    [Parameter(Mandatory=$true)][string]$Zig,
    [Parameter(Mandatory=$true)][string]$Output,
    [ValidateSet('install','desktop','suites')][string]$Mode = 'install',
    # The Mac's save, written by the same commit's sandbox3d with gardener.
    [string]$MacSave = '',
    # Where a desktop run writes its logs, if not beside the install in $Output: so a second
    # attempt keeps the first's evidence and reuses its install.
    [string]$Evidence = '',
    # Another commit's `install` output. Given, `desktop` only compares the sample with no mods against
    # it, eight times each without validation, the two taking turns to go first.
    [string]$Baseline = '',
    # Only these sample runs (by name), for a second attempt at one that was interrupted.
    [string[]]$Only = @(),
    # Use only when the owner explicitly suspends the standing CPU cutoff.
    [switch]$IgnoreCpuLimit,
    # Intel's driver 32.0.101.9261 crashes inside `vkDestroyDevice` in any process that has presented
    # (lua-3d.md's Resolution, Step 14). Given, a run that stopped normally and then ended in exactly
    # that crash is read like any other, and counted; any other exit still fails.
    [switch]$KnownDriverCrash,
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
$script:driverCrashes = 0
function Test-DriverCrash([string]$Name) {
    if (-not $KnownDriverCrash) { return $false }
    $text = Get-Content (Join-Path $Output "$Name.err.log") -Raw
    $known = $text -match '(?s)stopped after \d+ frames.*Segmentation fault at address 0x24\b(.*)' -and
        $Matches[1] -match '(?s)^(?:\s*\?\?\?:\?:\?: 0x\w+ in \?\?\? \((?:ntdll|igvk64|vulkan-1|VkLayer_khronos_validation)\.dll\))+\s+\S+backend\.zig:\d+:\d+: 0x\w+ in teardown[^\n]*\n\s+self\.instance_fns\.vkDestroyDevice\(self\.device, null\);' -and
        $Matches[0] -match 'igvk64'
    if ($known) { $script:driverCrashes++ }
    return $known
}
function Run-Child([string]$Name, [string]$Exe, [string[]]$Arguments, [string]$Directory, [int]$Minutes = 40, [switch]$AllowFail) {
    $stdout = Join-Path $Output "$Name.out.log"
    $stderr = Join-Path $Output "$Name.err.log"
    # A rerun after a later failure keeps what already passed, and its evidence.
    $passed = Join-Path $Output "$Name.passed"
    if (Test-Path $passed) { Write-Output "$Name passed earlier"; return }
    if ((Test-Path $stdout) -or (Test-Path $stderr)) { throw "Stale evidence: $Name" }
    $start = @{ FilePath=$Exe; WorkingDirectory=$Directory; PassThru=$true;
        RedirectStandardOutput=$stdout; RedirectStandardError=$stderr }
    if ($Arguments) { $start.ArgumentList = $Arguments }
    $began = [DateTime]::UtcNow
    $child = Start-Process @start
    try {
        $null = $child.Handle
        $child.PriorityClass = $Priority
        $deadline = $began.AddMinutes($Minutes)
        while (-not $child.WaitForExit(1000)) {
            if ([DateTime]::UtcNow -gt $deadline) { throw "Deadline: $Name" }
        }
        $child.WaitForExit()
        if ($child.ExitCode -ne 0 -and -not (Test-DriverCrash $Name)) {
            if (-not $AllowFail) { throw "$Name exited $($child.ExitCode); see $stderr" }
            Write-Output "$Name exited $($child.ExitCode); its failures are read from $stderr"
            return
        }
    } finally {
        if (-not $child.HasExited) { & taskkill.exe /PID $child.Id /T /F | Out-Null }
        $child.Dispose()
    }
    $line = "{0} passed in {1:n0} s" -f $Name, ([DateTime]::UtcNow - $began).TotalSeconds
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
    # The Vulkan test binaries require validation, synchronization included, themselves (AGENTS.md).
    Run-Child 'release' $Zig @('build','sandbox3d-test','sandbox3d-gardener-test','sandbox3d-tinker-test','script-test','script-engine-test','script-hostile-test','script-integration-test','abi-test','abi-v10-test','integration-test','-Drhi=vulkan','-Doptimize=ReleaseSafe',$j,'--summary','line') $Repo 120
    Run-Child 'vulkan-debug' $Zig @('build','test','vulkan-test','-Drhi=vulkan',$j,'--summary','line') $Repo 120
    Run-Child 'null-debug' $Zig @('build','test','-Dplatform=null','-Drhi=null',$j,'--summary','line') $Repo 120
    Run-Child 'courier' $Zig @('build','sandbox-net-proof','sandbox-net-matrix','-Dplatform=null','-Drhi=null',$j,'--summary','line') $Repo 60
    Write-Output 'Native suites finished.'
    return
}

$relocated = Join-Path $Install 'relocated'
$sandbox3d = Join-Path $relocated 'bin\sandbox3d.exe'
foreach ($needed in @($sandbox3d, (Join-Path $relocated 'content\tinker\tinker.dll'), (Join-Path $relocated 'content\orbiter\orbiter.dll'), (Join-Path $relocated 'content\plinth.fpk'), (Join-Path $relocated 'content\gardener\scripts\main.lua'), (Join-Path $relocated 'content\plants\scripts\shape.lua'))) {
    if (-not (Test-Path $needed)) { throw "Missing from the install: $needed" }
}
if ($Baseline) {
    $other = Join-Path ([IO.Path]::GetFullPath($Baseline)) 'relocated'
    $env:PATH = "$env:SystemRoot\System32;$env:SystemRoot"
    $env:APPDATA = Join-Path $Output 'user'
    [IO.Directory]::CreateDirectory($env:APPDATA) | Out-Null
    Get-ChildItem Env: | Where-Object { $_.Name -like 'FOUNDRY_*' } | ForEach-Object { Remove-Item "Env:$($_.Name)" }
    $env:FOUNDRY_SANDBOX3D_FRAMES = '600'
    foreach ($turn in 1..8) {
        $sides = @(@{ name="compare-base-$turn"; root=$other }, @{ name="compare-now-$turn"; root=$relocated })
        if ($turn % 2 -eq 0) { [array]::Reverse($sides) }
        foreach ($side in $sides) {
            Assert-Idle
            Set-Layers 'off' $side.name
            Run-Child $side.name (Join-Path $side.root 'bin\sandbox3d.exe') $null $side.root 10
            Select-String -Path (Join-Path $Output "$($side.name).err.log") -Pattern 'frame work .* over the last' | ForEach-Object { Write-Output "$($side.name): $($_.Line)" }
        }
    }
    Remove-Item Env:FOUNDRY_SANDBOX3D_FRAMES
    Write-Output 'Comparison finished.'
    return
}
if (-not $MacSave -or -not (Test-Path $MacSave)) { throw 'The Mac''s save is missing' }
$env:PATH = "$env:SystemRoot\System32;$env:SystemRoot"
# A private scratch user-data root, not the player's ambient mods or preferences.
$env:APPDATA = Join-Path $Output 'user'
[IO.Directory]::CreateDirectory($env:APPDATA) | Out-Null
Get-ChildItem Env: | Where-Object { $_.Name -like 'FOUNDRY_*' } | ForEach-Object { Remove-Item "Env:$($_.Name)" }
$failed = @()
$notes = @()
function Save-Hash([string]$Dir) { return (Get-FileHash (Join-Path $Dir 'world.fsav') -Algorithm SHA256).Hash }
function P95([string]$Name, [string]$Span) {
    $line = Select-String -Path (Join-Path $Output "$Name.err.log") -Pattern "$([regex]::Escape($Span)): \d+ objects, .* p95 ([\d.]+)ms" | Select-Object -Last 1
    if (-not $line) { throw "No $Span span in $Name" }
    return [double]::Parse($line.Matches[0].Groups[1].Value, [Globalization.CultureInfo]::InvariantCulture)
}

# Each run: its packages, grants and limits, the save it starts from, the keys, the frames, and the
# lines its log must hold. A save is copied into the run's own directory, so a run never
# changes another's evidence.
$gardener = 'gardener:content'
$all = 'gardener:content=all'
$every = 'orbiter:content,plinth:content,tinker:content,gardener:content'
$buttons = @('camera','look','mix','pointer','shadows','input_contexts','music','rumble','bindings','audio_outputs','language')
# The panel starts with nothing in focus: a Tab to each button in turn, and Enter ten frames later.
$pressAll = (0..10 | ForEach-Object { "tab@$(50 + $_ * 20)"; "enter@$(60 + $_ * 20)" }) -join ','
$rereads = (1..23 | ForEach-Object { "r@$($_ * 120)" }) -join ','
$running = 'scripts: 1 of 1 package\(s\) running'
$made = '\[gardener:content\] the garden is made, 0 things left out'
$saved = 'f5: saved \d+ entities, \d+ packages and 1 storage records'
$exact = 'f9: the save was written under exactly this run''s packages'
$filled = 'f9: storage: 1 filled, 0 migrated, 0 with no way across, 0 started empty, 0 kept'
$restored = 'script gardener:content: state restored from the save, owning 1'

function Read-Log([string]$Path) {
    if (-not (Test-Path $Path)) { return '' }
    $file = [IO.File]::Open($Path, 'Open', 'Read', 'ReadWrite')
    try { return (New-Object IO.StreamReader($file)).ReadToEnd() } finally { $file.Dispose() }
}
function Wait-Line($Child, [string]$Path, [string]$Pattern) {
    $until = [DateTime]::UtcNow.AddSeconds(90)
    while ((Read-Log $Path) -notmatch $Pattern) {
        if ($Child.HasExited) { throw "It ended before '$Pattern'" }
        if ([DateTime]::UtcNow -gt $until) { throw "No '$Pattern' in 90 s" }
        Start-Sleep -Milliseconds 20
    }
}
# Beside it and then over it, as an editor saves, so that nobody reads half a write.
function Write-Script([string]$Path, [string]$Text) {
    [IO.File]::WriteAllText("$Path.new", $Text, (New-Object Text.UTF8Encoding($false)))
    foreach ($try in 1..50) {
        try { [IO.File]::Replace("$Path.new", $Path, [NullString]::Value); return } catch [IO.IOException] { Start-Sleep -Milliseconds 10 }
    }
    throw "Could not replace $Path"
}
# A person at an installed copy, as runs.py's: half a file, then all of it, in the mod and then in its library.
function Run-Edit([string]$Name) {
    $copy = Join-Path $Output "$Name.install"
    if (Test-Path $copy) { throw "Stale evidence: $Name" }
    Copy-Item $relocated $copy -Recurse
    $log = Join-Path $Output "$Name.err.log"
    $child = Start-Process -FilePath (Join-Path $copy 'bin\sandbox3d.exe') -WorkingDirectory $copy -PassThru -RedirectStandardOutput (Join-Path $Output "$Name.out.log") -RedirectStandardError $log
    try {
        $null = $child.Handle
        $child.PriorityClass = $Priority
        Wait-Line $child $log $made
        foreach ($edit in @(@('gardener','places','barrow_z = 11','barrow_z = 10.5'), @('plants','shape','LEAVES = 9, 6, 11','LEAVES = 9, 6, 7'))) {
            $path = Join-Path $copy "content\$($edit[0])\scripts\$($edit[1]).lua"
            $whole = [IO.File]::ReadAllText($path)
            if (-not $whole.Contains($edit[2])) { throw "$path has no '$($edit[2])'" }
            Write-Script $path $whole.Substring(0, [int]($whole.Length / 2))
            Wait-Line $child $log "warning.*$($edit[0]):scripts\.$($edit[1]):\d+ .* The last working version is still running"
            $soFar = [regex]::Matches((Read-Log $log), 'running new code').Count
            Write-Script $path $whole.Replace($edit[2], $edit[3])
            Wait-Line $child $log "running new code, .*\($($soFar + 1) so far\)"
        }
        if (-not $child.WaitForExit(180000)) { throw "Deadline: $Name" }
        $child.WaitForExit()
        if ($child.ExitCode -ne 0 -and -not (Test-DriverCrash $Name)) { throw "$Name exited $($child.ExitCode)" }
    } finally {
        if (-not $child.HasExited) { & taskkill.exe /PID $child.Id /T /F | Out-Null }
        $child.Dispose()
    }
    Write-Output "$Name passed"
}
foreach ($layers in @('validation','off')) {
    $suffix = if ($layers -eq 'validation') { '-validation' } else { '' }
    $runs = @(
        @{ name="none$suffix"; packages=''; frames=600; want=@('stopped after 600 frames') },
        @{ name="all$suffix"; packages=$gardener; grants=$all; keys=$pressAll; frames=600; budget=$true;
           want=@($running, $made) + @($buttons | ForEach-Object { "\[gardener:content\] ${_}: (done|missing|speaker|speaker_any)" }) },
        @{ name="near$suffix"; packages=$gardener; grants=$all; keys='l@30'; frames=600; budget=$true; want=@($running, $made) },
        @{ name="nogrant$suffix"; packages=$gardener; keys=$pressAll; frames=600; budget=$true; never='\[gardener:content\] (camera|language):';
           want=@($running, 'script gardener:content: grants: camera \(wanted, not granted\)', 'left out the lamp''s shadow \(refused\)', '1 things left out') },
        @{ name="low$suffix"; packages=$gardener; grants=$all; frames=600; budget=$true;
           limits='gardener:content=instances:2+lights:1+casting_lights:0+bodies:1+characters:0+meshes:0+jobs:0+emitters:0+nav_meshes:0+voices:0';
           want=@($running, 'left out the lamp''s shadow \(limit\)', 'the garden is made, [1-9]\d* things left out') },
        @{ name="beside$suffix"; packages=$every; grants="$all,tinker:content=all"; frames=600; budget=$true;
           want=@($running, $made, 'tinker: open for business', 'orbiter: made its pair') },
        @{ name="save$suffix"; packages=$gardener; grants=$all; keys='f5@400'; frames=460; want=@($made, $saved) },
        @{ name="restart$suffix"; packages=$gardener; grants=$all; from="save$suffix"; same=$true; keys='f9@60,f5@60'; frames=600; budget=$true;
           want=@($exact, $filled, $restored, $saved, '0 things left out; [1-9]\d* visits so far') },
        @{ name="mac$suffix"; packages=$gardener; grants=$all; from=$MacSave; same=$true; keys='f9@60,f5@60'; frames=90; want=@($exact, $filled, $restored, $saved) },
        @{ name="edit$suffix"; packages=$gardener; grants=$all; keys=$rereads; frames=3000; edit=$true; want=@($made, $running, '[1-9]\d* visits so far', 'scripts: [1-9]\d* replacement\(s\)') },
        @{ name="tour$suffix"; packages=$every; grants="$all,tinker:content=all"; walk='tour'; frames=0; want=@('tour: pass', $running) }
    )
    foreach ($run in $runs) {
        $name = $run.name
        if ($Only -and ($Only -notcontains $name)) { continue }
        try {
            Assert-Idle
            Set-Layers $layers $name
            $dir = Join-Path $Output "$name.saves"
            [IO.Directory]::CreateDirectory($dir) | Out-Null
            if ($run.from) {
                $source = if (Test-Path $run.from) { $run.from } else { Join-Path (Join-Path $Output "$($run.from).saves") 'world.fsav' }
                if (-not (Test-Path $source)) { throw "No save to start from: $($run.from)" }
                Copy-Item $source (Join-Path $dir 'world.fsav') -Force
            }
            $set = @{ SAVE_DIR=$dir; PACKAGES=$run.packages; NATIVE=$(if ($run.packages -like '*tinker*') { 'orbiter:content,tinker:content' } else { '' }); GRANTS=$run.grants; LIMITS=$run.limits; KEYS=$run['keys']; WALK=$run.walk;
                      FRAMES=$(if ($run.frames) { "$($run.frames)" } else { '' }) }
            # Not `$set.Keys`, which is the entry named KEYS; and above, not `$run.keys`, which is every
            # entry's name when a run scripts no keys.
            foreach ($entry in $set.GetEnumerator()) {
                if ($entry.Value) { Set-Item "Env:FOUNDRY_SANDBOX3D_$($entry.Key)" $entry.Value } else { Remove-Item "Env:FOUNDRY_SANDBOX3D_$($entry.Key)" -ErrorAction SilentlyContinue }
            }
            if ($run.edit) { Run-Edit $name } else { Run-Child $name $sandbox3d $null $relocated 10 }
            Expect-Lines $name $run.want
            # A tick that waits for a job is counted and allowed; it is what validation's slower frames may do.
            $bad = Select-String -Path (Join-Path $Output "$name.err.log") -Pattern '^warning\((sandbox3d|mod|scene|abi)\)|^error' | Where-Object { $_.Line -notmatch 'it has made \d+ tick' }
            if ($bad -and -not $run.edit) { throw "Warnings in ${name}: $($bad[0].Line)" }
            if ($run.never -and (Select-String -Path (Join-Path $Output "$name.err.log") -Pattern $run.never -Quiet)) { throw "'$($run.never)' in $name" }
            if ($run.same) {
                $before = (Get-FileHash $source -Algorithm SHA256).Hash; $again = Save-Hash $dir
                if ($again -ne $before) { throw "The save re-saved as $again, not $before" }
                $notes += "${name}: the save re-saved as the same bytes, $before"
            }
            if ($name -like 'save*') { $notes += "${name}: wrote $(Save-Hash $dir)" }
            $notes += (Select-String -Path (Join-Path $Output "$name.err.log") -Pattern 'frame work.*last|replay pass|orbiter poses' | ForEach-Object { "${name}: $($_.Line)" })
            $longest = Select-String -Path (Join-Path $Output "$name.err.log") -Pattern 'the longest ([\d.]+) ms' | Select-Object -Last 1
            if ($longest) {
                $took = [double]::Parse($longest.Matches[0].Groups[1].Value, [Globalization.CultureInfo]::InvariantCulture)
                $notes += "${name}: longest replacement $took ms (16)"
                if ($layers -eq 'off' -and $took -gt 16) { throw "Over budget: $name" }
            }
            if ($run.budget) {
                # The first holds every system in the world, so beside the others it is not `gardener`'s to answer for.
                $systems = P95 $name 'world.systems'; $turn = P95 $name 'mod.frame:gardener:content'
                $notes += "${name}: p95 world's systems $systems ms (1.00), frame callback $turn ms (1.00)"
                if ($layers -eq 'off' -and (($systems -gt 1.0 -and $name -notlike 'beside*') -or $turn -gt 1.0)) { throw "Over budget: $name" }
            }
            Assert-Clean $layers $name
        } catch {
            Write-Output "FAILED $name : $_"
            $failed += $name
        }
    }
}
Get-ChildItem Env: | Where-Object { $_.Name -like 'FOUNDRY_*' } | ForEach-Object { Remove-Item "Env:$($_.Name)" }
$notes += "runs that ended in the driver's own crash after stopping normally: $script:driverCrashes"
if (Compare-Object (Get-Content (Join-Path $Install 'installed.sha256')) (Hash-Tree $relocated)) { throw 'Install changed' }
$notes | Set-Content (Join-Path $Output 'desktop.notes.txt')
$notes | ForEach-Object { Write-Output $_ }
if ($failed) { throw "Sandbox3d runs failed: $($failed -join ', ')" }
Write-Output 'Desktop proofs passed.'
