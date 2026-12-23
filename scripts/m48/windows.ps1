# M48 Step 14: `tinker` on Windows/Vulkan (public-api-v10.md §14.3), from M47's.
# `install` stages a relocated, read-only ReleaseSafe install.
# `desktop` runs in the desktop session, from a scheduled task, from that install, each run with and
# without synchronization validation: the sample with no mods; `tinker` with every grant and every
# button pressed, with none, under limits below its needs, and beside the orbiter and `plinth`;
# saved, restarted and loaded; the Mac's save loaded and re-saved on the same frame, which must be
# the Mac's bytes; and the tour with all three mods. The runs without validation are read against §14.3's
# budgets for the A750.
# `suites` runs the native suites under validation, and the sample's, the ABI's and the
# integration tests at ReleaseSafe with the real DLLs; tinker's replay is among them.
param(
    [Parameter(Mandatory=$true)][string]$Repo,
    [Parameter(Mandatory=$true)][string]$Zig,
    [Parameter(Mandatory=$true)][string]$Output,
    [ValidateSet('install','desktop','suites')][string]$Mode = 'install',
    # The Mac's save, written by the same commit's sandbox3d with tinker.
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
    # 2 while the owner may be playing; more only when they say the PC is free.
    [int]$Jobs = 2,
    # Normal only when the owner explicitly asks for it; the PC is theirs to play on.
    [ValidateSet('BelowNormal','Normal')][string]$Priority = 'BelowNormal'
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
        if ($child.ExitCode -ne 0) {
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
    Run-Child 'release' $Zig @('build','sandbox3d-test','sandbox3d-tinker-test','abi-test','abi-v10-test','integration-test','-Drhi=vulkan','-Doptimize=ReleaseSafe',$j,'--summary','line') $Repo 120
    Run-Child 'vulkan-debug' $Zig @('build','test','vulkan-test','-Drhi=vulkan',$j,'--summary','line') $Repo 120
    Run-Child 'null-debug' $Zig @('build','test','-Dplatform=null','-Drhi=null',$j,'--summary','line') $Repo 120
    Write-Output 'Native suites finished.'
    return
}

$relocated = Join-Path $Install 'relocated'
$sandbox3d = Join-Path $relocated 'bin\sandbox3d.exe'
foreach ($needed in @($sandbox3d, (Join-Path $relocated 'content\tinker\tinker.dll'), (Join-Path $relocated 'content\orbiter\orbiter.dll'), (Join-Path $relocated 'content\plinth.fpk'))) {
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
$macHash = (Get-FileHash $MacSave -Algorithm SHA256).Hash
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
$tinker = 'tinker:content'
$all = 'tinker:content=all'
$buttons = @('camera','look','mix','pointer','music','rumble','key','output','language')
# Enter on each button in turn, ten frames apart, with a Tab between.
$keys = @('enter@60'); foreach ($n in 1..8) { $keys += "tab@$(50 + $n * 20)"; $keys += "enter@$(60 + $n * 20)" }
$pressAll = $keys -join ','
$open = 'tinker: open for business on Foundry [\d.]+, 0 things left out'
$saved = 'f5: saved 9 entities, 3 packages and 1 storage records'
$exact = 'f9: the save was written under exactly this run''s packages'
$filled = 'f9: storage: 1 filled, 0 migrated, 0 with no way across, 0 started empty, 0 kept'
foreach ($layers in @('validation','off')) {
    $suffix = if ($layers -eq 'validation') { '-validation' } else { '' }
    $runs = @(
        @{ name="none$suffix"; packages=''; frames=600; want=@('stopped after 600 frames') },
        @{ name="all$suffix"; packages=$tinker; grants=$all; keys=$pressAll; frames=600; budget=$true;
           want=@($open, 'tinker: camera: done', 'tinker: look: done', 'tinker: mix: done', 'tinker: music: done', 'tinker: rumble: (done|missing)', 'tinker: key: done', 'tinker: output: speaker', 'tinker: language: done') },
        @{ name="nogrant$suffix"; packages=$tinker; keys=$pressAll; frames=600; budget=$true;
           want=@($open, 'no shadow under the lamp: not granted') + @($buttons | ForEach-Object { "tinker: ${_}: refused" }) },
        @{ name="low$suffix"; packages=$tinker; grants=$all; frames=600; budget=$true;
           limits='tinker:content=instances:2+voices:1+meshes:1+casting_lights:0+nav_meshes:0';
           want=@('no cart''s mesh: over my limits', 'no shadow under the lamp: over my limits', 'no way to walk: over my limits', 'no bench''s mesh: over my limits') },
        @{ name="beside$suffix"; packages='orbiter:content,plinth:content,tinker:content'; grants=$all; frames=600; budget=$true;
           want=@($open, 'orbiter: made its pair \(1 so far\)') },
        @{ name="save$suffix"; packages=$tinker; grants=$all; keys='f5@400'; frames=460; want=@($open, $saved) },
        @{ name="restart$suffix"; packages=$tinker; grants=$all; from="save$suffix"; keys='f9@60'; frames=460; budget=$true;
           want=@($exact, $filled, 'tinker: carried on from a save') },
        @{ name="mac$suffix"; packages=$tinker; grants=$all; from=$MacSave; keys='f9@60,f5@60'; frames=90; want=@($exact, $filled, $saved) },
        @{ name="tour$suffix"; packages='orbiter:content,plinth:content,tinker:content'; grants=$all; walk='tour'; frames=0; want=@('tour: pass') }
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
            $set = @{ SAVE_DIR=$dir; PACKAGES=$run.packages; NATIVE=($run.packages -replace 'plinth:content,',''); GRANTS=$run.grants; LIMITS=$run.limits; KEYS=$run['keys']; WALK=$run.walk;
                      FRAMES=$(if ($run.frames) { "$($run.frames)" } else { '' }) }
            # Not `$set.Keys`, which is the entry named KEYS; and above, not `$run.keys`, which is every
            # entry's name when a run scripts no keys.
            foreach ($entry in $set.GetEnumerator()) {
                if ($entry.Value) { Set-Item "Env:FOUNDRY_SANDBOX3D_$($entry.Key)" $entry.Value } else { Remove-Item "Env:FOUNDRY_SANDBOX3D_$($entry.Key)" -ErrorAction SilentlyContinue }
            }
            Run-Child $name $sandbox3d $null $relocated 10
            Expect-Lines $name $run.want
            # A tick that waits for a job is counted and allowed; it is what validation's slower frames may do.
            $bad = Select-String -Path (Join-Path $Output "$name.err.log") -Pattern '^warning\((sandbox3d|mod|scene|abi)\)|^error' | Where-Object { $_.Line -notmatch 'it has made \d+ tick' }
            if ($bad) { throw "Warnings in ${name}: $($bad[0].Line)" }
            if ($name -like 'mac*') {
                $again = Save-Hash $dir
                if ($again -ne $macHash) { throw "The Mac's save re-saved as $again, not $macHash" }
                $notes += "${name}: the Mac's save re-saved as the same bytes, $macHash"
            }
            if ($name -like 'save*') { $notes += "${name}: wrote $(Save-Hash $dir)" }
            $notes += (Select-String -Path (Join-Path $Output "$name.err.log") -Pattern 'frame work.*last|replay pass|orbiter poses' | ForEach-Object { "${name}: $($_.Line)" })
            if ($run.budget) {
                $system = P95 $name 'tinker.system'; $turn = P95 $name 'mod.frame:tinker:content'
                $figures = (P95 $name 'abi.figures') + (P95 $name 'abi.instances')
                $notes += "${name}: p95 system $system ms (0.60), frame callback $turn ms (0.50), figures and instances $figures ms (0.30)"
                if ($layers -eq 'off' -and ($system -gt 0.60 -or $turn -gt 0.50 -or $figures -gt 0.30)) { throw "Over budget: $name" }
            }
            Assert-Clean $layers $name
        } catch {
            Write-Output "FAILED $name : $_"
            $failed += $name
        }
    }
}
Get-ChildItem Env: | Where-Object { $_.Name -like 'FOUNDRY_*' } | ForEach-Object { Remove-Item "Env:$($_.Name)" }
if (Compare-Object (Get-Content (Join-Path $Install 'installed.sha256')) (Hash-Tree $relocated)) { throw 'Install changed' }
$notes | Set-Content (Join-Path $Output 'desktop.notes.txt')
$notes | ForEach-Object { Write-Output $_ }
if ($failed) { throw "Sandbox3d runs failed: $($failed -join ', ')" }
Write-Output 'Desktop proofs passed.'
