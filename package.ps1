# Tests the mod and builds dist\unlock-doors-<version>.zip
param(
    [Parameter(Mandatory)][ValidatePattern('^\d+\.\d+\.\d+$')][string]$Version,
    [string]$Lune = 'lune'
)
$ErrorActionPreference = 'Stop'
Push-Location $PSScriptRoot
try {
    & $Lune run tests/unlock_doors.test.luau
    if ($LASTEXITCODE -ne 0) { throw 'The tests failed; nothing was packaged.' }
    New-Item -ItemType Directory -Force dist | Out-Null
    $zip = "dist/unlock-doors-$Version.zip"
    Compress-Archive -Force -DestinationPath $zip -Path scripts, README.md, LICENSE
    Write-Output "Built $zip"
} finally {
    Pop-Location
}
