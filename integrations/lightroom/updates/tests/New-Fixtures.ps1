$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Security.Cryptography.Pkcs

function New-TestCertificate {
    param([string]$Name)
    $key = [Security.Cryptography.RSA]::Create(2048)
    $request = [Security.Cryptography.X509Certificates.CertificateRequest]::new(
        "CN=$Name", $key, [Security.Cryptography.HashAlgorithmName]::SHA256,
        [Security.Cryptography.RSASignaturePadding]::Pkcs1
    )
    $request.CreateSelfSigned([DateTimeOffset]::UtcNow.AddDays(-1), [DateTimeOffset]::UtcNow.AddDays(200))
}

function New-TestCms {
    param($Manifest, $Certificate)
    $content = [Security.Cryptography.Pkcs.ContentInfo]::new(
        [Text.Encoding]::UTF8.GetBytes(($Manifest | ConvertTo-Json -Compress))
    )
    $cms = [Security.Cryptography.Pkcs.SignedCms]::new($content)
    $signer = [Security.Cryptography.Pkcs.CmsSigner]::new($Certificate)
    $signer.IncludeOption = [Security.Cryptography.X509Certificates.X509IncludeOption]::EndCertOnly
    $signer.DigestAlgorithm = [Security.Cryptography.Oid]::new('2.16.840.1.101.3.4.2.1')
    $cms.ComputeSignature($signer, $true)
    [Convert]::ToBase64String($cms.Encode())
}

$trusted = New-TestCertificate 'Preview Generator fixtures only'
$other = New-TestCertificate 'Unexpected signer'
$now = [DateTimeOffset]::UtcNow
$manifest = [ordered]@{
    schema = 1
    product = 'lightroom-preview-generator'
    platform = 'windows-x64'
    version = '0.2.0'
    file = 'PreviewGenerator-Setup-0.2.0-x64.exe'
    sha256 = '6b51d431df5d7f141cbececcf79edf3dd861c3b4069f0b11661a3eefacbba918'
    size = 2
    issued = $now.AddMinutes(-1).ToString("yyyy-MM-dd'T'HH:mm:ss'Z'")
    expires = $now.AddDays(1).ToString("yyyy-MM-dd'T'HH:mm:ss'Z'")
}
$fixtures = [ordered]@{
    pin = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($trusted.RawData)).ToLowerInvariant()
    certificate = [Convert]::ToBase64String($trusted.RawData)
    publisherKey = [Convert]::ToBase64String($trusted.Export('Pkcs12', 'offline-fixture'))
    valid = New-TestCms $manifest $trusted
    foreign = New-TestCms $manifest $other
}
$manifest['changes'] = [ordered]@{ pl = 'Usprawniono odczyt ocen.'; en = 'Improved rating reads.' }
$fixtures.validChanges = New-TestCms $manifest $trusted
$fixtures.changes = $manifest.changes
$manifest['changes'] = [ordered]@{ pl = "Pierwszy wiersz.`nDrugi wiersz."; en = 'Improved rating reads.' }
$fixtures.multilineChanges = New-TestCms $manifest $trusted
$manifest['changes'] = [ordered]@{ pl = 'Brakuje drugiego języka.' }
$fixtures.partialChanges = New-TestCms $manifest $trusted
$manifest.Remove('changes')
$manifest['deliveryMode'] = 'download'
$manifest.issued = $now.ToString("yyyy-MM-dd'T'HH:mm:ss'Z'")
$manifest.expires = $now.AddDays(180).ToString("yyyy-MM-dd'T'HH:mm:ss'Z'")
$fixtures.downloadLong = New-TestCms $manifest $trusted
$manifest.expires = $now.AddDays(181).ToString("yyyy-MM-dd'T'HH:mm:ss'Z'")
$fixtures.downloadTooLong = New-TestCms $manifest $trusted
$manifest['deliveryMode'] = 'unexpected'
$fixtures.invalidDelivery = New-TestCms $manifest $trusted
$manifest.Remove('deliveryMode')
$manifest.expires = $now.AddDays(32).ToString("yyyy-MM-dd'T'HH:mm:ss'Z'")
$fixtures.installTooLong = New-TestCms $manifest $trusted
$manifest.expires = $now.AddDays(1).ToString("yyyy-MM-dd'T'HH:mm:ss'Z'")
$manifest.file = '../PreviewGenerator-Setup-0.2.0-x64.exe'
$fixtures.badName = New-TestCms $manifest $trusted
$manifest.file = 'PreviewGenerator-Setup-0.2.1-x64.exe'
$fixtures.mismatchedName = New-TestCms $manifest $trusted
$manifest.file = 'PreviewGenerator-Setup-0.2.0-x64.exe'
$manifest.platform = 'windows-arm64'
$fixtures.badPlatform = New-TestCms $manifest $trusted
$manifest.platform = 'windows-x64'
$manifest.size = 999999999
$fixtures.oversize = New-TestCms $manifest $trusted
$manifest.size = 2
$manifest.issued = $now.AddDays(-2).ToString("yyyy-MM-dd'T'HH:mm:ss'Z'")
$manifest.expires = $now.AddDays(-1).ToString("yyyy-MM-dd'T'HH:mm:ss'Z'")
$fixtures.expired = New-TestCms $manifest $trusted
$manifest.issued = $now.AddMinutes(-1).ToString("yyyy-MM-dd'T'HH:mm:ss'Z'")
$manifest.expires = $now.AddDays(1).ToString("yyyy-MM-dd'T'HH:mm:ss'Z'")
$manifest.version = '0.1.0'
$manifest.file = 'PreviewGenerator-Setup-0.1.0-x64.exe'
$fixtures.current = New-TestCms $manifest $trusted
$manifest.version = '0.0.9'
$manifest.file = 'PreviewGenerator-Setup-0.0.9-x64.exe'
$fixtures.downgrade = New-TestCms $manifest $trusted
$fixtures | ConvertTo-Json -Compress
