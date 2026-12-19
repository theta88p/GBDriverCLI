[CmdletBinding()]
param(
    [ValidateSet('Debug', 'Release')][string]$Configuration = 'Release',
    [ValidateSet('x64', 'Win32')][string]$Platform = 'Win32',
    [string]$Distribution = 'Ubuntu',
    # Rebuild only the driver ROMs and skip gbdrvc.exe.
    [switch]$NoCompiler
)

# Rebuild everything that depends on src/bg.chr:
#   1. src/bg.chr -> src/dsp_assets.inc (tools/gen_dsp_assets.py)
#   2. driver ROMs from scratch (make clean all dsp compiler-template)
#   3. gbdrvc.exe, which embeds the compiler-template ROMs

$ErrorActionPreference = 'Stop'

function Find-Python {
    $documented = Join-Path $env:LOCALAPPDATA 'Programs\Python\Python310\python.exe'
    if (Test-Path -LiteralPath $documented) { return @($documented) }
    if (Get-Command py.exe -ErrorAction SilentlyContinue) { return @('py.exe', '-3') }
    if (Get-Command python.exe -ErrorAction SilentlyContinue) { return @('python.exe') }
    throw 'Python 3 not found. Install it or put python.exe on PATH.'
}

Write-Host '== Generating src/dsp_assets.inc from src/bg.chr' -ForegroundColor Cyan
$python = @(Find-Python)
$pythonArgs = @($python | Select-Object -Skip 1) + @((Join-Path $PSScriptRoot 'tools\gen_dsp_assets.py'))
& $python[0] @pythonArgs
if ($LASTEXITCODE -ne 0) { throw "gen_dsp_assets.py failed (exit code $LASTEXITCODE)." }

Write-Host '== Rebuilding driver ROMs' -ForegroundColor Cyan
& (Join-Path $PSScriptRoot 'build.ps1') -Distribution $Distribution -Target @('clean', 'all', 'dsp', 'compiler-template')

if (-not $NoCompiler) {
    Write-Host "== Building gbdrvc.exe ($Configuration|$Platform)" -ForegroundColor Cyan
    & (Join-Path $PSScriptRoot '..\build.ps1') -Configuration $Configuration -Platform $Platform
}

Write-Host '== Done' -ForegroundColor Green
