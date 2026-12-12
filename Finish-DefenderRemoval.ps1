#Requires -Version 5.1
<#
.SYNOPSIS
    Finishes a partial Defender Remover run (e.g. after option A left the core behind).

.DESCRIPTION
    Why this is needed (作用):
      "Defender Remover" option A only applies policy + registry deletions. While
      WdFilter / WinDefend are loaded, the Defender filter driver silently refuses
      the deletion of its own service keys, so the run ends up partial: the
      Security Center / Sgrm / MsSec* keys are gone, but WinDefend, WdFilter,
      WdBoot, WdNisSvc, WdNisDrv survive and Defender keeps running.

      Deleting them while the driver is loaded cannot work, no matter which tool
      or which privilege level is used. The only reliable order is:

          Phase 1 (Prepare): disable the services, then reboot
          Phase 2 (Remove) : with nothing loaded, delete keys + files + policies
          Phase 3 (Verify) : confirm

      This script runs the right phase automatically based on whether WinDefend
      is currently running, and logs every step.

.PARAMETER Phase
    Auto (default), Prepare, Remove or Verify.

.EXAMPLE
    .\Finish-DefenderRemoval.ps1
#>
[CmdletBinding()]
param(
    [ValidateSet('Auto', 'Prepare', 'Remove', 'Verify')]
    [string]$Phase = 'Auto',

    # Skip the interactive prompts (reboot question / final pause) for automation.
    [switch]$NoPause
)

$ErrorActionPreference = 'Continue'
$script:Services = 'WinDefend', 'WdNisSvc', 'WdFilter', 'WdBoot', 'WdNisDrv'
$script:Folders = @(
    'C:\ProgramData\Microsoft\Windows Defender'
    'C:\Program Files\Windows Defender'
    'C:\Program Files (x86)\Windows Defender'
    'C:\Program Files\Windows Defender Advanced Threat Protection'
)
$script:LogFile = Join-Path $env:TEMP ("DefenderRemoval-{0}.log" -f (Get-Date -Format 'yyyyMMdd-HHmmss'))
$script:Failures = New-Object System.Collections.ArrayList

function Write-Log {
    param([string]$Text, [string]$Level = 'INFO')
    $line = '[{0}] {1,-5} {2}' -f (Get-Date -Format 'HH:mm:ss'), $Level, $Text
    Write-Host $line
    Add-Content -LiteralPath $script:LogFile -Value $line
}

function Get-PowerRunPath {
    <#
        The tool ships PowerRun.exe (Sordum) which runs a command as
        TrustedInstaller. Some Defender leftovers are owned by TrustedInstaller
        and refuse even an elevated administrator, so use it as a fallback when
        it happens to be on disk.
    #>
    $candidates = @(
        (Join-Path $env:TEMP 'Script_Run_Payload\PowerRun.exe'),
        (Join-Path (Split-Path -Parent $PSCommandPath) 'PowerRun.exe')
    )
    foreach ($c in $candidates) {
        if (Test-Path -LiteralPath $c) { return $c }
    }
    return $null
}

