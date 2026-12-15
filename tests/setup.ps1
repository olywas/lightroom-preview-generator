[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$Package,
    [switch]$DedicatedProcessFixtures
)

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$work = (Resolve-Path -LiteralPath "$root/work").Path
$packagePath = (Resolve-Path -LiteralPath $Package).Path
if (!$packagePath.StartsWith("$root\", [StringComparison]::OrdinalIgnoreCase)) {
    throw 'The test installer must be inside the project.'
}

function Assert-Equal($Actual, $Expected, [string]$Description) {
    if ($Actual -cne $Expected) {
        throw "$Description (expected '$Expected', got '$Actual')"
    }
}

function Invoke-Isolated([string]$Exe, [string]$Arguments) {
    $start = [Diagnostics.ProcessStartInfo]::new($Exe, $Arguments)
    $start.WorkingDirectory = $scratch
    $start.UseShellExecute = $false
    $start.CreateNoWindow = $true
    foreach ($name in 'TEMP', 'TMP', 'APPDATA', 'LOCALAPPDATA') {
        $start.Environment[$name] = $scratch
    }
    $child = [Diagnostics.Process]::Start($start)
    try {
        if (!$child.WaitForExit(45000)) {
            $child.Kill()
            throw "Isolated process timed out: $Exe"
        }
        return $child.ExitCode
    } finally {
        $child.Dispose()
    }
}

function Get-UninstallEntry {
    foreach ($view in 'Registry32', 'Registry64') {
        $base = [Microsoft.Win32.RegistryKey]::OpenBaseKey('CurrentUser', $view)
        try {
            $key = $base.OpenSubKey('Software\Microsoft\Windows\CurrentVersion\Uninstall\com.previewgenerator.lightroom')
            if ($null -eq $key) { continue }
            try {
                foreach ($name in ($key.GetValueNames() | Sort-Object)) {
                    "$view|$name|$($key.GetValue($name))"
                }
            } finally { $key.Dispose() }
        } finally { $base.Dispose() }
    }
}

function Test-Busy([string]$Image, [int]$ExitCode) {
    if (Get-Process -Name ([IO.Path]::GetFileNameWithoutExtension($Image)) -ErrorAction SilentlyContinue) {
        throw "Close $Image before running this process-isolation test."
    }
    $dummy = Join-Path $scratch $Image
    Copy-Item -LiteralPath "$env:SystemRoot/System32/ping.exe" -Destination $dummy
    $start = [Diagnostics.ProcessStartInfo]::new($dummy, '-n 60 127.0.0.1')
    $start.WorkingDirectory = $scratch
    $start.UseShellExecute = $false
    $start.CreateNoWindow = $true
    $start.RedirectStandardOutput = $true
    $child = [Diagnostics.Process]::Start($start)
    try {
        Assert-Equal ($child.WaitForExit(100)) $false "Fixture $Image stays active"
        Assert-Equal (Invoke-Isolated $packagePath "/S /ISOLATED /D=$target") $ExitCode "Correct busy exit for $Image"
        Assert-Equal $child.HasExited $false "Setup leaves $Image running"
        Assert-Equal (Test-Path -LiteralPath $target) $false 'Busy setup leaves the destination absent'
    } finally {
        if (!$child.HasExited) { $child.Kill() }
        $child.WaitForExit()
        $child.Dispose()
    }
}

$scratch = Join-Path $work ('setup-test-' + [Guid]::NewGuid().ToString('N'))
$null = New-Item -ItemType Directory -Path $scratch
$target = Join-Path $scratch 'Własne moduły/PreviewGenerator.lrplugin'
$presetDirectory = Join-Path $scratch 'Adobe/Lightroom/Export Presets/Preview Generator'
$presetName = 'Oryginały RAW + WebP.lrtemplate'
$preset = Join-Path $presetDirectory $presetName
$presetSource = Join-Path $root "integrations/lightroom/PreviewGenerator.lrplugin/ExportPresets/$presetName"
$presetHash = (Get-FileHash -LiteralPath $presetSource).Hash
$lightroomImage = if ($DedicatedProcessFixtures) { 'PreviewGeneratorTestLightroom.exe' } else { 'Lightroom.exe' }
$workerImage = if ($DedicatedProcessFixtures) { 'PreviewGeneratorTestWorker.exe' } else { 'PreviewGeneratorWorker.exe' }
$entryBefore = (Get-UninstallEntry) -join "`n"
try {
    Assert-Equal (Invoke-Isolated $packagePath '/S /ISOLATED') 10 'Isolated setup requires an explicit destination'
    Test-Busy $lightroomImage 4
    Test-Busy $workerImage 6
    Assert-Equal (Invoke-Isolated $packagePath "/S /ISOLATED /D=$target") 0 'Setup succeeds after closing both processes'
    Assert-Equal (Test-Path -LiteralPath "$target/Info.lua") $true 'Setup installed the plug-in'
    Assert-Equal (Invoke-Isolated $packagePath "/S /ISOLATED /FRESH /D=$target") 2 'Fresh setup never replaces an existing plug-in'
    Assert-Equal (Test-Path -LiteralPath $preset -PathType Leaf) $true 'Setup installed the native Lightroom export preset'
    Assert-Equal (Get-FileHash -LiteralPath $preset).Hash $presetHash 'The native preset matches the bundled preset'
    $otherPreset = Join-Path $presetDirectory 'Private preset.lrtemplate'
    Set-Content -LiteralPath $otherPreset -Value 'Preserve my preset' -NoNewline

    $occupied = Join-Path $scratch 'Other/PreviewGenerator.lrplugin'
    $null = New-Item -ItemType Directory -Path $occupied
    Set-Content -LiteralPath "$occupied/Info.lua" -Value 'Other plug-in' -NoNewline
    Assert-Equal (Invoke-Isolated $packagePath "/S /ISOLATED /D=$occupied") 2 'Setup rejects a plug-in without an owner marker'
    Assert-Equal (Get-Content -LiteralPath "$occupied/Info.lua" -Raw) 'Other plug-in' 'Setup preserves the other plug-in'

    Set-Content -LiteralPath "$target/previous.txt" -Value 'Keep backup' -NoNewline
    Assert-Equal (Invoke-Isolated $packagePath "/S /ISOLATED /D=$target") 0 'Setup reinstalls into the owned destination'
    Assert-Equal (Get-FileHash -LiteralPath $preset).Hash $presetHash 'Reinstall preserves the native Lightroom export preset'
    $parent = Split-Path -Parent $target
    $backup = Get-ChildItem -LiteralPath $parent -Directory -Filter 'PreviewGenerator-*.previous' | Select-Object -ExpandProperty FullName
    Assert-Equal @($backup).Count 1 'Reinstall keeps one backup'

    $uninstaller = Join-Path $target 'Uninstall-PreviewGenerator.exe'
    $runner = Join-Path $scratch 'uninstall-copy.exe'
    Copy-Item -LiteralPath $uninstaller -Destination $runner
    Assert-Equal (Invoke-Isolated $runner "/S /ISOLATED _?=$occupied") 2 'Uninstall rejects an unowned destination'
    Assert-Equal (Get-Content -LiteralPath "$occupied/Info.lua" -Raw) 'Other plug-in' 'Uninstall preserves the other plug-in'

    Set-Content -LiteralPath "$target/custom.txt" -Value 'Keep my file' -NoNewline
    Set-Content -LiteralPath "$target/LICENSES.txt" -Value 'My edited file' -NoNewline
    $lockedPreset = [IO.File]::Open($preset, 'Open', 'Read', 'Read')
    try {
        Assert-Equal (Invoke-Isolated $runner "/S /ISOLATED _?=$target") 8 'Uninstall reports a locked native preset'
        Assert-Equal (Test-Path -LiteralPath $uninstaller) $true 'A locked native preset leaves the uninstaller available for retry'
        Assert-Equal (Test-Path -LiteralPath $preset) $true 'A locked native preset remains available for retry'
    } finally { $lockedPreset.Dispose() }
    $locked = [IO.File]::Open("$target/Info.lua", 'Open', 'Read', 'None')
    try {
        Assert-Equal (Invoke-Isolated $runner "/S /ISOLATED _?=$target") 8 'Uninstall reports a bundled file it cannot remove'
        Assert-Equal (Test-Path -LiteralPath $uninstaller) $true 'A partial uninstall keeps the executable for retry'
        Assert-Equal (Test-Path -LiteralPath "$target/PreviewGenerator.owner") $true 'A partial uninstall keeps the owner marker'
    } finally { $locked.Dispose() }

    $attributes = [IO.File]::GetAttributes($uninstaller)
    [IO.File]::SetAttributes($uninstaller, $attributes -bor [IO.FileAttributes]::ReadOnly)
    try {
        Assert-Equal (Invoke-Isolated $runner "/S /ISOLATED _?=$target") 8 'Uninstall reports a failure deleting its last executable'
        Assert-Equal (Test-Path -LiteralPath $uninstaller) $true 'A failure deleting the last executable leaves it available for retry'
        Assert-Equal (Test-Path -LiteralPath "$target/PreviewGenerator.owner") $true 'A failure deleting the last executable preserves the owner marker'
    } finally {
        if (Test-Path -LiteralPath $uninstaller) { [IO.File]::SetAttributes($uninstaller, $attributes) }
    }

    $lockedMarker = [IO.File]::Open("$target/PreviewGenerator.owner", 'Open', 'Read', 'Read')
    try {
        Assert-Equal (Invoke-Isolated $runner "/S /ISOLATED _?=$target") 8 'Uninstall reports a failure deleting its owner marker'
        Assert-Equal (Test-Path -LiteralPath $uninstaller) $true 'An owner marker failure restores the executable for retry'
        Assert-Equal (Test-Path -LiteralPath "$target/PreviewGenerator.owner") $true 'A locked owner marker remains available for retry'
    } finally { $lockedMarker.Dispose() }
    Assert-Equal (Invoke-Isolated $runner "/S /ISOLATED _?=$target") 0 'Uninstall completes for the owned destination'
    Assert-Equal (Test-Path -LiteralPath "$target/Info.lua") $false 'Uninstall removes the bundled plug-in'
    Assert-Equal (Test-Path -LiteralPath $uninstaller) $false 'Uninstall removes its installed executable'
    Assert-Equal (Test-Path -LiteralPath "$target/PreviewGenerator.owner") $false 'Uninstall removes the owner marker'
    Assert-Equal (Test-Path -LiteralPath $preset) $false 'Uninstall removes the original native preset'
    Assert-Equal (Get-Content -LiteralPath $otherPreset -Raw) 'Preserve my preset' 'Uninstall keeps other Lightroom presets'
    Assert-Equal (Get-Content -LiteralPath "$target/custom.txt" -Raw) 'Keep my file' 'Uninstall keeps unlisted files'
    Assert-Equal (Get-Content -LiteralPath "$target/LICENSES.txt" -Raw) 'My edited file' 'Uninstall keeps edited files'
    Assert-Equal (Get-Content -LiteralPath "$backup/previous.txt" -Raw) 'Keep backup' 'Uninstall keeps the previous version'

    $cleanTarget = Join-Path $scratch 'Standard uninstall/PreviewGenerator.lrplugin'
    Assert-Equal (Invoke-Isolated $packagePath "/S /ISOLATED /D=$cleanTarget") 0 'Setup installs a clean test copy'
    Assert-Equal (Invoke-Isolated "$cleanTarget/Uninstall-PreviewGenerator.exe" '/S /ISOLATED') 0 'Uninstall starts through its normal bootstrap'
    $deadline = [Diagnostics.Stopwatch]::StartNew()
    while ((Test-Path -LiteralPath $cleanTarget) -and $deadline.Elapsed.TotalSeconds -lt 15) {
        Start-Sleep -Milliseconds 100
    }
    Assert-Equal (Test-Path -LiteralPath $cleanTarget) $false 'Native bootstrap removes the clean plug-in directory'
    Assert-Equal (Test-Path -LiteralPath $preset) $false 'Native bootstrap removes the owned export preset'

    foreach ($case in 'Different', 'Identical', 'Edited') {
        $caseTarget = Join-Path $scratch "$case/PreviewGenerator.lrplugin"
        if ($case -eq 'Different') {
            Set-Content -LiteralPath $preset -Value 'My private preset' -NoNewline
        } elseif ($case -eq 'Identical') {
            Copy-Item -LiteralPath $presetSource -Destination $preset
        } else {
            Assert-Equal (Invoke-Isolated $packagePath "/S /ISOLATED /D=$caseTarget") 0 'Setup installs the preset before it is edited'
            Set-Content -LiteralPath $preset -Value 'My edited preset' -NoNewline
        }
        $before = (Get-FileHash -LiteralPath $preset).Hash
        Assert-Equal (Invoke-Isolated $packagePath "/S /ISOLATED /D=$caseTarget") 0 "$case preset allows plug-in setup"
        Assert-Equal (Get-FileHash -LiteralPath $preset).Hash $before "Setup preserves a $case preset"
        Copy-Item -LiteralPath "$caseTarget/Uninstall-PreviewGenerator.exe" -Destination $runner -Force
        Assert-Equal (Invoke-Isolated $runner "/S /ISOLATED _?=$caseTarget") 0 "$case preset allows plug-in removal"
        Assert-Equal (Get-FileHash -LiteralPath $preset).Hash $before "Uninstall preserves a $case preset"
        Remove-Item -LiteralPath $preset
    }

    $blockedTarget = Join-Path $scratch 'Blocked preset/PreviewGenerator.lrplugin'
    Move-Item -LiteralPath $presetDirectory -Destination "$presetDirectory.saved"
    Set-Content -LiteralPath $presetDirectory -Value 'Private file at the directory path' -NoNewline
    Assert-Equal (Invoke-Isolated $packagePath "/S /ISOLATED /D=$blockedTarget") 13 'Setup reports when the preset cannot be written'
    Assert-Equal (Get-Content -LiteralPath $presetDirectory -Raw) 'Private file at the directory path' 'Setup preserves the blocking file'
    Assert-Equal (Test-Path -LiteralPath "$blockedTarget/Info.lua") $true 'A failed preset write leaves the installed plug-in available'
    $freshBlockedTarget = Join-Path $scratch 'Blocked fresh preset/PreviewGenerator.lrplugin'
    Assert-Equal (Invoke-Isolated $packagePath "/S /ISOLATED /FRESH /D=$freshBlockedTarget") 13 'Fresh setup reports the blocked preset'
    Assert-Equal (Test-Path -LiteralPath $freshBlockedTarget) $false 'Fresh setup rolls back the plug-in on preset write failure'
    Assert-Equal (Get-Content -LiteralPath $presetDirectory -Raw) 'Private file at the directory path' 'Fresh rollback preserves the blocking file'
    Remove-Item -LiteralPath $presetDirectory
    Move-Item -LiteralPath "$presetDirectory.saved" -Destination $presetDirectory
    Assert-Equal (Invoke-Isolated $packagePath "/S /ISOLATED /FRESH /D=$freshBlockedTarget") 0 'Fresh setup can retry after the preset folder becomes available'
    Assert-Equal (Get-FileHash -LiteralPath $preset).Hash $presetHash 'Retry installs the complete native preset'
    Assert-Equal (Invoke-Isolated $packagePath "/S /ISOLATED /D=$blockedTarget") 0 'The previous setup mode can also retry preset installation'

    $freshConflictTarget = Join-Path $scratch 'Conflicting fresh preset/PreviewGenerator.lrplugin'
    Set-Content -LiteralPath $preset -Value 'Preserve the photographer''s export preset' -NoNewline
    Assert-Equal (Invoke-Isolated $packagePath "/S /ISOLATED /FRESH /D=$freshConflictTarget") 15 'Fresh setup reports the preserved conflicting preset'
    Assert-Equal (Test-Path -LiteralPath "$freshConflictTarget/Info.lua") $true 'A preset conflict still installs the plug-in'
    Assert-Equal (Get-Content -LiteralPath $preset -Raw) 'Preserve the photographer''s export preset' 'Fresh setup does not overwrite the conflicting preset'

    Assert-Equal ((Get-UninstallEntry) -join "`n") $entryBefore 'Isolated test leaves the real registry unchanged'
    Write-Output 'PASS: isolated setup, process checks, native preset and collisions, retry, uninstall, backups and registry'
} finally {
    $resolvedScratch = (Resolve-Path -LiteralPath $scratch).Path
    if (!$resolvedScratch.StartsWith("$work\setup-test-", [StringComparison]::OrdinalIgnoreCase)) {
        throw "Unsafe test cleanup path: $resolvedScratch"
    }
    Remove-Item -LiteralPath $resolvedScratch -Recurse -Force
}
