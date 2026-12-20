[CmdletBinding()]
param(
    [string]$Distribution = 'Ubuntu',
    [string[]]$Target = @('all')
)

$ErrorActionPreference = 'Stop'
& wsl.exe --distribution $Distribution --cd $PSScriptRoot --exec make @Target
if ($LASTEXITCODE -ne 0) {
    throw "WSL build failed (exit code $LASTEXITCODE)."
}
