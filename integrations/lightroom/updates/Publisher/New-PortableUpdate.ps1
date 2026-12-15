#Requires -Version 5.1
#Requires -PSEdition Desktop
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$PluginRoot,
    [Parameter(Mandatory)][string]$InstallerPath,
    [Parameter(Mandatory)][Security.Cryptography.X509Certificates.X509Certificate2]$ManifestSigner,
    [Parameter(Mandatory)][string]$OutputDirectory
)

$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.IO.Compression
Add-Type -AssemblyName System.Security

$updates = Split-Path -Parent $PSScriptRoot
$module = Import-Module (Join-Path $updates 'Client/UpdateCore.psm1') -DisableNameChecking -PassThru
$bundleSource = Join-Path $updates 'Native/PortableBundle.cs'
$references = 'System.dll', 'System.Core.dll', 'System.IO.Compression.dll', 'System.Web.Extensions.dll'
$bundle = Add-Type -TypeDefinition ([IO.File]::ReadAllText($bundleSource)) -ReferencedAssemblies $references -PassThru -WarningAction SilentlyContinue |
    Where-Object FullName -CEQ 'PortableBundle'
$binding = [Reflection.BindingFlags]'Static, NonPublic'
$isPayloadFile = $bundle.GetMethod('IsPayloadFile', $binding)
$allowedDirectories = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
foreach ($name in $bundle.GetMethod('RequiredPayloadFileNames', $binding).Invoke($null, $null)) {
    $folder = $name
    while ($folder.Contains('/')) {
        $folder = $folder.Substring(0, $folder.LastIndexOf('/'))
        [void]$allowedDirectories.Add($folder)
    }
}

function Get-OwnedFiles([IO.DirectoryInfo]$Root) {
    $paths = [Collections.Generic.SortedDictionary[string, string]]::new([StringComparer]::Ordinal)
    $pending = [Collections.Generic.Queue[IO.DirectoryInfo]]::new()
    $pending.Enqueue($Root)
    while ($pending.Count -gt 0) {
        $directory = $pending.Dequeue()
        foreach ($item in $directory.EnumerateFileSystemInfos()) {
            if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw 'LR_UPDATE_BUNDLE_FORMAT' }
            $name = $item.FullName.Substring($Root.FullName.Length + 1).Replace('\', '/')
            if ($item -is [IO.DirectoryInfo]) {
                if (!$allowedDirectories.Contains($name)) { throw 'LR_UPDATE_BUNDLE_FORMAT' }
                $pending.Enqueue($item)
            } else {
                if (!$isPayloadFile.Invoke($null, [object[]]@($name))) { throw 'LR_UPDATE_BUNDLE_FORMAT' }
                $paths.Add($name, $item.FullName)
            }
        }
    }
    return ,$paths
}

function Open-PublisherFile([string]$Path) {
    & $module { param($Name) Assert-PreviewGeneratorPlainPath $Name $false } $Path
    return [IO.File]::Open($Path, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::Read)
}

$root = Get-Item -LiteralPath $PluginRoot -Force
$installer = Get-Item -LiteralPath $InstallerPath -Force
$output = Get-Item -LiteralPath $OutputDirectory -Force
& $module {
    param($Plugin, $Destination)
    Assert-PreviewGeneratorPlainPath $Plugin $true
    Assert-PreviewGeneratorPlainPath $Destination $true
} $root.FullName $output.FullName
if ($root.Name -cne 'PreviewGenerator.lrplugin' -or
    $installer.Name -cnotmatch '\APreviewGenerator-Setup-(?<version>(?:0|[1-9][0-9]{0,9})\.(?:0|[1-9][0-9]{0,9})\.(?:0|[1-9][0-9]{0,9}))-x64\.exe\z') {
    throw 'LR_UPDATE_BUNDLE_FORMAT'
}
$version = $Matches.version
$now = [DateTime]::UtcNow
if (!$ManifestSigner.HasPrivateKey -or $now -lt $ManifestSigner.NotBefore.ToUniversalTime() -or
    $now -gt $ManifestSigner.NotAfter.ToUniversalTime()) {
    throw 'LR_UPDATE_FEED_SIGNATURE'
}
$signerPin = & $module { param($Raw) Get-PreviewGeneratorHash $Raw } $ManifestSigner.RawData

$paths = Get-OwnedFiles $root
$releasePath = $paths['bin/updates/Release.json']
$uninstallerPath = $paths['Uninstall-PreviewGenerator.exe']
if (!$releasePath -or !$uninstallerPath) { throw 'LR_UPDATE_BUNDLE_FORMAT' }

