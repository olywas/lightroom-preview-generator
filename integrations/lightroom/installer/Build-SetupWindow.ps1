# One GUI for first installation, repair and updates. Only build inputs are consumed here.
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$Stage,
    [Parameter(Mandatory)][string]$Engine,
    [Parameter(Mandatory)][ValidatePattern('^\d+\.\d+\.\d+$')][string]$Version,
    [Parameter(Mandatory)][string]$Destination,
    [string]$PreferredPluginPath
)
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.IO.Compression
Add-Type -AssemblyName System.IO.Compression.FileSystem
$root = Get-Item -LiteralPath $Stage
$backend = Get-Item -LiteralPath $Engine
$destination = [IO.Path]::GetFullPath($Destination)
if (Test-Path -LiteralPath $destination) { throw 'Output already exists.' }
if ($root.Name -cne 'PreviewGenerator.lrplugin' -or
    [IO.File]::ReadAllText("$root/PreviewGeneratorVersion.lua").Trim() -cne "return '$Version'" -or
    $backend.VersionInfo.ProductVersion -cne $Version) { throw 'Setup version mismatch.' }
$native = (Resolve-Path "$PSScriptRoot/../updates/Native").Path
$icon = (Resolve-Path "$PSScriptRoot/../../kadrproof/assets/generator.ico").Path
$manifest = Join-Path $root.Parent.FullName 'interface.manifest'
$work = [IO.Directory]::CreateDirectory((Join-Path $root.Parent.FullName ('setup-' + [guid]::NewGuid().ToString('N')))).FullName
$utf8 = [Text.UTF8Encoding]::new($false)
$payload = Join-Path $work 'payload.zip'
$files = [Collections.Generic.SortedDictionary[string,string]]::new([StringComparer]::Ordinal)
foreach ($f in Get-ChildItem -LiteralPath $root.FullName -Recurse -Force) {
    if ($f.Attributes -band [IO.FileAttributes]::ReparsePoint) {throw 'Links in a release are not supported.'}
    if (!$f.PSIsContainer) { $files.Add($f.FullName.Substring($root.FullName.Length + 1).Replace('\','/'),$f.FullName) }
}
$listing = [Text.StringBuilder]::new()
$stream = [IO.File]::Open($payload, [IO.FileMode]::CreateNew)
try {
    $archive = [IO.Compression.ZipArchive]::new($stream,[IO.Compression.ZipArchiveMode]::Create,$true,$utf8)
    try {
        foreach ($file in $files.GetEnumerator()) {
            $checksum = (Get-FileHash -LiteralPath $file.Value).Hash.ToLowerInvariant()
            [void]$listing.Append($checksum + '  ' + $file.Key + [char]10)
            [void][IO.Compression.ZipFileExtensions]::CreateEntryFromFile($archive,$file.Value,$file.Key,[IO.Compression.CompressionLevel]::Optimal)
        }
    } finally { $archive.Dispose() }
} finally { $stream.Dispose() }
$hash = [Security.Cryptography.SHA256]::Create()
try { $tree = [BitConverter]::ToString($hash.ComputeHash($utf8.GetBytes($listing.ToString()))).Replace('-','').ToLowerInvariant() }
finally { $hash.Dispose() }
$resources = [ordered]@{
    'engine.sha256' = (Get-FileHash -LiteralPath $backend.FullName).Hash.ToLowerInvariant()
    'payload.sha256' = (Get-FileHash -LiteralPath $payload).Hash.ToLowerInvariant()
    'tree.sha256' = $tree
    'version.txt' = $Version
}
if ($PreferredPluginPath) {
    # Never include paths from a developer's machine in a distributable setup.
    if ([IO.Path]::GetFileName($destination) -notmatch '^PreviewGenerator-Local-[0-9.]+\.exe$') { throw 'Use an explicitly local output name for a personalized build.' }
    $preferred = Get-Item -LiteralPath $PreferredPluginPath
    if ($preferred.Name -cne 'PreviewGenerator.lrplugin' -or
        [IO.File]::ReadAllText("$preferred/PreviewGenerator.owner") -cne 'com.previewgenerator.lightroom/1') { throw 'Invalid preferred folder.' }
    $resources.Add('preferred.txt',$preferred.FullName)
}
$assembly = Join-Path $work 'Version.cs'
[IO.File]::WriteAllText($assembly, @"
using System.Reflection;
[assembly: AssemblyTitle("Preview Generator")]
[assembly: AssemblyProduct("Preview Generator")]
[assembly: AssemblyVersion("$Version.0")]
[assembly: AssemblyFileVersion("$Version.0")]
[assembly: AssemblyInformationalVersion("$Version")]
"@, $utf8)
$params = @('/nologo','/target:winexe','/main:SetupHost','/platform:x64','/optimize+','/warnaserror+','/codepage:65001',
    '/reference:System.Security.dll','/reference:System.Web.Extensions.dll','/reference:System.IO.Compression.dll',
    '/reference:System.Drawing.dll','/reference:System.Windows.Forms.dll',"/win32icon:$icon","/win32manifest:$manifest",
    "/resource:$($backend.FullName),engine.exe","/resource:$payload,payload.zip","/out:$destination")
foreach ($item in $resources.GetEnumerator()) {
    $path = Join-Path $work $item.Key
    [IO.File]::WriteAllText($path,$item.Value,$utf8)
    $params += "/resource:$path,$($item.Key)"
}
$source = 'PreviewGeneratorUpdate.cs','PortableApply.cs','PortableBundle.cs','WindowHost.cs','UpdateWindow.cs','WindowChrome.cs','WindowsFolderPicker.cs','FluentControls.cs','SetupHost.cs' | ForEach-Object {Join-Path $native $_}
& "$env:WINDIR\Microsoft.NET\Framework64\v4.0.30319\csc.exe" @params $assembly @source
if ($LASTEXITCODE -ne 0) {throw 'Native Windows setup build failed.'}
$info = [Diagnostics.FileVersionInfo]::GetVersionInfo($destination)
if ($info.ProductName -cne 'Preview Generator' -or $info.ProductVersion -cne $Version -or $info.FileVersion -cne "$Version.0") {
    throw 'Invalid native setup product information.'
}
