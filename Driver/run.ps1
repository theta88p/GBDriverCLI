[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
& (Join-Path $PSScriptRoot 'build.ps1')
$emulator = Join-Path $PSScriptRoot '.tools\bgb\bgb64.exe'
$rom = Join-Path $PSScriptRoot 'build\gbdriver.gb'
if (-not (Test-Path -LiteralPath $emulator)) {
    throw "BGB not found: $emulator. See README.md."
}
Start-Process -FilePath $emulator -ArgumentList ('"' + $rom + '"') -WorkingDirectory (Split-Path $emulator)
