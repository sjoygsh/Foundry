# M44 Step 12: the PC's checkout, from M43's. Clones Foundry if absent, fetches the Mac's unpushed
# commits from a bundle, checks out $Commit, and then extracts $Overlay (a tar of the step's
# uncommitted files) over it, printing each file's SHA256 for the Mac to compare.
param([Parameter(Mandatory=$true)][string]$Commit, [string]$Overlay = '')
$ErrorActionPreference = 'Stop'
[Diagnostics.Process]::GetCurrentProcess().PriorityClass = 'BelowNormal'
function Invoke-Git { $ErrorActionPreference = 'Continue'; & git.exe @args 2>&1 | Out-String | Write-Verbose; if ($LASTEXITCODE -ne 0) { throw "git $args exited $LASTEXITCODE" } }
$repo = Join-Path $env:USERPROFILE 'src\Foundry-m44'
$bundle = Join-Path $env:USERPROFILE 'm44\m44.bundle'
if (-not (Test-Path $repo)) {
    Invoke-Git -c core.autocrlf=false clone --quiet https://github.com/sjoygsh/Foundry.git $repo
}
Set-Location $repo
Invoke-Git config core.autocrlf false
Invoke-Git bundle verify $bundle 2>&1 | Out-Null
Invoke-Git fetch --quiet $bundle "refs/heads/main:refs/remotes/bundle/m44"
Invoke-Git -c advice.detachedHead=false checkout --quiet --detach $Commit
$head = (& git.exe rev-parse HEAD).Trim()
if ($head -ne $Commit) { throw "HEAD is $head" }
"checked out $head"
if ($Overlay) {
    & tar.exe -xf $Overlay -C $repo
    if ($LASTEXITCODE -ne 0) { throw 'Overlay extraction failed' }
    & git.exe status --short -uall | ForEach-Object {
        $path = $_.Substring(3)
        "{0} {1}" -f (Get-FileHash (Join-Path $repo $path) -Algorithm SHA256).Hash.ToLower(), $path
    }
}
