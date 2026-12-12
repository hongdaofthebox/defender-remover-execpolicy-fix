#Requires -Version 5.1
<#
.SYNOPSIS
    Defender Remover - Restricted Execution Policy Fix (launcher variant).

.DESCRIPTION
    What this does (作用):
      Windows Defender Remover v13.x is shipped as a .NET launcher. At startup it
      extracts its payload to %TEMP%\Script_Run_Payload and then executes

          & "$WorkDir\Script_Run.ps1"

      inside an in-process PowerShell runspace. On any machine whose effective
      execution policy resolves to Restricted (the default on Windows client),
      loading that .ps1 file raises "running scripts is disabled on this system".
      Script_Run.ps1 sets $ErrorActionPreference = "Stop", so the exception is
      fatal and the launcher exits at once: the window flashes and disappears.

      This script makes the tool usable on such machines:
        * Auto      - diagnose, temporarily allow script execution for the
                      current user, launch the tool, then put the policy back.
        * Payload   - skip the broken launcher entirely and run the already
                      extracted payload with -ExecutionPolicy Bypass.
        * Diagnose  - print OS / policy / Defender state and exit.
        * Detect    - only report whether the crash reproduces.
        * Restore   - undo the policy change recorded by a previous run.

      It changes nothing about Defender itself. All removal work is still done by
      the upstream tool - this variant only fixes how it is started.

.PARAMETER Mode
    Auto (default), Diagnose, Payload, Restore or Detect.

.PARAMETER ExePath
    Path to Defender.Remover.*.exe. Defaults to the usual Downloads location.

.PARAMETER KeepPolicy
    Leave the execution policy change in place after the tool exits (so that
    double-clicking the .exe works from now on).

.PARAMETER LaunchTimeoutSeconds
    How long to wait for the launcher to prove it is alive. Default 8.

.EXAMPLE
    .\Run-DefenderRemover.ps1 -Mode Diagnose

.EXAMPLE
    .\Run-DefenderRemover.ps1 -Mode Auto

.EXAMPLE
    .\Run-DefenderRemover.ps1 -Mode Payload
#>
[CmdletBinding()]
param(
    [ValidateSet('Auto', 'Diagnose', 'Payload', 'Restore', 'Detect')]
    [string]$Mode = 'Auto',

    [string]$ExePath = (Join-Path $env:USERPROFILE 'Downloads\Defender.Remover.13.exe'),

    [switch]$KeepPolicy,

    [int]$LaunchTimeoutSeconds = 8
)

$ErrorActionPreference = 'Stop'
$script:Version   = '1.0.0'
$script:StateDir  = Join-Path $env:LOCALAPPDATA 'DefenderRemoverFix'
$script:StateFile = Join-Path $script:StateDir 'state.json'
$script:LogDir    = Join-Path $script:StateDir 'logs'
$script:PayloadDir = Join-Path $env:TEMP 'Script_Run_Payload'

# ---------------------------------------------------------------------------
# Output helpers
# ---------------------------------------------------------------------------
function Write-Step { param([string]$Text) Write-Host "==> $Text" -ForegroundColor Cyan }
function Write-Ok   { param([string]$Text) Write-Host "  [OK]   $Text" -ForegroundColor Green }
function Write-Warn { param([string]$Text) Write-Host "  [WARN] $Text" -ForegroundColor Yellow }
function Write-Fail { param([string]$Text) Write-Host "  [FAIL] $Text" -ForegroundColor Red }
function Write-Info { param([string]$Text) Write-Host "         $Text" -ForegroundColor Gray }

