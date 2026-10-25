param(
    [ValidateSet('Default', 'Release', 'Smol', 'Production')]
    [string] $Mode = 'Default',

    [switch] $Vet,
    [switch] $Debug,
    [switch] $Clean,
    [switch] $Run
)

$ErrorActionPreference = 'Stop'
$ProjectRoot = $PSScriptRoot

$RawInvocation = $MyInvocation.Line
if ([string]::IsNullOrWhiteSpace($RawInvocation)) {
    $RawInvocation = $MyInvocation.InvocationName
}
Write-Host "Invocation: $RawInvocation"
Write-Host ("Effective parameters: Mode={0}; Vet={1}; Debug={2}; Clean={3}; Run={4}" -f `
    $Mode, [bool]$Vet, [bool]$Debug, [bool]$Clean, [bool]$Run)

function Invoke-Native {
    param(
        [Parameter(Mandatory = $true)] [string] $FilePath,
        [Parameter(Mandatory = $true)] [string[]] $Arguments
    )

    & $FilePath @Arguments
    if ($LASTEXITCODE -ne 0) {
        throw "Command failed with exit code $LASTEXITCODE`: $FilePath $($Arguments -join ' ')"
    }
}

function Remove-IfPresent {
    param([Parameter(Mandatory = $true)] [string] $Path)
    if (Test-Path -LiteralPath $Path) {
        Remove-Item -LiteralPath $Path -Recurse -Force
    }
}

$CMakeCommand = Get-Command 'cmake' -ErrorAction SilentlyContinue
if (-not $CMakeCommand) {
    throw 'CMake was not found on PATH. Install CMake 3.29 or newer.'
}
$NinjaCommand = Get-Command 'ninja' -ErrorAction SilentlyContinue
if (-not $NinjaCommand) {
    throw 'Ninja was not found on PATH. Install Ninja and ensure it is on PATH.'
}

$ModeKey = $Mode.ToLowerInvariant()
$Variant = "windows-$ModeKey"
if ($Debug) { $Variant += '-debug' }
if ($Vet)   { $Variant += '-vet' }

$DistRoot = Join-Path $ProjectRoot 'dist'
$CacheRoot = Join-Path $DistRoot 'build/cache'
$StageRoot = Join-Path $DistRoot 'build/stage'
$CMakeRoot = Join-Path $DistRoot 'build/cmake'
$BuildDirectory = Join-Path $CMakeRoot $Variant
$StageExecutable = Join-Path $StageRoot 'MOONLAND.exe'

if ($Clean) {
    Write-Host 'Cleaning generated build outputs...'
    Remove-IfPresent $CacheRoot
    Remove-IfPresent $StageRoot
    Remove-IfPresent $CMakeRoot
    Remove-IfPresent (Join-Path $DistRoot 'packages/cache')
    Remove-IfPresent (Join-Path $DistRoot 'packages/dist')
    Remove-IfPresent (Join-Path $ProjectRoot 'data/Generated')
}

$VetValue = if ($Vet) { 'ON' } else { 'OFF' }
$DebugValue = if ($Debug) { 'ON' } else { 'OFF' }

Write-Host "Configuring MOONLAND ($Variant)..."
Invoke-Native $CMakeCommand.Source @(
    '-S', $ProjectRoot,
    '-B', $BuildDirectory,
    '-G', 'Ninja',
    "-DBUILD_MODE=$Mode",
    "-DBUILD_VET=$VetValue",
    "-DBUILD_DEBUG=$DebugValue",
    "-DBUILD_VARIANT=$Variant"
)

Write-Host 'Building Odin, shaders, and icons...'
Invoke-Native $CMakeCommand.Source @('--build', $BuildDirectory, '--parallel')

if ($Run) {
    Write-Host 'Staging runtime assets...'
    Invoke-Native $CMakeCommand.Source @('--build', $BuildDirectory, '--target', 'stage', '--parallel')

    if (-not (Test-Path -LiteralPath $StageExecutable -PathType Leaf)) {
        throw "Staged executable was not produced: $StageExecutable"
    }

    Write-Host 'Launching MOONLAND...'
    $PreviousLocation = Get-Location
    try {
        Set-Location -LiteralPath $StageRoot
        & $StageExecutable
        if ($LASTEXITCODE -ne 0) {
            throw "MOONLAND exited with code $LASTEXITCODE."
        }
    }
    finally {
        Set-Location -LiteralPath $PreviousLocation
    }
}

Write-Host 'Build completed successfully.'
