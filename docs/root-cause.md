# Root cause: packaged launcher exits immediately on Restricted execution policy

Everything below was observed on a clean Windows 10 IoT Enterprise LTSC 2021
(21H2, build 19044.7943) with `Defender.Remover.13.exe` taken from the upstream
GitHub release. Timestamps are local (UTC+8).

## Symptom

Double-clicking `Defender.Remover.13.exe` shows a window for well under a second
and then it disappears. No error dialog, no event log entry, no crash dump.

## What the launcher actually is

Not a native removal tool — a .NET launcher that hosts PowerShell in-process.
Strings found inside the binary:

| String | Meaning |
|---|---|
| `mscoree.dll` | .NET Framework assembly reference |
| `BSJB` | CLR metadata signature |
| `System.Management.Automation`, `Runspace` | it hosts PowerShell itself |
| `$WorkDir = Join-Path $env:TEMP "Script_Run_Payload"` | where it unpacks the payload |
| `[Convert]::FromBase64String($item.Value)` | the payload is stored Base64-encoded |
| `# Porneste scriptul principal` | Romanian: "starts the main script" |
| `& "$WorkDir\Script_Run.ps1"` | the final step |

So the flow is:

1. create `%TEMP%\Script_Run_Payload`
2. decode every embedded file from Base64 and write it out
3. `Set-Location $WorkDir`
4. `& "$WorkDir\Script_Run.ps1"`
5. `exit $LASTEXITCODE`

## The failing step

Step 4 loads a **file**. When the effective execution policy is `Restricted`, the
engine refuses before a single line of the script runs:

```
File C:\Users\...\AppData\Local\Temp\Script_Run_Payload\Script_Run.ps1 cannot be
loaded because running scripts is disabled on this system. For more information,
see about_Execution_Policies at https:/go.microsoft.com/fwlink/?LinkID=135170.
```

`Script_Run.ps1` line 1 is `$ErrorActionPreference = "Stop"`, so the exception is
fatal to the host process instead of being reported. The launcher exits instantly
— the "flash".

Policy state on the affected machine:

```
MachinePolicy : Undefined
UserPolicy    : Undefined
Process       : Undefined
CurrentUser   : Undefined
LocalMachine  : Undefined
Effective     : Restricted      <-- Windows client default
```

## Evidence collected

1. **Reproduction.** Running the same file the same way reproduces the exact
   message:

   ```powershell
   powershell.exe -NoProfile -File "$env:TEMP\Script_Run_Payload\Script_Run.ps1"
   # -> File ... cannot be loaded because running scripts is disabled on this system.
   ```

2. **The payload is complete.** Every file was extracted before the process died:

   ```
   Script_Run.ps1    14180    RemoveSecHealthApp.ps1   1747
   Script_Run.cmd     2949    PowerRun.exe           894016
   files_removal.bat   859    verify.bat               6795
   Remove_Defender\*.reg  (15 files)
   Remove_SecurityComp\*.reg (2 files)
   ```

   A crash during extraction would have left this directory partial. It did not —
   the process got all the way to step 4 and died there.

3. **No crash was recorded.** `Get-WinEvent Application` (ids 1000/1001/1002/1023/
   1026) contains no entry for the process, and `WerFault`/`ReportArchive` hold no
   report. A .NET unhandled exception produces one; a clean early `exit` does not.
   This rules out "the app crashed" and points at "the app decided to stop".

4. **It was not the antivirus.** Defender did flag the download as
   `VirTool:MSIL/Defrem.A` while it was still a Chrome `.crdownload` temp file
   (event 1116/1117, `ThreatStatusID = 4` = removed). The final file was written
   afterwards and was never quarantined at launch time — there is no 1116/1117
   entry at the moment the window flashed.

5. **The fix is one scope.** Setting only the current user scope makes the very
   same binary start and stay open:

   ```powershell
   Set-ExecutionPolicy -Scope CurrentUser -ExecutionPolicy Bypass
   ```

   `MachinePolicy` and `LocalMachine` stayed `Undefined`. This proves the hosted
   runspace resolves `CurrentUser`, which is why the fix can be per-user and
   needs no elevation.

## Why only the .exe is affected

Upstream `script/Script_Run.cmd` (13.1) already does the right thing:

```batch
"%POWERSHELL%" -NoProfile -ExecutionPolicy Bypass -File "%SCRIPT%" %*
```

`-ExecutionPolicy Bypass` on the command line applies to that process only, so the
source-zip / git route never hits the bug. The packaged wrapper does not pass it,
and instead relies on the policy being permissive.

## Suggested upstream fix

Any one of these closes the gap; the first is the smallest change:

1. Set the policy on the runspace before invoking:

   ```csharp
   using (Runspace rs = RunspaceFactory.CreateRunspace())
   {
       rs.ExecutionPolicy = Microsoft.PowerShell.ExecutionPolicy.Bypass;
       rs.Open();
       ...
   }
   ```

2. Shell out instead of hosting, matching what `Script_Run.cmd` already does:

   ```
   powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%TEMP%\Script_Run_Payload\Script_Run.ps1"
   ```

3. At minimum, catch the exception and print it instead of exiting silently — the
   current behaviour gives the user nothing to act on.
