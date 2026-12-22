# M47 Step 8: saves on Windows/Vulkan (saves.md §11, Step 8), from M46's.
# `build` runs the native suites under validation; sandbox3d's tests, which save, load and migrate
# with the real orbiter DLL, and the ABI's and integration tests at ReleaseSafe; and stages a
# relocated, read-only ReleaseSafe install whose content hashes the Mac compares.
# `desktop` runs in the desktop session, from a scheduled task, from that install, each run with
# and without synchronization validation: sandbox3d with the orbiter saving (F5), a restart that
# loads it (F9), that save loaded without the orbiter, the committed version 1 fixture migrating,
# and the Mac's save loaded and re-saved on the same frame, which must be the Mac's bytes.
param(
    [Parameter(Mandatory=$true)][string]$Repo,
    [Parameter(Mandatory=$true)][string]$Zig,
    [Parameter(Mandatory=$true)][string]$Output,
    [ValidateSet('build','desktop')][string]$Mode = 'build',
    # The Mac's save, written by the same commit's sandbox3d with the orbiter.
    [string]$MacSave = '',
    # Where a desktop run writes its logs, if not beside the install in $Output: so a second
    # attempt keeps the first's evidence and reuses its install.
    [string]$Evidence = '',
    # Only these sample runs (by name), for a second attempt at one that was interrupted.
    [string[]]$Only = @(),
    # Use only when the owner explicitly suspends the standing CPU cutoff.
    [switch]$IgnoreCpuLimit,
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
    $cpu = ((Get-Counter '\Processor(_Total)\% Processor Time' -SampleInterval 1 -MaxSamples 2).CounterSamples |
        Measure-Object CookedValue -Maximum).Maximum
    if ($cpu -gt 50) { throw 'PC exceeds the 50 percent cutoff' }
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
if ($Mode -eq 'build') {
    # The Vulkan test binaries require validation, synchronization included, themselves (AGENTS.md).
    Run-Child 'null-debug' $Zig @('build','test','-Dplatform=null','-Drhi=null','-j2','--summary','line') $Repo 120
    Run-Child 'vulkan-debug' $Zig @('build','test','vulkan-test','-Drhi=vulkan','-j2','--summary','line') $Repo 120
    # The orbiter's saves through its DLL, and the table's, optimized as a release is.
    Run-Child 'release' $Zig @('build','sandbox3d-test','abi-test','integration-test','-Drhi=vulkan','-Doptimize=ReleaseSafe','-j2','--summary','line') $Repo 120
    Run-Child 'install' $Zig @('build','install','-Drhi=vulkan','-Doptimize=ReleaseSafe','-j2','--summary','line','--prefix',(Join-Path $Output 'stage')) $Repo 120
    $relocated = Join-Path $Output 'relocated'
    if (Test-Path $relocated) { throw 'Stale relocated install' }
    Move-Item (Join-Path $Output 'stage') $relocated
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent().Name
    & icacls $relocated /deny "${identity}:(OI)(CI)(WD,AD,WA,WEA,DC,DE)" /T /Q | Out-Null
    if ($LASTEXITCODE -ne 0) { throw 'Read-only ACL failed' }
    Hash-Tree $relocated | Set-Content (Join-Path $Output 'installed.sha256')
    Write-Output 'Native suites and relocated install finished.'
    return
}

$relocated = Join-Path $Install 'relocated'
$sandbox3d = Join-Path $relocated 'bin\sandbox3d.exe'
if (-not (Test-Path $sandbox3d)) { throw 'Relocated sandbox3d.exe missing' }
if (-not (Test-Path (Join-Path $relocated 'content\orbiter\orbiter.dll'))) { throw 'Relocated orbiter.dll missing' }
if (-not $MacSave -or -not (Test-Path $MacSave)) { throw 'The Mac''s save is missing' }
$fixture = Join-Path $Repo 'samples\sandbox3d\testdata\saves\orbiter_v1.fsav'
if (-not (Test-Path $fixture)) { throw 'The version 1 fixture is missing' }
$macHash = (Get-FileHash $MacSave -Algorithm SHA256).Hash
$env:PATH = "$env:SystemRoot\System32;$env:SystemRoot"
# A private scratch user-data root, not the player's ambient mods or preferences.
$env:APPDATA = Join-Path $Output 'user'
[IO.Directory]::CreateDirectory($env:APPDATA) | Out-Null
Get-ChildItem Env: | Where-Object { $_.Name -like 'FOUNDRY_*' } | ForEach-Object { Remove-Item "Env:$($_.Name)" }
$failed = @()
$notes = @()
function Save-Dir([string]$Name) {
    $dir = Join-Path $Output "$Name.saves"
    [IO.Directory]::CreateDirectory($dir) | Out-Null
    return $dir
}
function Save-Hash([string]$Dir) { return (Get-FileHash (Join-Path $Dir 'world.fsav') -Algorithm SHA256).Hash }

# Each run: name, whether the orbiter is selected and consented, the save it starts from, the keys,
# the frames, and the lines its log must hold. A save is copied into the run's own directory, so
# a run never changes another's evidence.
$saved = 'f5: saved 10 entities, 3 packages and 1 storage records'
$exact = 'f9: the save was written under exactly this run''s packages'
$filled = 'f9: storage: 1 filled, 0 migrated, 0 with no way across, 0 started empty, 0 kept'
foreach ($layers in @('validation','off')) {
    $suffix = if ($layers -eq 'validation') { '-validation' } else { '' }
    $runs = @(
        @{ name="save$suffix"; orbiter=$true; from=''; keys='f5@300'; frames=360;
           want=@('orbiter: made its pair \(1 so far\)', $saved) },
        @{ name="restart$suffix"; orbiter=$true; from="save$suffix"; keys='f9@60'; frames=200;
           want=@($exact, $filled, 'orbiter: carried on from a save: turn \d+, spin held 0 ticks, pair 1') },
        @{ name="missing$suffix"; orbiter=$false; from="save$suffix"; keys='f9@60,f5@60'; frames=90;
           want=@('f9: the save was written with orbiter:content 2, which is missing now; 1 of its component types \(1 components\) were left out',
                  'f9: storage: 0 filled, 0 migrated, 0 with no way across, 0 started empty, 1 kept', $saved) },
        @{ name="fixture$suffix"; orbiter=$true; from=$fixture; keys='f9@60'; frames=200;
           want=@('f9: orbiter:content was version 1 in the save and is 2 now', 'orbiter: carried on from a save: turn 35, spin held 0 ticks, pair 1') },
        @{ name="mac$suffix"; orbiter=$true; from=$MacSave; keys='f9@60,f5@60'; frames=90;
           want=@($exact, $filled, $saved) }
    )
    foreach ($run in $runs) {
        $name = $run.name
        if ($Only -and ($Only -notcontains $name)) { continue }
        try {
            Assert-Idle
            Set-Layers $layers $name
            $dir = Save-Dir $name
            if ($run.from) {
                $source = if (Test-Path $run.from) { $run.from } else { Join-Path (Join-Path $Output "$($run.from).saves") 'world.fsav' }
                if (-not (Test-Path $source)) { throw "No save to start from: $($run.from)" }
                Copy-Item $source (Join-Path $dir 'world.fsav') -Force
            }
            $env:FOUNDRY_SANDBOX3D_SAVE_DIR = $dir
            $env:FOUNDRY_SANDBOX3D_KEYS = $run.keys
            $env:FOUNDRY_SANDBOX3D_FRAMES = "$($run.frames)"
            if ($run.orbiter) {
                $env:FOUNDRY_SANDBOX3D_PACKAGES = 'orbiter:content'
                $env:FOUNDRY_SANDBOX3D_NATIVE = 'orbiter:content'
            } else {
                Remove-Item Env:FOUNDRY_SANDBOX3D_PACKAGES, Env:FOUNDRY_SANDBOX3D_NATIVE -ErrorAction SilentlyContinue
            }
            Run-Child $name $sandbox3d $null $relocated 10
            Expect-Lines $name $run.want
            if (Select-String -Path (Join-Path $Output "$name.err.log") -Pattern '^warning\((sandbox3d|mod|scene|abi)\)|^error' -Quiet) {
                throw "Warnings in $name"
            }
            if ($name -like 'mac*') {
                $again = Save-Hash $dir
                if ($again -ne $macHash) { throw "The Mac's save re-saved as $again, not $macHash" }
                $notes += "${name}: the Mac's save re-saved as the same bytes, $macHash"
            }
            if ($name -like 'save*') { $notes += "${name}: wrote $(Save-Hash $dir)" }
            $notes += (Select-String -Path (Join-Path $Output "$name.err.log") -Pattern 'f5: saved|f9: loaded in' |
                ForEach-Object { "${name}: $($_.Line)" })
            Assert-Clean $layers $name
        } catch {
            Write-Output "FAILED $name : $_"
            $failed += $name
        }
    }
}
Remove-Item Env:FOUNDRY_SANDBOX3D_SAVE_DIR, Env:FOUNDRY_SANDBOX3D_KEYS, Env:FOUNDRY_SANDBOX3D_FRAMES, Env:FOUNDRY_SANDBOX3D_PACKAGES, Env:FOUNDRY_SANDBOX3D_NATIVE -ErrorAction SilentlyContinue
if (Compare-Object (Get-Content (Join-Path $Install 'installed.sha256')) (Hash-Tree $relocated)) { throw 'Install changed' }
$notes | Set-Content (Join-Path $Output 'desktop.notes.txt')
$notes | ForEach-Object { Write-Output $_ }
if ($failed) { throw "Sandbox3d runs failed: $($failed -join ', ')" }
Write-Output 'Desktop proofs passed.'
