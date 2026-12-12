# Upstream issue draft

Paste-ready report for
<https://github.com/ionuttbara/windows-defender-remover/issues/new>.

---

**Title:** Packaged .exe exits immediately without any message when PowerShell ExecutionPolicy is `Restricted`

**Body:**

### Environment

| | |
|---|---|
| Windows | 10 IoT Enterprise LTSC 2021 (21H2), build 19044.7943 |
| Version | Defender Remover 13.0 (`Defender.Remover.13.exe`, SHA256 `64EA442286170F73A9083B52DED50A2EDF8B0F3708FDCBC8B5855C4183B2CE2F`) |
| PowerShell | 5.1, `Get-ExecutionPolicy` = **Restricted** (all scopes `Undefined` — a stock machine that never had a policy set) |
| Defender | real-time protection off, tamper protection off |

### Steps to reproduce

1. On a machine whose execution policy is the Windows default (`Restricted`), double-click `Defender.Remover.13.exe`.
2. Watch the window.

### Expected

The removal menu (`[Y] / [A] / [S]`) appears.

### Actual

The window appears for well under a second and closes. No message, no error. In
Event Viewer there is no Application Error / .NET Runtime entry, and no WER
report — the process simply exits.

A complete, unused payload is left behind in `%TEMP%\Script_Run_Payload`
(`Script_Run.ps1`, `Script_Run.cmd`, `PowerRun.exe`, `files_removal.bat`,
`verify.bat`, `Remove_Defender\*.reg`, `Remove_SecurityComp\*.reg`).

### Root cause

The .exe is a .NET launcher that hosts PowerShell in-process
(`System.Management.Automation`, `Runspace` are visible in the binary). It unpacks
its Base64 resources to `%TEMP%\Script_Run_Payload` and then runs:

```powershell
& "$WorkDir\Script_Run.ps1"
```

That line loads a script **file**, and under `Restricted` the engine refuses
before executing anything:

```
File C:\Users\...\AppData\Local\Temp\Script_Run_Payload\Script_Run.ps1 cannot be
loaded because running scripts is disabled on this system.
```

`Script_Run.ps1` line 1 is `$ErrorActionPreference = "Stop"`, so the non-fatal
`SecurityError` becomes fatal to the host and the process exits immediately.

Reproduction of the exact message, independent of the .exe:

```powershell
powershell.exe -NoProfile -File "$env:TEMP\Script_Run_Payload\Script_Run.ps1"
```

### Why the .cmd path is fine

`script/Script_Run.cmd` in the repo (13.1) already passes `-ExecutionPolicy Bypass`:

```batch
"%POWERSHELL%" -NoProfile -ExecutionPolicy Bypass -File "%SCRIPT%" %*
```

So the source-zip / git route works. Only the **packaged wrapper** is affected.

### Suggested fix (smallest first)

1. Set the policy on the runspace before invoking:

   ```csharp
   using (Runspace rs = RunspaceFactory.CreateRunspace())
   {
       rs.ExecutionPolicy = Microsoft.PowerShell.ExecutionPolicy.Bypass;
       rs.Open();
       // ...
   }
   ```

2. Or shell out the way `Script_Run.cmd` already does:

   ```
   powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%TEMP%\Script_Run_Payload\Script_Run.ps1"
   ```

3. At the very least, catch the exception and print it (plus the log path) instead
   of exiting silently.

### Workaround for users

Set the current user scope only — this is the scope the hosted runspace actually
resolves, so it needs no elevation and no machine-wide change:

```powershell
Set-ExecutionPolicy -Scope CurrentUser -ExecutionPolicy Bypass
```

Undo with:

```powershell
Remove-ItemProperty 'HKCU:\SOFTWARE\Microsoft\PowerShell\1\ShellIds\Microsoft.PowerShell' -Name ExecutionPolicy
```

I packaged this workaround (diagnose / auto / payload fallback / restore) as a
small variant so people who hit the flash-crash have something to run:
`<repository URL>`
