[CmdletBinding()]
param([string]$NsisDirectory, [string]$CodecCache, [string]$ChannelConfig, [string]$OutputDirectory)
$ErrorActionPreference = 'Stop'
$app = Split-Path -Parent $PSScriptRoot
$generator = (Resolve-Path "$app/../kadrproof").Path
. "$generator/scripts/toolchain.ps1"
$env:CARGO_TARGET_DIR = Join-Path $projectRoot 'work/lr-target'
$manifest = Join-Path $app 'worker/Cargo.toml'
$metadata = (& cargo metadata --format-version 1 --locked --filter-platform x86_64-pc-windows-msvc --manifest-path $manifest | ConvertFrom-Json)
if ($LASTEXITCODE) {throw 'Cargo metadata failed'}
$version = ($metadata.packages | Where-Object name -EQ 'lightroom-preview-generator').version
if ($version -notmatch '^\d+\.\d+\.\d+$') {throw 'Invalid version'}
$plugin = Join-Path $app 'PreviewGenerator.lrplugin'
$ver = $version.Split('.')
$lua = Get-Content -LiteralPath "$plugin/Info.lua" -Encoding utf8 -Raw
if (!$ChannelConfig) { $ChannelConfig = "$app/updates/Client/Release.json" }
$update = Get-Content -LiteralPath $ChannelConfig -Raw | ConvertFrom-Json
$runtimeVersion = (Get-Content -LiteralPath "$plugin/PreviewGeneratorVersion.lua" -Encoding utf8 -Raw).Trim()
if ($runtimeVersion -cne "return '$version'" -or !$lua.Contains("major = $($ver[0]), minor = $($ver[1]), revision = $($ver[2]),") -or $update.installedVersion -ne $version) {throw 'Version mismatch between Lua, Rust and updater'}
# Keep local workspace and Cargo registry paths out of panic messages.
$previousFlags = $env:CARGO_ENCODED_RUSTFLAGS
try {
    $flags = @()
    if ($previousFlags) { $flags += $previousFlags.Split([char]31) }
    elseif ($env:RUSTFLAGS) { $flags += $env:RUSTFLAGS -split '\s+' }
    $cargoHome = if ($env:CARGO_HOME) { $env:CARGO_HOME } else { Join-Path $HOME '.cargo' }
    $flags += "--remap-path-prefix=$projectRoot=project", "--remap-path-prefix=$cargoHome=cargo"
    $env:CARGO_ENCODED_RUSTFLAGS = $flags -join [char]31
    & cargo build --manifest-path $manifest --release --locked
    if ($LASTEXITCODE) {throw 'Rust build failed'}
} finally {
    $env:CARGO_ENCODED_RUSTFLAGS = $previousFlags
}
$work = Join-Path $projectRoot ('work/lr-dist-' + [guid]::NewGuid().ToString('N'))
$stage = Join-Path $work 'PreviewGenerator.lrplugin'
$bin = Join-Path $stage 'bin'
$release = if ($OutputDirectory) { $OutputDirectory } else { Join-Path $projectRoot "output/lightroom-preview-generator-$version" }
$setupName = "PreviewGenerator-Setup-$version-x64.exe"
New-Item -ItemType Directory -Force -Path "$bin/updates",$release | Out-Null
Get-ChildItem -LiteralPath $plugin -File | Where-Object Extension -In '.lua','.txt' | Copy-Item -Destination $stage
New-Item -ItemType Directory -Path "$stage/ExportPresets" | Out-Null
$preset = 'ExportPresets/Oryginały RAW + WebP.lrtemplate'
Copy-Item -LiteralPath "$plugin/$preset" -Destination "$stage/ExportPresets"
$presetHash = (Get-FileHash -LiteralPath "$stage/$preset").Hash
Copy-Item -LiteralPath $ChannelConfig -Destination "$bin/updates/Release.json"
# Public HTTPS builds do not need a script host on the photographer's PC.
$offline = !$update.feedUrl -and !$update.githubRepository -and !$update.manifestSignerSha256.Count -and !$update.installerSignerSha256.Count
$native = $offline -or ($update.deliveryMode -ceq 'download' -and !$update.installerSignerSha256.Count)
if ($native) {
    $appManifest = Join-Path $work 'interface.manifest'
    $uiXml = [IO.File]::ReadAllText("$generator/kadrproof.manifest").Replace('KadrProof.Desktop','PreviewGenerator.Setup').Replace('@APP_VERSION@',"$version.0")
    [IO.File]::WriteAllText($appManifest,$uiXml,[Text.UTF8Encoding]::new($false))
    $source = 'PreviewGeneratorUpdate.cs','PortableApply.cs','PortableBundle.cs','WindowHost.cs','UpdateWindow.cs','WindowChrome.cs','WindowsFolderPicker.cs','FluentControls.cs' | ForEach-Object {Join-Path $app "updates\Native\$_"}
    $target = Join-Path $bin 'updates\PreviewGeneratorUpdate.exe'
    & "$env:WINDIR\Microsoft.NET\Framework64\v4.0.30319\csc.exe" /nologo /target:winexe /platform:x64 /optimize+ /warnaserror+ /codepage:65001 /reference:System.Security.dll /reference:System.Web.Extensions.dll /reference:System.IO.Compression.dll /reference:System.Drawing.dll /reference:System.Windows.Forms.dll "/win32icon:$generator/assets/generator.ico" "/win32manifest:$appManifest" "/out:$target" @source
    if ($LASTEXITCODE -or !(Test-Path -LiteralPath $target)) { throw 'Updater compilation failed' }
} else {
    foreach ($client in 'Update.ps1','UpdateCore.psm1') {
        Copy-Item -LiteralPath "$app/updates/Client/$client" -Destination "$bin/updates"
    }
}
[IO.File]::WriteAllText("$stage/PreviewGenerator.owner",'com.previewgenerator.lightroom/1',[Text.UTF8Encoding]::new($false))
$ownerHash=(Get-FileHash -LiteralPath "$stage/PreviewGenerator.owner").Hash
$exe=Join-Path $bin 'PreviewGeneratorWorker.exe'
Copy-Item -LiteralPath "$env:CARGO_TARGET_DIR/release/PreviewGeneratorWorker.exe" -Destination $exe
$sdk = Get-ItemProperty 'HKLM:/SOFTWARE/Microsoft/Windows Kits/Installed Roots'
$mt = Get-ChildItem "$($sdk.KitsRoot10)bin/*/x64/mt.exe" | Sort-Object -Descending -Property FullName | Select-Object -First 1
if (!$mt) {throw 'Missing Windows SDK mt.exe'}
$xml=[IO.File]::ReadAllText("$generator/kadrproof.manifest").Replace('KadrProof.Desktop','PreviewGenerator.Worker').Replace('@APP_VERSION@',"$version.0")
[IO.File]::WriteAllText("$work/worker.manifest",$xml)
& $mt.FullName -nologo -manifest "$work/worker.manifest" "-outputresource:$exe;#1"
if ($LASTEXITCODE) {throw 'Manifest failed'}
& "$generator/scripts/prepare-codec.ps1" -Destination "$bin/codec" -CacheDirectory $CodecCache | Out-Null
if (!$NsisDirectory) { $NsisDirectory=Join-Path $toolRoot 'nsis/nsis-bundle/windows' }
$env:NSISDIR=(Resolve-Path -LiteralPath $NsisDirectory).Path
$licenses=[Text.StringBuilder]::new()
foreach ($license in @("$env:NSISDIR/COPYING")+@(Get-ChildItem -LiteralPath "$env:NSISDIR/../LICENSES/StdUtils","$env:NSISDIR/../LICENSES/NsProcess" -File -Recurse -Filter *.txt | Select-Object -ExpandProperty FullName)) {
    if (Test-Path -LiteralPath $license) { [void]$licenses.AppendLine([IO.File]::ReadAllText($license)) }
}
foreach ($pkg in ($metadata.packages | Sort-Object name,version)) {
    if (!$pkg.source) {continue}
    [void]$licenses.AppendLine("--- $($pkg.name) $($pkg.version) | $($pkg.license) ---")
    $dir=Split-Path $pkg.manifest_path
    if ($pkg.name -eq 'libwebp-sys') {
        foreach ($notice in 'COPYING','PATENTS','AUTHORS') {
            [void]$licenses.AppendLine([IO.File]::ReadAllText("$dir/vendor/$notice"))
        }
    }
    foreach ($file in (Get-ChildItem -LiteralPath $dir -File | Where-Object Name -Match '^(LICEN[CS]E|COPYING|NOTICE)')) {
        [void]$licenses.AppendLine([IO.File]::ReadAllText($file.FullName))
    }
}
[IO.File]::WriteAllText("$stage/LICENSES.txt",$licenses.ToString())
$inc = Join-Path $work 'payload.nsh'
$include = [Collections.Generic.List[string]]::new()
$include.Add('!macro InstallPayload')
$removal = [Collections.Generic.List[string]]::new()
$removal.Add('!macro RemovePayload')
foreach ($f in (Get-ChildItem -LiteralPath $stage -Recurse -File | Sort-Object FullName)) {
    $sub = $f.DirectoryName.Substring($stage.Length)
    $name = $f.FullName.Substring($stage.Length+1)
    if ($f.FullName.Contains('$')) {throw 'Build path contains a dollar character'}
    $include.Add(('SetOutPath "$Stage{0}"' -f $sub))
    $include.Add(('File "{0}"' -f $f.FullName))
    $sha = (Get-FileHash -LiteralPath $f.FullName).Hash
    $include.Add(('!insertmacro verifyFile "{0}" "{1}"' -f $name,$sha))
    $removal.Add(('!insertmacro removeFile "{0}" "{1}"' -f $name,$sha))
}
$include.Add('!macroend')
foreach ($dir in (Get-ChildItem -LiteralPath $stage -Recurse -Directory | Sort-Object FullName -Descending)) {
    $removal.Add(('!insertmacro removeDirectory "{0}"' -f $dir.FullName.Substring($stage.Length+1)))
}
$removal.Add('!macroend')
$include.AddRange($removal)
[IO.File]::WriteAllLines($inc,$include,[Text.UTF8Encoding]::new($true))
$out=Join-Path $work $setupName
if ($native -or $update.automaticPluginUpdate -eq $true) {
    # Generate the matching uninstaller from the same inventory, without running setup
    # against Lightroom, registering a product or copying a global preset on the build PC.
    if (!(Test-Path -LiteralPath "$stage/bin/updates/PreviewGeneratorUpdate.exe")) { throw 'Automatic updates require the native CMS client' }
    $helper=Join-Path $work 'BuildUninstaller.exe'
    & "$env:NSISDIR/makensis.exe" /V2 /WX /INPUTCHARSET UTF8 "/DSETUP_PATH=$helper" /DBUILD_PORTABLE_UNINSTALLER "/DPAYLOAD_INCLUDE=$inc" "/DAPP_ICON=$generator/assets/generator.ico" "/DVERSION=$version" "/DOWNER_HASH=$ownerHash" "/DPRESET_HASH=$presetHash" "$PSScriptRoot/PreviewGenerator.nsi"
    if ($LASTEXITCODE -ne 0) {throw 'Failed to build the uninstaller helper'}
    $process=Start-Process -FilePath $helper -ArgumentList '/S' -WorkingDirectory $work -WindowStyle Hidden -PassThru -Wait
    if ($process.ExitCode -ne 0) {throw 'Failed to write the portable uninstaller'}
    Copy-Item -LiteralPath "$work/Uninstall-PreviewGenerator.exe" -Destination $stage
}
$finalize = @()
if ($native) {
    $finalize = @("/DPORTABLE_UNINSTALL_HASH=$((Get-FileHash -LiteralPath "$stage/Uninstall-PreviewGenerator.exe").Hash)")
}
& "$env:NSISDIR/makensis.exe" /V2 /WX /INPUTCHARSET UTF8 @finalize "/DSETUP_PATH=$out" "/DPAYLOAD_INCLUDE=$inc" "/DAPP_ICON=$generator/assets/generator.ico" "/DVERSION=$version" "/DOWNER_HASH=$ownerHash" "/DPRESET_HASH=$presetHash" "$PSScriptRoot/PreviewGenerator.nsi"
if ($LASTEXITCODE -ne 0 -or !(Test-Path -LiteralPath $out)) {throw 'NSIS failed'}
$info=[Diagnostics.FileVersionInfo]::GetVersionInfo($out)
if ($info.ProductName -cne 'Preview Generator' -or $info.ProductVersion -cne $version -or $info.FileVersion -cne "$version.0") {throw 'Invalid Windows release information'}
if ($native) {
    $wrapper = Join-Path $work 'Setup'
    $null = New-Item -ItemType Directory -Path $wrapper
    $setupPath = Join-Path $wrapper $setupName
    & "$PSScriptRoot/Build-SetupWindow.ps1" -Stage $stage -Engine $out -Version $version -Destination $setupPath
    $out = $setupPath
}
Copy-Item -LiteralPath $out -Destination $release -Force
Write-Output "Staged $stage"
Get-FileHash -LiteralPath (Join-Path $release $setupName) | Format-List Path,Hash