function Test-Admin {
    $id = [Security.Principal.WindowsIdentity]::GetCurrent()
    (New-Object Security.Principal.WindowsPrincipal $id).IsInRole(
        [Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Assert-Elevated {
    if (Test-Admin) { return }
    Write-Warn 'not elevated - relaunching with administrator rights'
    $argList = @(
        '-NoProfile', '-ExecutionPolicy', 'Bypass',
        '-File', "`"$PSCommandPath`"",
        '-Mode', $Mode
    )
    if ($PSBoundParameters.ContainsKey('ExePath')) { $argList += @('-ExePath', "`"$ExePath`"") }
    if ($KeepPolicy) { $argList += '-KeepPolicy' }
    Start-Process -FilePath 'powershell.exe' -Verb RunAs -ArgumentList $argList
    exit 0
}

# ---------------------------------------------------------------------------
# State
# ---------------------------------------------------------------------------
function Initialize-StateDir {
    foreach ($d in @($script:StateDir, $script:LogDir)) {
        if (-not (Test-Path -LiteralPath $d)) {
            New-Item -ItemType Directory -Path $d -Force | Out-Null
        }
    }
}

function Read-State {
    if (Test-Path -LiteralPath $script:StateFile) {
        try { return Get-Content -LiteralPath $script:StateFile -Raw | ConvertFrom-Json }
        catch { return $null }
    }
    return $null
}

function Save-State {
    param([string]$PreviousCurrentUser, [string]$PreviousEffective, [string]$Note)
    $state = [ordered]@{
        timestamp         = (Get-Date).ToString('s')
        previousCurrentUser = $PreviousCurrentUser
        previousEffective = $PreviousEffective
        note              = $Note
    }
    $state | ConvertTo-Json | Set-Content -LiteralPath $script:StateFile -Encoding UTF8
}

# ---------------------------------------------------------------------------
# Execution policy
# ---------------------------------------------------------------------------
function Get-PolicyMatrix {
    $scopes = 'MachinePolicy', 'UserPolicy', 'Process', 'CurrentUser', 'LocalMachine'
    $out = [ordered]@{}
    foreach ($s in $scopes) {
        $out[$s] = [string](Get-ExecutionPolicy -Scope $s)
    }
    $out['Effective'] = [string](Get-ExecutionPolicy)
    return $out
}

function Test-PolicyBlocksScripts {
    # Restricted / AllSigned without a signed script both break the launcher.
    $effective = [string](Get-ExecutionPolicy)
    return ($effective -in @('Restricted', 'AllSigned'))
}

function Enable-ScriptExecution {
    <#
        Returns an object describing what was changed, so it can be undone.
        CurrentUser scope needs no administrator rights and is honoured by the
        PowerShell runspace the launcher hosts - which is the whole trick.
    #>
    $previousCurrentUser = [string](Get-ExecutionPolicy -Scope CurrentUser)
    $previousEffective   = [string](Get-ExecutionPolicy)

    Set-ExecutionPolicy -Scope CurrentUser -ExecutionPolicy Bypass -Force -ErrorAction Stop

    return [pscustomobject]@{
        PreviousCurrentUser = $previousCurrentUser
        PreviousEffective   = $previousEffective
        Changed             = ([string](Get-ExecutionPolicy -Scope CurrentUser) -eq 'Bypass')
    }
}

function Restore-ScriptExecution {
    param([string]$PreviousCurrentUser)

    $key = 'HKCU:\SOFTWARE\Microsoft\PowerShell\1\ShellIds\Microsoft.PowerShell'
    if ([string]::IsNullOrWhiteSpace($PreviousCurrentUser) -or $PreviousCurrentUser -eq 'Undefined') {
        # Dropping the value restores the inherited default instead of pinning
        # the scope to "Undefined", which Set-ExecutionPolicy cannot express.
        Remove-ItemProperty -Path $key -Name 'ExecutionPolicy' -ErrorAction SilentlyContinue
    }
    else {
        Set-ExecutionPolicy -Scope CurrentUser -ExecutionPolicy $PreviousCurrentUser -Force -ErrorAction SilentlyContinue
    }
}

# ---------------------------------------------------------------------------
# System facts
# ---------------------------------------------------------------------------
function Get-SystemFacts {
    $os = Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion'
    $defender = $null
    try {
        $defender = Get-MpComputerStatus -ErrorAction Stop |
            Select-Object AntivirusEnabled, RealTimeProtectionEnabled, IsTamperProtected, AMRunningMode
    }
    catch { }

    [pscustomobject]@{
        ProductName  = $os.ProductName
        DisplayVer   = $os.DisplayVersion
        Build        = '{0}.{1}' -f $os.CurrentBuild, $os.UBR
        Edition      = $os.EditionID
        Admin        = (Test-Admin)
        Policy       = (Get-PolicyMatrix)
        Defender     = $defender
        WinDefend    = $(if ($s = Get-Service WinDefend -ErrorAction SilentlyContinue) { $s.Status } else { 'absent' })
        PayloadReady = (Test-Payload)
    }
}

function Test-Payload {
    if (-not (Test-Path -LiteralPath $script:PayloadDir)) { return $false }
    $required = @('Script_Run.ps1', 'PowerRun.exe')
    foreach ($name in $required) {
        if (-not (Test-Path -LiteralPath (Join-Path $script:PayloadDir $name))) { return $false }
    }
    return $true
}

function Show-Diagnose {
    $f = Get-SystemFacts
    Write-Step 'System'
    Write-Info "OS            : $($f.ProductName) $($f.DisplayVer) (build $($f.Build))"
    Write-Info "Edition       : $($f.Edition)"
    Write-Info "Elevated      : $($f.Admin)"
    Write-Info "WinDefend     : $($f.WinDefend)"
    if ($f.Defender) {
        Write-Info "Defender AV   : enabled=$($f.Defender.AntivirusEnabled) realtime=$($f.Defender.RealTimeProtectionEnabled) tamper=$($f.Defender.IsTamperProtected) mode=$($f.Defender.AMRunningMode)"
    }

    Write-Step 'Execution policy'
    foreach ($scope in $f.Policy.Keys) {
        Write-Info ('{0,-13}: {1}' -f $scope, $f.Policy[$scope])
    }

    Write-Step 'Verdict'
    if (Test-PolicyBlocksScripts) {
        Write-Fail 'policy blocks script files - the packaged launcher will exit immediately (flash crash)'
        Write-Info 'run with -Mode Auto (or -Mode Payload) to work around it'
    }
    else {
        Write-Ok 'policy allows script files - the packaged launcher should start normally'
    }

    Write-Step 'Launcher payload'
    if ($f.PayloadReady) {
        Write-Ok "extracted payload present: $script:PayloadDir"
    }
    else {
        Write-Warn "no complete payload at $script:PayloadDir (run the .exe once to extract it)"
    }

    $launcher = Resolve-LauncherPath
    if ($launcher) {
        Write-Step 'Launcher binary'
        Write-Info $launcher
        Write-Info ('SHA256    : {0}' -f (Get-FileHash -LiteralPath $launcher -Algorithm SHA256).Hash)
        Write-Info ('Signature : {0}' -f (Get-AuthenticodeSignature -LiteralPath $launcher).Status)
    }
    elseif (Test-Payload) {
        Write-Warn "launcher not found, but the extracted payload is usable (this is normal after Defender quarantined the .exe)"
    }
    else {
        Write-Fail "launcher not found: $ExePath"
    }
}

# ---------------------------------------------------------------------------
# Launching
# ---------------------------------------------------------------------------
function Invoke-LauncherAndWatch {
    <#
        Starts the .exe and decides whether it survived startup. Returns an
        object with .Alive, .ExitCode and .PayloadReady.
    #>
    param([string]$Path, [int]$TimeoutSeconds)

    if (-not (Test-Path -LiteralPath $Path)) {
        throw "launcher not found: $Path"
    }

    Write-Step "Starting $([IO.Path]::GetFileName($Path))"
    $proc = Start-Process -FilePath $Path -PassThru
    Write-Info "pid $($proc.Id), waiting up to ${TimeoutSeconds}s for it to settle"

    $deadline = (Get-Date).AddSeconds($TimeoutSeconds)
    while ((Get-Date) -lt $deadline) {
        Start-Sleep -Milliseconds 500
        $proc.Refresh()
        if ($proc.HasExited) { break }
    }

    $proc.Refresh()
    if ($proc.HasExited) {
        return [pscustomobject]@{
            Alive        = $false
            ExitCode     = $proc.ExitCode
            PayloadReady = (Test-Payload)
            Pid          = $proc.Id
        }
    }

    return [pscustomobject]@{
        Alive        = $true
        ExitCode     = $null
        PayloadReady = (Test-Payload)
        Pid          = $proc.Id
    }
}

function Invoke-Payload {
    <#
        Runs the already extracted Script_Run.ps1 directly, bypassing the
        launcher. This is the same script the .exe would have run, so the menu
        and the removal logic are unchanged.
    #>
    if (-not (Test-Payload)) {
        throw "payload incomplete at $script:PayloadDir - run -Mode Auto once so the .exe extracts it"
    }

    $script = Join-Path $script:PayloadDir 'Script_Run.ps1'
    Write-Step 'Running extracted payload directly'
    Write-Info "powershell.exe -NoProfile -ExecutionPolicy Bypass -File `"$script`""

    $ps = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
    Start-Process -FilePath $ps -ArgumentList @(
        '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "`"$script`""
    ) -Wait
}

# ---------------------------------------------------------------------------
# Launcher discovery
# ---------------------------------------------------------------------------
function Resolve-LauncherPath {
    <#
        Returns the path of Defender.Remover*.exe, or $null. A hard-coded path
        breaks as soon as Defender quarantines the file, the version changes or
        the user keeps it somewhere else, so search Downloads as a fallback.
    #>
    if ($ExePath -and (Test-Path -LiteralPath $ExePath)) { return $ExePath }

    $downloads = Join-Path $env:USERPROFILE 'Downloads'
    if (Test-Path -LiteralPath $downloads) {
        $hit = Get-ChildItem -LiteralPath $downloads -Filter 'Defender.Remover*.exe' -ErrorAction SilentlyContinue |
            Sort-Object LastWriteTime -Descending |
            Select-Object -First 1
        if ($hit) { return $hit.FullName }
    }

    return $null
}

# ---------------------------------------------------------------------------
# Main
# ---------------------------------------------------------------------------
Initialize-StateDir
$stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
$log = Join-Path $script:LogDir "run-$stamp.log"
Start-Transcript -LiteralPath $log -Force | Out-Null

try {
    Write-Host ''
    Write-Host "mode: $Mode" -ForegroundColor DarkGray
    Write-Host ''

    switch ($Mode) {

        'Diagnose' { Show-Diagnose }

        'Detect' {
            $facts = Get-SystemFacts
            $launcher = Resolve-LauncherPath
            if (-not $launcher) {
                Write-Warn 'launcher .exe not found - nothing to reproduce'
                break
            }
            if (-not (Test-PolicyBlocksScripts)) {
                Write-Ok "policy is '$($facts.Policy.Effective)' - nothing to fix"
                break
            }
            Write-Warn "policy is '$($facts.Policy.Effective)' - reproducing the crash"
            $r = Invoke-LauncherAndWatch -Path $ExePath -TimeoutSeconds $LaunchTimeoutSeconds
            if ($r.Alive) {
                Write-Warn 'launcher stayed open - crash did not reproduce here'
                Write-Info "pid $($r.Pid) is still running; close it manually"
            }
            else {
                Write-Ok "crash reproduced (exit code $($r.ExitCode))"
                if ($r.PayloadReady) { Write-Info 'payload was extracted before exit' }
            }
        }

        'Restore' {
            $state = Read-State
            if (-not $state) {
                Write-Warn 'no saved state - nothing to restore'
                Write-Info 'if you want the default back manually:'
                Write-Info "  Remove-ItemProperty 'HKCU:\SOFTWARE\Microsoft\PowerShell\1\ShellIds\Microsoft.PowerShell' -Name ExecutionPolicy"
                break
            }
            Write-Step "restoring CurrentUser policy to '$($state.previousCurrentUser)' (saved $($state.timestamp))"
            Restore-ScriptExecution -PreviousCurrentUser $state.previousCurrentUser
            Write-Ok "effective policy is now '$([string](Get-ExecutionPolicy))'"
            Remove-Item -LiteralPath $script:StateFile -Force -ErrorAction SilentlyContinue
        }

        'Payload' {
            Invoke-Payload
        }

        default {
            Assert-Elevated

            $facts = Get-SystemFacts
            $launcher = Resolve-LauncherPath

            if (-not $launcher) {
                Write-Warn 'launcher .exe not found'
                if ($facts.PayloadReady) {
                    Write-Info 'falling back to the payload that a previous run already extracted'
                    Invoke-Payload
                    break
                }
                Write-Fail 'nothing to run - download Defender.Remover.exe from the upstream releases, or use the source zip'
                exit 1
            }

            if (-not (Test-PolicyBlocksScripts)) {
                Write-Ok "policy '$($facts.Policy.Effective)' already allows scripts - launching normally"
                $r = Invoke-LauncherAndWatch -Path $launcher -TimeoutSeconds $LaunchTimeoutSeconds
                if (-not $r.Alive) { Write-Warn "launcher exited early (code $($r.ExitCode))" }
                break
            }

            Write-Warn "policy '$($facts.Policy.Effective)' blocks script files - patching launch path"
            $change = Enable-ScriptExecution
            Save-State -PreviousCurrentUser $change.PreviousCurrentUser -PreviousEffective $change.PreviousEffective -Note 'auto'
            Write-Ok "CurrentUser scope set to Bypass (was '$($change.PreviousCurrentUser)')"

            try {
                $r = Invoke-LauncherAndWatch -Path $launcher -TimeoutSeconds $LaunchTimeoutSeconds

                if ($r.Alive) {
                    Write-Ok 'launcher is running - the tool window should now be visible'
                    Write-Info 'pick Y / A / S inside the tool. It forces a reboot 10 seconds after Y or A.'
                    Write-Host ''
                    Write-Host 'Waiting for the tool to finish...' -ForegroundColor DarkGray
                    while (-not (Get-Process -Id $r.Pid -ErrorAction SilentlyContinue)) { Start-Sleep -Seconds 2 }
                }
                else {
                    Write-Fail "launcher still exited early (code $($r.ExitCode))"
                    if ($r.PayloadReady) {
                        Write-Warn 'launcher is broken but its payload is on disk - falling back'
                        Invoke-Payload
                    }
                    else {
                        Write-Info 'no payload was extracted either; run -Mode Diagnose and report the output'
                    }
                }
            }
            finally {
                if ($KeepPolicy) {
                    Write-Warn "execution policy left at Bypass (CurrentUser); undo with -Mode Restore"
                }
                else {
                    Restore-ScriptExecution -PreviousCurrentUser $change.PreviousCurrentUser
                    Write-Ok "execution policy restored to '$([string](Get-ExecutionPolicy))'"
                    Remove-Item -LiteralPath $script:StateFile -Force -ErrorAction SilentlyContinue
                }
            }
        }
    }
}
catch {
    Write-Fail $_.Exception.Message
    Write-Info "log: $log"
    exit 1
}
finally {
    try { Stop-Transcript | Out-Null } catch { }
}