$limit = 160MB
$utf8 = [Text.UTF8Encoding]::new($false, $true)
$installerStream = Open-PublisherFile $installer.FullName
try {
    $installerHash = & $module {
        param($Stream, $Path, $Version, $Limit)
        $candidate = [pscustomobject]@{Version = ConvertTo-PreviewGeneratorVersion $Version 'LR_UPDATE_BUNDLE_FORMAT'}
        if ($Stream.Length -le 0 -or $Stream.Length -gt $Limit) { throw 'LR_UPDATE_DOWNLOAD_SIZE' }
        Assert-PreviewGeneratorPortableExecutable $Stream
        Assert-PreviewGeneratorInstallerVersion $Path $candidate
        $Stream.Position = 0
        Get-PreviewGeneratorHash $Stream
    } $installerStream $installer.FullName $version $limit
} finally { $installerStream.Dispose() }

$metadata = $utf8.GetBytes(([ordered]@{
    schema = 1
    product = 'lightroom-preview-generator'
    platform = 'windows-x64'
    version = $version
    installerSha256 = $installerHash
} | ConvertTo-Json -Compress))

$memory = [IO.MemoryStream]::new()
try {
    $archive = [IO.Compression.ZipArchive]::new($memory, [IO.Compression.ZipArchiveMode]::Create, $true, $utf8)
    try {
        $entry = $archive.CreateEntry('update.json').Open()
        try { $entry.Write($metadata, 0, $metadata.Length) }
        finally { $entry.Dispose() }
        $totalBytes = $metadata.Length
        foreach ($file in $paths.GetEnumerator()) {
            $source = Open-PublisherFile $file.Value
            try {
                $totalBytes += $source.Length
                if ($source.Length -le 0 -or $totalBytes -gt $limit) { throw 'LR_UPDATE_DOWNLOAD_SIZE' }
                if ($file.Value -ceq $uninstallerPath) {
                    & $module {
                        param($Stream, $Path, $Version)
                        Assert-PreviewGeneratorPortableExecutable $Stream
                        Assert-PreviewGeneratorInstallerVersion $Path ([pscustomobject]@{Version = [version]$Version})
                    } $source $file.Value $version
                    $source.Position = 0
                }
                if ($file.Value -ceq $releasePath) {
                    if ($source.Length -gt 8KB) { throw 'LR_UPDATE_BUNDLE_FORMAT' }
                    $reader = [IO.StreamReader]::new($source, $utf8, $false, 1024, $true)
                    try { $release = $reader.ReadToEnd().TrimStart([char]0xFEFF) | ConvertFrom-Json }
                    catch { throw 'LR_UPDATE_BUNDLE_FORMAT' }
                    finally { $reader.Dispose() }
                    $source.Position = 0
                }
                $entry = $archive.CreateEntry($file.Key).Open()
                try { $source.CopyTo($entry) }
                finally { $entry.Dispose() }
            } finally { $source.Dispose() }
        }
    } finally { $archive.Dispose() }
    if ($memory.Length -gt $limit) { throw 'LR_UPDATE_DOWNLOAD_SIZE' }
    $zip = $memory.ToArray()
} finally { $memory.Dispose() }

if (@($release.manifestSignerSha256) -cnotcontains $signerPin) { throw 'LR_UPDATE_BUNDLE_MISMATCH' }
$treeHash = $bundle.GetMethod('Validate', $binding).Invoke($null, [object[]]@(
    $zip, $version, $installerHash, [string]$release.feedUrl, [string[]]$release.manifestSignerSha256
))

$content = [Security.Cryptography.Pkcs.ContentInfo]::new($zip)
$cms = [Security.Cryptography.Pkcs.SignedCms]::new($content)
$signer = [Security.Cryptography.Pkcs.CmsSigner]::new($ManifestSigner)
$signer.IncludeOption = [Security.Cryptography.X509Certificates.X509IncludeOption]::EndCertOnly
$signer.DigestAlgorithm = [Security.Cryptography.Oid]::new('2.16.840.1.101.3.4.2.1')
$cms.ComputeSignature($signer, $true)
$cms.CheckSignature($true)
$bytes = $cms.Encode()
if ($bytes.Length -gt $limit + 64KB) { throw 'LR_UPDATE_DOWNLOAD_SIZE' }

$path = Join-Path $output.FullName "PreviewGenerator-Update-$version.p7m"
$pending = Join-Path $output.FullName ('.portable-' + [Guid]::NewGuid().ToString('N') + '.pending')
$created = $false
try {
    $file = [IO.File]::Open($pending, [IO.FileMode]::CreateNew, [IO.FileAccess]::Write, [IO.FileShare]::None)
    $created = $true
    try {
        $file.Write($bytes, 0, $bytes.Length)
        $file.Flush($true)
    } finally { $file.Dispose() }
    [IO.File]::Move($pending, $path)
    $created = $false
} finally {
    if ($created) { [IO.File]::Delete($pending) }
}

[pscustomobject]@{
    Bundle = $path
    Version = $version
    InstallerSha256 = $installerHash
    ManifestSignerSha256 = $signerPin
    TreeSha256 = $treeHash
}
