# M44 Step 12: game UI on Windows/Vulkan (game-ui.md §13, Step 12), from M43's.
# `pins` runs render2d's Vulkan readbacks alone, to read the frames' hashes before they are pinned.
# `build` runs the native suites under validation, the paragraph and distance frames among them
# (the distance frame within 3/255 of Metal's); the court's tests at ReleaseSafe; and stages a
# relocated, read-only ReleaseSafe install whose content hashes the Mac compares.
# `desktop` runs in the desktop session, from a scheduled task, from that install:
# - the court's `menus` script, plain and with `compact`, every screen and both questions;
# - the sandbox for 900 frames with its text panel;
# - the sandbox's notes driven by real keys and clicks: typing, a double-click's word, and the
#   Ctrl chords for copy, paste, select all and undo, read back from the Windows clipboard.
# Each scripted run also runs under synchronization validation. A run passes only if no frame
# was skipped, no glyph dropped, no binding missing, and the A750's budgets hold.
param(
    [Parameter(Mandatory=$true)][string]$Repo,
    [Parameter(Mandatory=$true)][string]$Zig,
    [Parameter(Mandatory=$true)][string]$Output,
    [ValidateSet('pins','build','desktop')][string]$Mode = 'build',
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
# A timing line's p95, in milliseconds, held to the A750's budget (game-ui.md §13.2).
function Assert-Budget([string]$Name, [string]$Line, [double]$Budget) {
    $text = Get-Content (Join-Path $Output "$Name.err.log") -Raw
    $match = [regex]::Match($text, [regex]::Escape($Line) + '[^\n]*?median ([\d.]+)ms p95 ([\d.]+)ms')
    if (-not $match.Success) { throw "No timing line: $Name lacks '$Line'" }
    $p95 = [double]::Parse($match.Groups[2].Value, [Globalization.CultureInfo]::InvariantCulture)
    Write-Output ("{0}: {1} median {2} ms p95 {3} ms, budget {4} ms" -f $Name, $Line, $match.Groups[1].Value, $p95, $Budget)
    if ($p95 -gt $Budget) { throw "Over budget: $Name $Line p95 $p95 ms" }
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
if ($Mode -eq 'pins') {
    Run-Child 'pins' $Zig @('build','render2d-test','-Drhi=vulkan','-j2','--summary','line') $Repo 60 -AllowFail
    Get-Content (Join-Path $Output 'pins.err.log') | Select-String -Pattern "error: '|expected|found|Build Summary"
    return
}
if ($Mode -eq 'build') {
    # The Vulkan test binaries require validation, synchronization included, themselves (AGENTS.md).
    Run-Child 'null-debug' $Zig @('build','test','-Dplatform=null','-Drhi=null','-j2','--summary','line') $Repo
    Run-Child 'vulkan-debug' $Zig @('build','test','vulkan-test','-Drhi=vulkan','-j2','--summary','line') $Repo
    # The court's screens and the pipeline's, optimized as a release is.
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
if (-not (Test-Path (Join-Path $relocated 'content\compact.fpk'))) { throw 'Relocated compact.fpk missing' }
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

# The court's menus, every screen and both questions by presses, plain and with `compact`.
$layoutNames = @('title','pause','options','controls')
$menus = @('replay: \d+ tick hashes matched a fresh simulation', 'stopped after \d+ frames \(0 skipped\)',
    'text: [1-9]\d* frames in the theme''s face, [1-9]\d* glyphs drawn, \d+ rasterized, at most \d+ page\(s\), 0 dropped') +
    ($layoutNames | ForEach-Object { "layout court:layouts\.$_\: 0 missing, 0 unused" })
$courtRuns = @(
    @('court-validation-menus','validation',''), @('court-validation-compact','validation','compact:content'),
    @('court-menus','off',''), @('court-compact','off','compact:content')
)
foreach ($run in $courtRuns) {
    $name, $layers, $packages = $run
    if ($Only -and ($Only -notcontains $name)) { continue }
    try {
        Assert-Idle
        Set-Layers $layers $name
        $env:FOUNDRY_COURT_PLAY = 'menus'
        if ($packages) { $env:FOUNDRY_COURT_PACKAGES = $packages } else { Remove-Item Env:FOUNDRY_COURT_PACKAGES -ErrorAction SilentlyContinue }
        Run-Child $name $court $null $relocated 10
        Expect-Lines $name $menus
        if ($layers -eq 'off') { Assert-Budget $name 'cost ui.options' 0.5 }
        Assert-Clean $layers $name
    } catch {
        Write-Output "FAILED $name : $_"
        $failed += $name
    }
}
Remove-Item Env:FOUNDRY_COURT_PLAY, Env:FOUNDRY_COURT_PACKAGES -ErrorAction SilentlyContinue

# The sandbox, 900 frames with its text panel: nothing dropped, nothing rasterized once warm.
$panel = @('text: [1-9]\d* frames of the text panel, [1-9]\d* glyphs drawn in all, \d+ rasterized, 0 of them after the first 60 frames, at most \d+ page\(s\), 0 dropped')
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
        # The distance glyph's 0.5 ms is the M5's (game-ui.md §13.2); the A750's is recorded.
        if ($layers -eq 'off') { Assert-Budget $name 'cost distance glyph' ([double]::MaxValue) }
        Assert-Clean $layers $name
    } catch {
        Write-Output "FAILED $name : $_"
        $failed += $name
    }
}
Remove-Item Env:FOUNDRY_SANDBOX_FRAMES -ErrorAction SilentlyContinue

# The notes, by real input: the OS's click count and the Ctrl chords, read back from the
# Windows clipboard (game-ui.md §8). keybd_event and mouse_event reach the window as a
# person's keys and clicks do, through SDL's own event path.
if (-not $Only -or ($Only -contains 'notes-input')) {
    $name = 'notes-input'
    try {
        Assert-Idle
        Set-Layers 'off' $name
        Add-Type -AssemblyName System.Windows.Forms
        Add-Type @'
using System; using System.Runtime.InteropServices; using System.Text;
public static class M44Input {
    public delegate bool EnumProc(IntPtr h, IntPtr l);
    [DllImport("user32.dll")] public static extern bool EnumWindows(EnumProc f, IntPtr l);
    [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
    [DllImport("user32.dll", CharSet=CharSet.Unicode)] public static extern int GetWindowText(IntPtr h, StringBuilder s, int n);
    [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr h);
    [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr h);
    [DllImport("user32.dll")] public static extern bool ClientToScreen(IntPtr h, ref POINT p);
    [DllImport("user32.dll")] public static extern bool SetCursorPos(int x, int y);
    [DllImport("user32.dll")] public static extern void keybd_event(byte vk, byte scan, uint flags, UIntPtr extra);
    [DllImport("user32.dll")] public static extern void mouse_event(uint flags, int dx, int dy, uint data, UIntPtr extra);
    [DllImport("user32.dll")] public static extern uint MapVirtualKey(uint code, uint type);
    [DllImport("user32.dll")] public static extern uint GetDpiForWindow(IntPtr h);
    public struct POINT { public int X; public int Y; }
    public static IntPtr Find(uint pid, string title) {
        IntPtr found = IntPtr.Zero;
        EnumWindows((h, l) => {
            uint p; GetWindowThreadProcessId(h, out p);
            var s = new StringBuilder(256); GetWindowText(h, s, 256);
            if (p == pid && IsWindowVisible(h) && s.ToString() == title) { found = h; return false; }
            return true;
        }, IntPtr.Zero);
        return found;
    }
    public static void Key(byte vk, bool up) { keybd_event(vk, (byte)MapVirtualKey(vk, 0), up ? 2u : 0u, UIntPtr.Zero); }
    public static void Click() { mouse_event(2, 0, 0, 0, UIntPtr.Zero); mouse_event(4, 0, 0, 0, UIntPtr.Zero); }
}
'@
        $stdout = Join-Path $Output "$name.out.log"
        $stderr = Join-Path $Output "$name.err.log"
        if ((Test-Path $stdout) -or (Test-Path $stderr)) { throw "Stale evidence: $name" }
        $env:FOUNDRY_SANDBOX_FRAMES = '2400'
        $child = Start-Process -FilePath $sandbox -WorkingDirectory $relocated -PassThru -RedirectStandardOutput $stdout -RedirectStandardError $stderr
        try {
            $null = $child.Handle
            $hwnd = [IntPtr]::Zero
            $deadline = (Get-Date).AddSeconds(30)
            while ($hwnd -eq [IntPtr]::Zero -and (Get-Date) -lt $deadline) { Start-Sleep -Milliseconds 250; $hwnd = [M44Input]::Find([uint32]$child.Id, 'Foundry Sandbox') }
            if ($hwnd -eq [IntPtr]::Zero) { throw 'No sandbox window' }
            $placed = $null
            while (-not $placed -and (Get-Date) -lt $deadline) {
                Start-Sleep -Milliseconds 250
                $placed = [regex]::Match((Get-Content $stderr -Raw -ErrorAction SilentlyContinue), 'notes at \((\d+), (\d+)\), (\d+) by (\d+) points, at scale ([\d.]+)')
                if (-not $placed.Success) { $placed = $null }
            }
            if (-not $placed) { throw 'The sandbox did not place its notes' }
            $x, $y, $w, $h, $scale = 1..5 | ForEach-Object { [double]::Parse($placed.Groups[$_].Value, [Globalization.CultureInfo]::InvariantCulture) }
            $origin = New-Object M44Input+POINT
            [void][M44Input]::ClientToScreen($hwnd, [ref]$origin)
            function Point([double]$px, [double]$py) { [void][M44Input]::SetCursorPos([int]($origin.X + $px * $scale), [int]($origin.Y + $py * $scale)) }
            function Tap([byte]$vk) { [M44Input]::Key($vk, $false); Start-Sleep -Milliseconds 40; [M44Input]::Key($vk, $true); Start-Sleep -Milliseconds 60 }
            function Chord([byte]$vk) { [M44Input]::Key(0x11, $false); Start-Sleep -Milliseconds 40; Tap $vk; [M44Input]::Key(0x11, $true); Start-Sleep -Milliseconds 200 }
            # The Alt tap lets a background process take the foreground.
            [M44Input]::Key(0x12, $false); [M44Input]::Key(0x12, $true)
            [void][M44Input]::SetForegroundWindow($hwnd)
            Start-Sleep -Milliseconds 500
            # Focus the notes, and type two words. The first click may only activate the window,
            # so a second, well apart from it, focuses them.
            Point ($x + 20) ($y + 20); [M44Input]::Click(); Start-Sleep -Milliseconds 800
            [M44Input]::Click(); Start-Sleep -Milliseconds 400
            foreach ($c in 'ALPHA BETA'.ToCharArray()) { Tap ([byte][char]$c) }
            Start-Sleep -Milliseconds 300
            # A double-click past the line's end takes the word before it: the OS's click count.
            Point ($x + $w - 20) ($y + 16); [M44Input]::Click(); Start-Sleep -Milliseconds 60; [M44Input]::Click(); Start-Sleep -Milliseconds 300
            [System.Windows.Forms.Clipboard]::Clear()
            Chord 0x43
            $word = [System.Windows.Forms.Clipboard]::GetText()
            # Paste over it, then all of it copied.
            [System.Windows.Forms.Clipboard]::SetText('gamma')
            Chord 0x56
            Chord 0x41
            Chord 0x43
            $pasted = [System.Windows.Forms.Clipboard]::GetText()
            # Undo the paste, and copy all again.
            Chord 0x5A
            Chord 0x41
            Chord 0x43
            $undone = [System.Windows.Forms.Clipboard]::GetText()
            "word '$word'; pasted '$pasted'; undone '$undone'" | Set-Content (Join-Path $Output "$name.result.txt")
            Write-Output "$name : word '$word'; pasted '$pasted'; undone '$undone'"
            if ($word -ne 'beta') { throw "Double-click copied '$word'" }
            if ($pasted -ne 'alpha gamma') { throw "Paste gave '$pasted'" }
            if ($undone -ne 'alpha beta') { throw "Undo gave '$undone'" }
            if (-not $child.WaitForExit(120000)) { throw 'The sandbox did not finish' }
            if ($child.ExitCode -ne 0) { throw "$name exited $($child.ExitCode)" }
        } finally {
            if (-not $child.HasExited) { & taskkill.exe /PID $child.Id /T /F | Out-Null }
            $child.Dispose()
        }
        Set-Content (Join-Path $Output "$name.passed") "$name passed"
    } catch {
        Write-Output "FAILED $name : $_"
        $failed += $name
    }
    Remove-Item Env:FOUNDRY_SANDBOX_FRAMES -ErrorAction SilentlyContinue
}
if (Compare-Object (Get-Content (Join-Path $Install 'installed.sha256')) (Hash-Tree $relocated)) { throw 'Install changed' }
if (Get-ChildItem $env:FOUNDRY_COURT_SAVE_DIR) { throw 'Scripted run wrote preferences' }
if ($failed) { throw "Sample runs failed: $($failed -join ', ')" }
Write-Output 'Desktop proofs passed.'
