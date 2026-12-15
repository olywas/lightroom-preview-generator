# Windows PowerShell 5.1, isolated test only. No live install or published release is used.
param([Parameter(Mandatory)][string]$PluginRoot,[Parameter(Mandatory)][string]$TestFolder)
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Security
Add-Type -AssemblyName System.IO.Compression
Add-Type -AssemblyName System.IO.Compression.FileSystem
$stage = (Resolve-Path -LiteralPath $PluginRoot).Path
$scratch = Join-Path (Resolve-Path $TestFolder).Path ('auto-' + [guid]::NewGuid().ToString('N').Substring(0,8))
$state = Join-Path $scratch 'PreviewGeneratorUpdates'
[void][IO.Directory]::CreateDirectory($state)
$utf8 = [Text.UTF8Encoding]::new($false)
$client = Join-Path $scratch 'TestFlow.exe'
$source = 'PreviewGeneratorUpdate.cs','PortableApply.cs','PortableBundle.cs','WindowHost.cs','TestAutomaticFlow.cs' | ForEach-Object {Join-Path $PSScriptRoot $_}
& "$env:SystemRoot\Microsoft.NET\Framework64\v4.0.30319\csc.exe" /nologo /target:exe /main:TestAutomaticFlow /platform:x64 /optimize+ /warnaserror+ /codepage:65001 /reference:System.Security.dll /reference:System.Web.Extensions.dll /reference:System.IO.Compression.dll /reference:System.Drawing.dll /reference:System.Windows.Forms.dll "/out:$client" @source
if ($LASTEXITCODE) {throw 'Fixture compilation failed'}
[IO.File]::WriteAllText("$scratch/fixture.flag",'1')
$key = [Security.Cryptography.RSACng]::new(2048)
$request = [Security.Cryptography.X509Certificates.CertificateRequest]::new('CN=PG isolated tests',$key,[Security.Cryptography.HashAlgorithmName]::SHA256,[Security.Cryptography.RSASignaturePadding]::Pkcs1)
$now = [DateTimeOffset]::UtcNow
$cert = $request.CreateSelfSigned($now.AddDays(-1),$now.AddDays(2))
function Get-SampleHash([byte[]]$bytes) {
    $sha = [Security.Cryptography.SHA256]::Create()
    try {return [BitConverter]::ToString($sha.ComputeHash($bytes)).Replace('-','').ToLowerInvariant()} finally {$sha.Dispose()}
}
function Write-SignedTestData([string]$path,[byte[]]$bytes) {
    $cms = [Security.Cryptography.Pkcs.SignedCms]::new([Security.Cryptography.Pkcs.ContentInfo]::new($bytes))
    $signer = [Security.Cryptography.Pkcs.CmsSigner]::new($cert)
    $signer.IncludeOption = [Security.Cryptography.X509Certificates.X509IncludeOption]::EndCertOnly
    $signer.DigestAlgorithm = [Security.Cryptography.Oid]::new('2.16.840.1.101.3.4.2.1')
    $cms.ComputeSignature($signer,$true)
    [IO.File]::WriteAllBytes($path,$cms.Encode())
}
function New-TestTree([string]$path,[int]$revision) {
    $version = "$($baseVersion.Major).$($baseVersion.Minor).$revision"
    Copy-Item -LiteralPath $stage -Destination $path -Recurse
    Copy-Item -LiteralPath $client -Destination "$path\bin\updates\PreviewGeneratorUpdate.exe" -Force
    $config = @{installedVersion=$version; deliveryMode='download'; automaticPluginUpdate=$true; feedUrl='https://updates.example.test/test/latest.p7m';manifestSignerSha256=@(Get-SampleHash $cert.RawData);installerSignerSha256=@()}
    [IO.File]::WriteAllText("$path\bin\updates\Release.json",($config | ConvertTo-Json -Compress),$utf8)
    [IO.File]::WriteAllText("$path\PreviewGeneratorVersion.lua","return '$version'",$utf8)
    [IO.File]::WriteAllText("$path\Info.lua",([IO.File]::ReadAllText("$stage\Info.lua") -replace 'revision = [0-9]+,',"revision = $revision,"),$utf8)
}
$plugin = Join-Path $scratch 'PreviewGenerator.lrplugin'
$baseVersion = [version](Get-Content -LiteralPath "$stage/bin/updates/Release.json" -Raw | ConvertFrom-Json).installedVersion
$baseRevision = $baseVersion.Build
New-TestTree $plugin $baseRevision
$active = "$plugin\bin\updates\PreviewGeneratorUpdate.exe"
try {
    foreach ($i in ($baseRevision+1)..($baseRevision+2)) {
        $version="$($baseVersion.Major).$($baseVersion.Minor).$i"
        $files = Join-Path $scratch "release-$i"
        New-TestTree $files $i
        $exeHash = Get-SampleHash $utf8.GetBytes("installer-$i")
        $metadata = @{schema=1;product='lightroom-preview-generator';platform='windows-x64';version=$version;installerSha256=$exeHash}
        [IO.File]::WriteAllText("$files/update.json",($metadata | ConvertTo-Json -Compress),$utf8)
        $zip = [IO.MemoryStream]::new()
        $archive = [IO.Compression.ZipArchive]::new($zip,[IO.Compression.ZipArchiveMode]::Create,$true,$utf8)
        try {
            foreach ($f in (Get-ChildItem -LiteralPath $files -Recurse -File)) {
                $name = $f.FullName.Substring($files.Length+1).Replace('\','/')
                [void][IO.Compression.ZipFileExtensions]::CreateEntryFromFile($archive,$f.FullName,$name)
            }
        } finally {$archive.Dispose()}
        $bundle="$scratch\PreviewGenerator-Update-$version.p7m"
        Write-SignedTestData $bundle $zip.ToArray()
        $zip.Dispose()
        $manifest=@{schema=1;product=$metadata.product;platform=$metadata.platform;version=$version;deliveryMode='download';sha256=$exeHash;size=100;file="PreviewGenerator-Setup-$version-x64.exe";bundleSize=(Get-Item $bundle).Length;bundleSha256=(Get-FileHash $bundle).Hash.ToLowerInvariant();issued=$now.UtcDateTime.ToString("yyyy-MM-dd'T'HH:mm:ss'Z'");expires=$now.AddDays(1).UtcDateTime.ToString("yyyy-MM-dd'T'HH:mm:ss'Z'")}
        Write-SignedTestData "$scratch\latest.p7m" $utf8.GetBytes(($manifest|ConvertTo-Json -Compress))
        [IO.File]::WriteAllText("$state/open",'1')
        $before = (Get-FileHash "$plugin/Info.lua").Hash
        try {
            $result=& $active fixture $scratch
            if ($LASTEXITCODE -or $result -ne 'OPEN') {throw 'Client failed to open the updater'}
            for ($j=0; $j -lt 100 -and !(Test-Path "$state/waiting"); $j++) {
                if (Test-Path "$state/failed") { throw (Get-Content "$state/failed") }
                Start-Sleep -Milliseconds 100
            }
            if (!(Test-Path "$state/waiting")) { throw 'No waiting phase' }
            Remove-Item -LiteralPath "$state/waiting"
            if ((Get-FileHash "$plugin/Info.lua").Hash -ne $before) {throw 'Live installation changed'}
        } finally { Remove-Item -LiteralPath "$state/open" }
        $status = $null
        for ($j=0; $j -lt 100; $j++) {
            Start-Sleep -Milliseconds 150
            if (Test-Path "$state/failed") { throw (Get-Content "$state/failed") }
            # The worker atomically replaces its status before signalling completion.
            # Do not race its file handle or read the previous iteration's result.
            if (!(Test-Path "$state/completed")) { continue }
            $status = [IO.File]::ReadAllText("$state/apply-status.json") | ConvertFrom-Json
            if ($status.status -eq 'ERROR') { throw $status.code }
            if ($status.status -eq 'INSTALLED') {break}
        }
        if ($status.status -ne 'INSTALLED' -or [IO.File]::ReadAllText("$state/completed") -ne $version -or
            (Get-FileHash "$scratch/$($status.backup)/Info.lua").Hash -ne $before) {throw 'Apply or rollback inventory failed'}
        Remove-Item -LiteralPath "$state/completed"
        $result=& $active fixture $scratch
        if ($LASTEXITCODE -or $result -ne 'CURRENT') {throw 'Version recheck failed'}
        "PASS: signed test update to $version with backup and recheck"
    }
} finally { $cert.Dispose(); $key.Dispose() }
