[CmdletBinding()]
param(
    [ValidateSet('Debug', 'Release')][string]$Configuration = 'Release',
    [ValidateSet('x64', 'Win32')][string]$Platform = 'Win32'
)
$ErrorActionPreference = 'Stop'
$msbuild = 'C:\Program Files\Microsoft Visual Studio\18\Community\MSBuild\Current\Bin\MSBuild.exe'
if (-not (Test-Path -LiteralPath $msbuild)) { throw "MSBuild not found: $msbuild" }
$solutionPlatform = if ($Platform -eq 'Win32') { 'x86' } else { $Platform }
& $msbuild (Join-Path $PSScriptRoot 'GBDriverCLI.slnx') /m /nologo /v:minimal "/p:Configuration=$Configuration" "/p:Platform=$solutionPlatform"
if ($LASTEXITCODE -ne 0) { throw "MSBuild failed (exit code $LASTEXITCODE)." }
