param(
    [Parameter(Mandatory = $true)][string]$Version,
    [Parameter(Mandatory = $true)][string]$InstallerPath,
    [ValidatePattern('\A[a-f0-9]{64}\z')][string]$InstallerSignerSha256,
    [Parameter(Mandatory = $true)][Security.Cryptography.X509Certificates.X509Certificate2]$ManifestCertificate,
    [Parameter(Mandatory = $true)][string]$OutputDirectory,
    [ValidateRange(1, 180)][int]$ValidDays = 7,
    [switch]$DownloadOnly,
    [string]$ChangesPl,
    [string]$ChangesEn
)

$ErrorActionPreference = 'Stop'
if (!$DownloadOnly -and !$InstallerSignerSha256) { throw 'LR_UPDATE_PACKAGE_SIGNATURE' }
if (!$DownloadOnly -and $ValidDays -gt 31) { throw 'LR_UPDATE_FEED_EXPIRED' }
$client = Join-Path (Split-Path -Parent $PSScriptRoot) 'Client/UpdateCore.psm1'
$module = Import-Module $client -DisableNameChecking -PassThru
$changes = $null
if ($PSBoundParameters.ContainsKey('ChangesPl') -or $PSBoundParameters.ContainsKey('ChangesEn')) {
    $changes = & $module {
        param([string]$Polish, [string]$English)
        ConvertTo-PreviewGeneratorReleaseChanges ([pscustomobject]@{ pl = $Polish; en = $English })
    } $ChangesPl $ChangesEn
}

if (!(Test-Path -LiteralPath $OutputDirectory -PathType Container)) { throw 'Choose an existing output directory.' }
$installer = Get-Item -LiteralPath $InstallerPath
$expected = "PreviewGenerator-Setup-$Version-x64.exe"
if ($installer.PSIsContainer -or $installer.Name -cne $expected) { throw "Expected installer name: $expected" }

$lock = [IO.File]::Open($installer.FullName, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::Read)
try {
    $package = & $module {
        param($Stream, [string]$Path, [string]$Value, [string]$Pin, [bool]$SaveOnly)
        $candidate = [pscustomobject]@{Version = ConvertTo-PreviewGeneratorVersion $Value 'LR_UPDATE_FEED_FORMAT'}
        if ($Stream.Length -le 0 -or $Stream.Length -gt $script:PackageLimit) { throw 'LR_UPDATE_DOWNLOAD_SIZE' }
        if ($SaveOnly) { Assert-PreviewGeneratorPortableExecutable $Stream }
        if ($Pin) { Assert-PreviewGeneratorInstaller $Path $candidate @($Pin) }
        else { Assert-PreviewGeneratorInstallerVersion $Path $candidate }
        $Stream.Position = 0
        [pscustomobject]@{Size = $Stream.Length; Sha256 = Get-PreviewGeneratorHash $Stream}
    } $lock $installer.FullName $Version $InstallerSignerSha256 ([bool]$DownloadOnly)
} finally { $lock.Dispose() }

if (!$ManifestCertificate.HasPrivateKey) { throw 'The manifest certificate needs an available private key.' }
Add-Type -AssemblyName System.Security
$now = [DateTimeOffset]::UtcNow
$format = "yyyy-MM-dd'T'HH:mm:ss'Z'"
$culture = [Globalization.CultureInfo]::InvariantCulture
$expires = $now.AddDays($ValidDays)
if ($expires.UtcDateTime -gt $ManifestCertificate.NotAfter.ToUniversalTime()) {
    throw 'The manifest would outlive the signing certificate. Shorten its validity or renew the certificate.'
}
$manifest = [ordered]@{
    schema = 1
    product = 'lightroom-preview-generator'
    platform = 'windows-x64'
    version = $Version
    file = $installer.Name
    sha256 = $package.Sha256
    size = $package.Size
    issued = $now.ToString($format, $culture)
    expires = $expires.ToString($format, $culture)
}
if ($null -ne $changes) { $manifest['changes'] = $changes }
if ($DownloadOnly) { $manifest['deliveryMode'] = 'download' }
$content = [Security.Cryptography.Pkcs.ContentInfo]::new(
    [Text.Encoding]::UTF8.GetBytes(($manifest | ConvertTo-Json -Compress))
)
$cms = [Security.Cryptography.Pkcs.SignedCms]::new($content)
$signer = [Security.Cryptography.Pkcs.CmsSigner]::new($ManifestCertificate)
$signer.IncludeOption = [Security.Cryptography.X509Certificates.X509IncludeOption]::EndCertOnly
$signer.DigestAlgorithm = [Security.Cryptography.Oid]::new('2.16.840.1.101.3.4.2.1')
$cms.ComputeSignature($signer, $false)
$bytes = $cms.Encode()
$pin = & $module { param($Certificate) Get-PreviewGeneratorHash $Certificate.RawData } $ManifestCertificate
$checked = & $module {
    param($Bytes, $Pin, $Now)
    Read-PreviewGeneratorManifest $Bytes @($Pin) $Now
} $bytes $pin $now

$path = Join-Path (Resolve-Path -LiteralPath $OutputDirectory).Path 'latest.p7m'
$output = [IO.File]::Open($path, [IO.FileMode]::CreateNew, [IO.FileAccess]::Write, [IO.FileShare]::None)
try {
    try { $output.Write($bytes, 0, $bytes.Length) }
    finally { $output.Dispose() }
} catch {
    [IO.File]::Delete($path)
    throw
}
[pscustomobject]@{
    Manifest = $path
    ManifestSignerSha256 = $pin
    InstallerSignerSha256 = $(if ($InstallerSignerSha256) { $InstallerSignerSha256 })
    DeliveryMode = $checked.DeliveryMode
    Release = $checked.Fingerprint
}
