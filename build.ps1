#Requires -Version 5.1
<#
.SYNOPSIS
    Builds the single DefenderRemoverFix.exe.

.DESCRIPTION
    What this does (作用):
      Compiles src\Launcher.cs into one self-contained exe that embeds BOTH helper
      scripts as resources and carries the upstream project icon:

        DefenderRemoverFix.exe            interactive menu
        DefenderRemoverFix.exe -Mode ...  scripted mode (diagnose/fix/finish/verify/...)

      No SDK and no NuGet are needed: only the C# compiler that ships with the
      .NET Framework.

.EXAMPLE
    .\build.ps1
#>
[CmdletBinding()]
param(
    [string]$OutputName = 'DefenderRemoverFix.exe'
)

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $MyInvocation.MyCommand.Path

$cscCandidates = @(
    (Join-Path $env:windir 'Microsoft.NET\Framework64\v4.0.30319\csc.exe'),
    (Join-Path $env:windir 'Microsoft.NET\Framework\v4.0.30319\csc.exe')
)
$csc = $cscCandidates | Where-Object { Test-Path -LiteralPath $_ } | Select-Object -First 1
if (-not $csc) {
    throw 'csc.exe not found. .NET Framework 4.x is required to build this launcher.'
}

$source   = Join-Path $root 'src\Launcher.cs'
$manifest = Join-Path $root 'src\app.manifest'
$icon     = Join-Path $root 'src\app.ico'
$scriptA  = Join-Path $root 'Run-DefenderRemover.ps1'
$scriptB  = Join-Path $root 'Finish-DefenderRemoval.ps1'
$out      = Join-Path $root $OutputName

foreach ($f in @($source, $manifest, $icon, $scriptA, $scriptB)) {
    if (-not (Test-Path -LiteralPath $f)) { throw "missing build input: $f" }
}

$cscArgs = @(
    '/nologo'
    '/target:exe'
    '/platform:anycpu'
    '/optimize+'
    '/win32manifest:' + $manifest
    '/win32icon:' + $icon
    '/out:' + $out
    '/resource:' + $scriptA + ',Run-DefenderRemover.ps1'
    '/resource:' + $scriptB + ',Finish-DefenderRemoval.ps1'
    $source
)

Write-Host "compiler : $csc" -ForegroundColor Cyan
Write-Host "output   : $out" -ForegroundColor Cyan

& $csc @cscArgs
if ($LASTEXITCODE -ne 0) {
    throw "csc failed with exit code $LASTEXITCODE"
}
if (-not (Test-Path -LiteralPath $out)) {
    throw 'csc reported success but no output was produced'
}

$item = Get-Item -LiteralPath $out
$hash = (Get-FileHash -LiteralPath $out -Algorithm SHA256).Hash

Write-Host ''
Write-Host 'Build OK' -ForegroundColor Green
Write-Host ("  file   : {0}" -f $item.FullName)
Write-Host ("  size   : {0:N0} bytes" -f $item.Length)
Write-Host ("  sha256 : {0}" -f $hash)