function Test-Admin {
    $id = [Security.Principal.WindowsIdentity]::GetCurrent()
    (New-Object Security.Principal.WindowsPrincipal $id).IsInRole(
        [Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Assert-Elevated {
    if (Test-Admin) { return }
    Write-Host 'Requesting administrator rights...' -ForegroundColor Yellow
    try {
        $argList = @(
            '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "`"$PSCommandPath`"",
            '-Phase', $Phase
        )
        if ($NoPause) { $argList += '-NoPause' }
        Start-Process -FilePath 'powershell.exe' -Verb RunAs -ArgumentList $argList
    }
    catch {
        Write-Host 'Elevation was refused. Right-click the .cmd and pick "Run as administrator".' -ForegroundColor Red
        Read-Host 'Press Enter to exit'
    }
    exit
}

# ---------------------------------------------------------------------------
# Phase 1 - stop them from loading at the next boot
# ---------------------------------------------------------------------------
function Invoke-Prepare {
    Write-Host ''
    Write-Host '=== Phase 1: disable services ===' -ForegroundColor Cyan

    foreach ($name in $script:Services) {
        $svc = Get-Service -Name $name -ErrorAction SilentlyContinue
        if (-not $svc) { Write-Log "$name already absent" 'OK'; continue }

        & sc.exe stop $name 2>&1 | Out-Null
        Start-Sleep -Milliseconds 400

        $out = & sc.exe config $name start= disabled 2>&1
        if ($LASTEXITCODE -eq 0) {
            Write-Log "$name -> Start=Disabled" 'OK'
        }
        else {
            Write-Log ("$name -> could not disable: {0}" -f ($out -join ' ')) 'FAIL'
            [void]$script:Failures.Add("service:$name")
        }
    }

    Write-Host ''
    if ($script:Failures.Count -eq 0) {
        Write-Host 'All services disabled. Reboot now, then run this script again.' -ForegroundColor Green
    }
    else {
        Write-Host 'Some services refused to be disabled while their driver is loaded.' -ForegroundColor Yellow
        Write-Host 'That is expected. Reboot anyway: on the next boot they may accept it.' -ForegroundColor Yellow
        Write-Host 'If they still refuse after the reboot, the offline (WinRE) procedure in' -ForegroundColor Yellow
        Write-Host 'README.md is the only way left.' -ForegroundColor Yellow
    }

    Write-Host ''
    if (-not $NoPause) {
        $answer = Read-Host 'Reboot now? (y/N)'
        if ($answer -match '^[Yy]') {
            Write-Log 'rebooting'
            shutdown.exe /r /t 5 /f
        }
        else {
            Write-Log 'reboot skipped - remember to reboot before running the Remove phase'
        }
    }
}

# ---------------------------------------------------------------------------
# Phase 2 - delete keys, files, policies
# ---------------------------------------------------------------------------
function Remove-ServiceKey {
    param([string]$Name)

    $path = "HKLM:\SYSTEM\CurrentControlSet\Services\$Name"
    if (-not (Test-Path -LiteralPath $path)) {
        Write-Log "$Name key already absent" 'OK'
        return
    }

    # Let the SCM unregister it first; this also clears the pending-delete state.
    & sc.exe delete $Name 2>&1 | Out-Null
    Start-Sleep -Milliseconds 300
    if (-not (Test-Path -LiteralPath $path)) {
        Write-Log "$Name deleted by the service control manager" 'OK'
        return
    }

    $out = & reg.exe delete "HKLM\SYSTEM\CurrentControlSet\Services\$Name" /f 2>&1
    if ($LASTEXITCODE -eq 0 -and -not (Test-Path -LiteralPath $path)) {
        Write-Log "$Name key deleted" 'OK'
        return
    }

    $powerRun = Get-PowerRunPath
    if ($powerRun) {
        Write-Log "$Name refused the delete, retrying as TrustedInstaller" 'WARN'
        & $powerRun 'reg.exe' delete "HKLM\SYSTEM\CurrentControlSet\Services\$Name" /f 2>&1 | Out-Null
        Start-Sleep -Milliseconds 800
        if (-not (Test-Path -LiteralPath $path)) {
            Write-Log "$Name key deleted via TrustedInstaller" 'OK'
            return
        }
    }

    Write-Log ("$Name key still present: {0}" -f ($out -join ' ')) 'FAIL'
    [void]$script:Failures.Add("key:$Name")
}

function Remove-DefenderFolder {
    param([string]$Path)

    if (-not (Test-Path -LiteralPath $Path)) {
        Write-Log "$Path already absent" 'OK'
        return
    }

    & takeown.exe /f $Path /r /d y 2>&1 | Out-Null
    & icacls.exe $Path /grant 'Administrators:F' /t /c /q 2>&1 | Out-Null

    try {
        Remove-Item -LiteralPath $Path -Recurse -Force -ErrorAction Stop
        Write-Log "$Path removed" 'OK'
    }
    catch {
        if (-not (Test-Path -LiteralPath $Path)) {
            Write-Log "$Path removed" 'OK'
            return
        }

        $powerRun = Get-PowerRunPath
        if ($powerRun) {
            Write-Log "$Path refused removal, retrying as TrustedInstaller" 'WARN'
            & $powerRun 'cmd.exe' '/c' "rd /s /q `"$Path`"" 2>&1 | Out-Null
            Start-Sleep -Milliseconds 800
            if (-not (Test-Path -LiteralPath $Path)) {
                Write-Log "$Path removed via TrustedInstaller" 'OK'
                return
            }
        }

        Write-Log ("$Path not fully removed: {0}" -f $_.Exception.Message) 'FAIL'
        [void]$script:Failures.Add("folder:$Path")
    }
}

function Set-PolicyValues {
    $policies = @(
        @{ Key = 'HKLM\SOFTWARE\Policies\Microsoft\Windows Defender'; Name = 'DisableAntiSpyware'; Value = 1 }
        @{ Key = 'HKLM\SOFTWARE\Policies\Microsoft\Windows Defender'; Name = 'DisableAntiVirus'; Value = 1 }
        @{ Key = 'HKLM\SOFTWARE\Policies\Microsoft\Windows Defender'; Name = 'ServiceKeepAlive'; Value = 0 }
        @{ Key = 'HKLM\SOFTWARE\Policies\Microsoft\Windows Defender'; Name = 'AllowFastServiceStartup'; Value = 0 }
        @{ Key = 'HKLM\SOFTWARE\Policies\Microsoft\Windows Defender\Real-Time Protection'; Name = 'DisableRealtimeMonitoring'; Value = 1 }
        @{ Key = 'HKLM\SOFTWARE\Policies\Microsoft\Windows Defender\Real-Time Protection'; Name = 'DisableBehaviorMonitoring'; Value = 1 }
        @{ Key = 'HKLM\SOFTWARE\Policies\Microsoft\Windows Defender\Real-Time Protection'; Name = 'DisableOnAccessProtection'; Value = 1 }
        @{ Key = 'HKLM\SOFTWARE\Policies\Microsoft\Windows Defender\Real-Time Protection'; Name = 'DisableIOAVProtection'; Value = 1 }
        @{ Key = 'HKLM\SOFTWARE\Policies\Microsoft\Windows Defender\Spynet'; Name = 'SpynetReporting'; Value = 0 }
        @{ Key = 'HKLM\SOFTWARE\Policies\Microsoft\Microsoft Antimalware'; Name = 'DisableAntiSpyware'; Value = 1 }
        @{ Key = 'HKLM\SOFTWARE\Policies\Microsoft\Microsoft Antimalware'; Name = 'DisableAntiVirus'; Value = 1 }
    )

    foreach ($item in $policies) {
        $out = & reg.exe add $item.Key /v $item.Name /t REG_DWORD /d $item.Value /f 2>&1
        if ($LASTEXITCODE -eq 0) { Write-Log "policy $($item.Name) = $($item.Value)" 'OK' }
        else { Write-Log ("policy $($item.Name) failed: {0}" -f ($out -join ' ')) 'WARN' }
    }
}

function Invoke-Remove {
    Write-Host ''
    Write-Host '=== Phase 2: remove keys / files / policies ===' -ForegroundColor Cyan

    $svc = Get-Service -Name 'WinDefend' -ErrorAction SilentlyContinue
    if ($svc -and $svc.Status -eq 'Running') {
        Write-Log 'WinDefend is still running - its driver will refuse the key deletion' 'WARN'
        Write-Log 'stop it and reboot first, otherwise this phase cannot finish' 'WARN'
    }

    Write-Host ''
    Write-Host '--- service keys ---' -ForegroundColor DarkGray
    foreach ($name in $script:Services) { Remove-ServiceKey -Name $name }

    Write-Host ''
    Write-Host '--- folders ---' -ForegroundColor DarkGray
    foreach ($folder in $script:Folders) { Remove-DefenderFolder -Path $folder }

    Write-Host ''
    Write-Host '--- policies ---' -ForegroundColor DarkGray
    Set-PolicyValues

    Write-Host ''
    Write-Host '--- scheduled tasks ---' -ForegroundColor DarkGray
    & schtasks.exe /query /fo csv 2>$null |
        Select-String -Pattern 'Windows Defender' -SimpleMatch |
        ForEach-Object {
            $line = $_.Line
            Write-Log "task still present: $line" 'WARN'
        }
    Write-Log 'scheduled task check done'

    Write-Host ''
    if ($script:Failures.Count -eq 0) {
        Write-Host 'Everything removed.' -ForegroundColor Green
    }
    else {
        Write-Host ("Still present: {0}" -f ($script:Failures -join ', ')) -ForegroundColor Red
    }
}

# ---------------------------------------------------------------------------
# Phase 3 - verify
# ---------------------------------------------------------------------------
function Invoke-Verify {
    Write-Host ''
    Write-Host '=== Phase 3: verification ===' -ForegroundColor Cyan

    $ok = 0; $ko = 0

    foreach ($name in $script:Services) {
        if (Test-Path -LiteralPath "HKLM:\SYSTEM\CurrentControlSet\Services\$name") {
            Write-Host ("  [KO]   {0} key present" -f $name) -ForegroundColor Red; $ko++
        }
        else {
            Write-Host ("  [OK]   {0} key absent" -f $name) -ForegroundColor Green; $ok++
        }
    }

    foreach ($folder in $script:Folders) {
        if (Test-Path -LiteralPath $folder) {
            Write-Host ("  [KO]   {0} present" -f $folder) -ForegroundColor Red; $ko++
        }
        else {
            Write-Host ("  [OK]   {0} absent" -f $folder) -ForegroundColor Green; $ok++
        }
    }

    $svc = Get-Service -Name 'WinDefend' -ErrorAction SilentlyContinue
    if ($svc -and $svc.Status -eq 'Running') {
        Write-Host '  [KO]   WinDefend is running' -ForegroundColor Red; $ko++
    }
    else {
        Write-Host ('  [OK]   WinDefend not running ({0})' -f $(if ($svc) { $svc.Status } else { 'absent' })) -ForegroundColor Green; $ok++
    }

    Write-Host ''
    Write-Host ("OK {0} / KO {1}" -f $ok, $ko) -ForegroundColor $(if ($ko -eq 0) { 'Green' } else { 'Yellow' })
    Write-Host "log: $script:LogFile"
}

# ---------------------------------------------------------------------------
# main
# ---------------------------------------------------------------------------
Write-Host ''
Write-Log "log file: $script:LogFile"
Write-Host ''

$winDefend = Get-Service -Name 'WinDefend' -ErrorAction SilentlyContinue
$running = ($winDefend -and $winDefend.Status -eq 'Running')

if ($Phase -eq 'Auto') {
    $Phase = if ($running) { 'Prepare' } else { 'Remove' }
}

# Verification only reads keys and folders, so it must also work without elevation.
if ($Phase -ne 'Verify') { Assert-Elevated }
Write-Log "phase=$Phase, elevated=$(Test-Admin)"

switch ($Phase) {
    'Prepare' { Invoke-Prepare }
    'Remove'  { Invoke-Remove; Write-Host ''; Invoke-Verify }
    'Verify'  { Invoke-Verify }
}

Write-Host ''
if ($Phase -eq 'Remove' -and -not $NoPause) {
    $answer = Read-Host 'Reboot now so the changes take effect? (y/N)'
    if ($answer -match '^[Yy]') { shutdown.exe /r /t 10 /f }
}
if (-not $NoPause) { Read-Host 'Press Enter to close' }
