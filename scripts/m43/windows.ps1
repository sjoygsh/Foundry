# M43 Step 7: text on Windows/Vulkan (text.md §11, Step 7), from M42's.
# `build` runs the native suites under validation, the glyph pages' and the glyph frame's
# readbacks among them (the frame within 3/255 of Metal's); the court's tests at ReleaseSafe; and
# stages a relocated, read-only ReleaseSafe install whose content hashes the Mac compares.
# `desktop` runs in the desktop session, from a scheduled task, from that install:
# - the court's three endings in its own font, and its win with `serif` selected;
# - the sandbox for 900 frames with its text panel.
# Each also runs under synchronization validation. A run passes only if no frame was skipped
# and no glyph dropped.
param(
    [Parameter(Mandatory=$true)][string]$Repo,
    [Parameter(Mandatory=$true)][string]$Zig,
    [Parameter(Mandatory=$true)][string]$Output,
    [ValidateSet('build','desktop')][string]$Mode = 'build',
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
    Run-Child 'null-debug' $Zig @('build','test','-Dplatform=null','-Drhi=null','-j2','--summary','line') $Repo
    Run-Child 'vulkan-debug' $Zig @('build','test','vulkan-test','-Drhi=vulkan','-j2','--summary','line') $Repo
    # The court's font tests and the pipeline's, optimized as a release is.
    Run-Child 'release' $Zig @('build','court-test','integration-test','-Drhi=vulkan','-Doptimize=ReleaseSafe','-j2','--summary','line') $Repo 120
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
$bin = Join-Path $relocated 'bin'
foreach ($exe in @('sandbox.exe','court.exe')) {
    if (-not (Test-Path (Join-Path $bin $exe))) { throw "Relocated $exe missing" }
}
$sandbox = Join-Path $bin 'sandbox.exe'
$court = Join-Path $bin 'court.exe'
$env:PATH = "$env:SystemRoot\System32;$env:SystemRoot"
# Private scratch user-data roots, not the player's ambient mods or preferences.
$env:APPDATA = Join-Path $Output 'user'
$env:FOUNDRY_COURT_SAVE_DIR = Join-Path $Output 'preferences'
foreach ($dir in @($env:APPDATA, $env:FOUNDRY_COURT_SAVE_DIR)) {
    [IO.Directory]::CreateDirectory($dir) | Out-Null
}
Get-ChildItem Env: | Where-Object { $_.Name -like 'FOUNDRY_*' } | ForEach-Object { Remove-Item "Env:$($_.Name)" }
$env:FOUNDRY_COURT_SAVE_DIR = Join-Path $Output 'preferences'
$failed = @()

# The court's endings, drawn in its own font (and with `serif`, in Roboto Slab under the same ID).
$ending = @('replay: \d+ tick hashes matched a fresh simulation', 'stopped after \d+ frames \(0 skipped\)',
    'cost frame work \(no pacing sleep, image acquire or present; includes scripted replay\): \d+ frames, median [\d.]+ms p95 [\d.]+ms',
    'text: [1-9]\d* frames in the theme''s face, [1-9]\d* glyphs drawn, \d+ rasterized, at most \d+ page\(s\), 0 dropped')
$courtRuns = @(
    @('court-validation-win','win','validation',''), @('court-validation-caught','caught','validation',''),
    @('court-validation-fell','fell','validation',''), @('court-validation-serif','win','validation','serif:content'),
    @('court-win','win','off',''), @('court-caught','caught','off',''), @('court-fell','fell','off',''),
    @('court-serif','win','off','serif:content')
)
foreach ($run in $courtRuns) {
    $name, $play, $layers, $packages = $run
    if ($Only -and ($Only -notcontains $name)) { continue }
    try {
        Assert-Idle
        Set-Layers $layers $name
        $env:FOUNDRY_COURT_PLAY = $play
        if ($packages) { $env:FOUNDRY_COURT_PACKAGES = $packages } else { Remove-Item Env:FOUNDRY_COURT_PACKAGES -ErrorAction SilentlyContinue }
        Run-Child $name $court $null $relocated 10
        $word = if ($play -eq 'win') { 'won' } else { $play }
        $from = if ($packages) { 'serif:content' } else { 'court:content' }
        Expect-Lines $name ($ending + "phase $word at tick \d+" + "the screens are drawn from court:ui\.theme, in court:fonts\.body from $from at \d+ pixels")
        Assert-Clean $layers $name
    } catch {
        Write-Output "FAILED $name : $_"
        $failed += $name
    }
}
Remove-Item Env:FOUNDRY_COURT_PLAY, Env:FOUNDRY_COURT_PACKAGES -ErrorAction SilentlyContinue

# The sandbox, 900 frames with its text panel in five sizes.
$panel = @('text: [1-9]\d* frames of the text panel, [1-9]\d* glyphs drawn in all, \d+ rasterized, at most \d+ page\(s\), 0 dropped')
$sandboxRuns = @(@('sandbox-validation','validation'), @('sandbox','off'))
foreach ($run in $sandboxRuns) {
    $name, $layers = $run
    if ($Only -and ($Only -notcontains $name)) { continue }
    try {
        Assert-Idle
        Set-Layers $layers $name
        $env:FOUNDRY_SANDBOX_FRAMES = '900'
        Run-Child $name $sandbox $null $relocated 10
        Expect-Lines $name $panel
        $text = Get-Content (Join-Path $Output "$name.err.log") -Raw
        if ($text -match 'frame\(s\) skipped') { throw "Frames skipped: $name" }
        Assert-Clean $layers $name
    } catch {
        Write-Output "FAILED $name : $_"
        $failed += $name
    }
}
Remove-Item Env:FOUNDRY_SANDBOX_FRAMES -ErrorAction SilentlyContinue
if (Compare-Object (Get-Content (Join-Path $Install 'installed.sha256')) (Hash-Tree $relocated)) { throw 'Install changed' }
if (Get-ChildItem $env:FOUNDRY_COURT_SAVE_DIR) { throw 'Scripted run wrote preferences' }
if ($failed) { throw "Sample runs failed: $($failed -join ', ')" }
Write-Output 'Desktop proofs passed.'
