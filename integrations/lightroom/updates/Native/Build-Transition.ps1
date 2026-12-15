# Create a local bridge for one existing installation. Never publish this personalized file.
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$PluginRoot,
    [Parameter(Mandatory)][string]$SignedRelease,
    [Parameter(Mandatory)][string]$OutputPath
)
$ErrorActionPreference = 'Stop'
$root = Get-Item -LiteralPath $PluginRoot
if ($root.Name -cne 'PreviewGenerator.lrplugin' -or
    [IO.File]::ReadAllText("$root/PreviewGenerator.owner") -cne 'com.previewgenerator.lightroom/1') {throw 'LR_UPDATE_APPLY_OWNER'}
$channel = Get-Content -LiteralPath "$root/bin/updates/Release.json" -Raw | ConvertFrom-Json
$manifest = Get-Item -LiteralPath "$SignedRelease/latest.p7m"
Add-Type -AssemblyName System.Security
$cms = [Security.Cryptography.Pkcs.SignedCms]::new()
$cms.Decode([IO.File]::ReadAllBytes($manifest.FullName))
$cms.CheckSignature($true)
$hash = [Security.Cryptography.SHA256]::Create()
try { $pin = [BitConverter]::ToString($hash.ComputeHash($cms.SignerInfos[0].Certificate.RawData)).Replace('-','').ToLowerInvariant() }
finally { $hash.Dispose() }
if ($cms.SignerInfos.Count -ne 1 -or $channel.manifestSignerSha256 -cnotcontains $pin) {throw 'LR_UPDATE_FEED_SIGNATURE'}
$metadata = [Text.Encoding]::UTF8.GetString($cms.ContentInfo.Content) | ConvertFrom-Json
if ($metadata.version -cnotmatch '^\d+\.\d+\.\d+$' -or $metadata.product -cne 'lightroom-preview-generator') {throw 'LR_UPDATE_FEED_FORMAT'}
$bundle = Get-Item -LiteralPath "$SignedRelease/PreviewGenerator-Update-$($metadata.version).p7m"
if ((Get-FileHash -LiteralPath $bundle.FullName).Hash -ine $metadata.bundleSha256 -or $bundle.Length -ne $metadata.bundleSize) {throw 'LR_UPDATE_BUNDLE_MISMATCH'}
$output = [IO.Path]::GetFullPath($OutputPath)
if ([IO.File]::Exists($output)) {throw 'Choose a new transition output file.'}
$target = [IO.Path]::Combine([IO.Path]::GetDirectoryName($output), [Guid]::NewGuid().ToString('N')+'.txt')
$versionFile = $target + '.version'
$uiManifest = $target + '.manifest'
$assets = (Resolve-Path "$PSScriptRoot/../../../kadrproof").Path
$compiler = "$env:WINDIR\Microsoft.NET\Framework64\v4.0.30319\csc.exe"
try {
    [IO.File]::WriteAllText($target, $root.FullName, [Text.UTF8Encoding]::new($false))
    [IO.File]::WriteAllText($versionFile, $metadata.version, [Text.UTF8Encoding]::new($false))
    $uiXml = [IO.File]::ReadAllText("$assets/kadrproof.manifest").Replace('KadrProof.Desktop','PreviewGenerator.Setup').Replace('@APP_VERSION@',"$($metadata.version).0")
    [IO.File]::WriteAllText($uiManifest, $uiXml, [Text.UTF8Encoding]::new($false))
    $source = 'Transition.cs','PortableApply.cs','PortableBundle.cs','WindowHost.cs','UpdateWindow.cs','WindowChrome.cs','WindowsFolderPicker.cs','FluentControls.cs','PreviewGeneratorUpdate.cs' | ForEach-Object {Join-Path $PSScriptRoot $_}
    $parameters = @('/nologo','/target:winexe','/main:Transition','/define:PG_TRANSITION','/platform:x64','/optimize+','/warnaserror+','/codepage:65001',
        '/reference:System.Security.dll','/reference:System.Web.Extensions.dll','/reference:System.IO.Compression.dll','/reference:System.Windows.Forms.dll','/reference:System.Drawing.dll',
        "/win32manifest:$uiManifest","/win32icon:$assets/assets/generator.ico",
        "/resource:$target,target.txt","/resource:$versionFile,version.txt","/resource:$($manifest.FullName),latest.p7m","/resource:$($bundle.FullName),$($bundle.Name)","/out:$output")
    & $compiler @parameters @source
    if ($LASTEXITCODE -ne 0) {throw 'Transition build failed'}
} finally { [IO.File]::Delete($target); [IO.File]::Delete($versionFile); [IO.File]::Delete($uiManifest) }
Get-FileHash -LiteralPath $output
