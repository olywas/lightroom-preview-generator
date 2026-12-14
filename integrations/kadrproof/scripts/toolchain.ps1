$projectRoot = (Resolve-Path (Join-Path $PSScriptRoot '../../..')).Path
$toolRoot = Join-Path $projectRoot 'work/kadrproof-tools'
if (Test-Path (Join-Path $toolRoot 'cargo/bin/cargo.exe')) {
    $env:CARGO_HOME = Join-Path $toolRoot 'cargo'
    $env:RUSTUP_HOME = Join-Path $toolRoot 'rustup'
    $env:PATH = (Join-Path $env:CARGO_HOME 'bin') + [IO.Path]::PathSeparator + $env:PATH
}
$env:CARGO_TARGET_DIR = Join-Path $projectRoot 'work/kadrproof-target'
