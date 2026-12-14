param([string]$FixturePowerShell = 'pwsh.exe')

$ErrorActionPreference = 'Stop'
$client = Join-Path (Split-Path -Parent $PSScriptRoot) 'Client'
$entry = Join-Path $client 'Update.ps1'
$modulePath = Join-Path $client 'UpdateCore.psm1'

function Assert-Equal {
    param($Expected, $Actual, [string]$Name)
    if ($Expected -cne $Actual) {
        throw "${Name}: expected '$Expected', got '$Actual'."
    }
}

function Expect-Failure {
    param([string]$Code, [scriptblock]$Operation)
    try { $null = & $Operation } catch {
        Assert-Equal $Code $_.Exception.Message 'Rejected with a stable code'
        return
    }
    throw "Expected rejection $Code."
}

function Invoke-UpdateCommand {
    param([string]$Mode, [string]$Lang, [string]$Script = $entry, [string]$Release)
    $powershell = Join-Path $PSHOME 'powershell.exe'
    $utf8 = New-Object Text.UTF8Encoding($false, $true)
    $start = New-Object Diagnostics.ProcessStartInfo
    $start.FileName = $powershell
    $start.Arguments = '-NoLogo -NoProfile -NonInteractive -File "{0}" -Mode {1} -Lang {2}' -f $Script, $Mode, $Lang
    if ($Release) { $start.Arguments += " -Release $Release" }
    $start.UseShellExecute = $false
    $start.CreateNoWindow = $true
    $start.RedirectStandardOutput = $true
    $start.RedirectStandardError = $true
    $start.StandardOutputEncoding = $utf8
    $process = [Diagnostics.Process]::Start($start)
    try {
        $stdout = $process.StandardOutput.ReadToEnd()
        $stderr = $process.StandardError.ReadToEnd()
        $process.WaitForExit()
        Assert-Equal 0 $process.ExitCode "CLI exit for $Mode/$Lang"
        Assert-Equal '' $stderr "No stderr for $Mode/$Lang"
        Assert-Equal 1 ($stdout.TrimEnd() -split '[\r\n]+').Count "Single JSON line for $Mode/$Lang"
        $stdout | ConvertFrom-Json
    } finally { $process.Dispose() }
}

if (!(Test-Path -LiteralPath $entry) -or !(Test-Path -LiteralPath $modulePath)) {
    throw 'The offline update client must provide Update.ps1 and UpdateCore.psm1.'
}

foreach ($mode in 'check', 'install') {
    foreach ($lang in 'pl', 'en') {
        $result = Invoke-UpdateCommand $mode $lang
        Assert-Equal 'UNCONFIGURED' $result.status "Offline default $mode/$lang"
        Assert-Equal 'LR_UPDATE_UNCONFIGURED' $result.code 'Offline default code'
        if ($lang -eq 'pl' -and $result.message -notmatch '\p{IsLatin-1Supplement}|\p{IsLatinExtended-A}') {
            throw 'The Polish message must survive UTF-8 output.'
        }
    }
}
Assert-Equal 'LR_UPDATE_ARGUMENTS' (Invoke-UpdateCommand 'invalid' 'en').code 'Invalid CLI mode'

$fixtures = & $FixturePowerShell -NoLogo -NoProfile -NonInteractive -File (Join-Path $PSScriptRoot 'New-Fixtures.ps1') | ConvertFrom-Json
if ($LASTEXITCODE -ne 0) { throw 'Synthetic CMS fixture generation failed.' }
$module = Import-Module $modulePath -Force -PassThru

function Read-Fixture {
    param([string]$Name)
    & $module {
        param([byte[]]$Bytes, [string]$Pin)
        Read-PreviewGeneratorManifest -Bytes $Bytes -Pins @($Pin) -Now ([DateTimeOffset]::UtcNow)
    } ([Convert]::FromBase64String($fixtures.$Name)) $fixtures.pin
}

$valid = Read-Fixture 'valid'
Assert-Equal '0.2.0' $valid.Version.ToString() 'Genuine signed test manifest'
Assert-Equal 'PreviewGenerator-Setup-0.2.0-x64.exe' $valid.File 'Exact package name'
Assert-Equal $null $valid.Changes 'Older manifests may omit release changes'
$withChanges = Read-Fixture 'validChanges'
Assert-Equal $fixtures.changes.pl $withChanges.Changes.pl 'Signed PL release changes'
Assert-Equal $fixtures.changes.en $withChanges.Changes.en 'Signed EN release changes'
Expect-Failure 'LR_UPDATE_RELEASE_CHANGED' {
    & $module { param($expected, $actual) Assert-PreviewGeneratorApprovedRelease $expected $actual } $valid.Fingerprint $withChanges.Fingerprint
}
Expect-Failure 'LR_UPDATE_FEED_FORMAT' { Read-Fixture 'partialChanges' }
Assert-Equal 'download' (Read-Fixture 'downloadLong').DeliveryMode 'Download-only CMS allows 180 days'
Expect-Failure 'LR_UPDATE_FEED_EXPIRED' { Read-Fixture 'downloadTooLong' }
Expect-Failure 'LR_UPDATE_FEED_EXPIRED' { Read-Fixture 'installTooLong' }
Expect-Failure 'LR_UPDATE_FEED_FORMAT' { Read-Fixture 'invalidDelivery' }
Expect-Failure 'LR_UPDATE_FEED_FORMAT' { Read-Fixture 'multilineChanges' }
Expect-Failure 'LR_UPDATE_FEED_SIGNATURE' { Read-Fixture 'foreign' }
Expect-Failure 'LR_UPDATE_FEED_NAME' { Read-Fixture 'badName' }
Expect-Failure 'LR_UPDATE_FEED_NAME' { Read-Fixture 'mismatchedName' }
Expect-Failure 'LR_UPDATE_FEED_FORMAT' { Read-Fixture 'badPlatform' }
Expect-Failure 'LR_UPDATE_FEED_FORMAT' { Read-Fixture 'oversize' }
Expect-Failure 'LR_UPDATE_FEED_EXPIRED' { Read-Fixture 'expired' }
Expect-Failure 'LR_UPDATE_FEED_SIGNATURE' {
    $modified = [Convert]::FromBase64String($fixtures.valid)
    $content = [Text.Encoding]::UTF8.GetString($modified)
    $index = $content.IndexOf('0.2.0')
    if ($index -lt 0) { throw 'Could not locate CMS content to tamper with.' }
    # Find the byte offset separately to avoid Unicode replacement characters outside the payload.
    for ($offset = 0; $offset -lt $modified.Length - 5; $offset++) {
        if ([Text.Encoding]::ASCII.GetString($modified, $offset, 5) -ceq '0.2.0') { break }
    }
    $modified[$offset + 2] = 0x33
    & $module { param($bytes, $pin) Read-PreviewGeneratorManifest $bytes @($pin) ([DateTimeOffset]::UtcNow) } $modified $fixtures.pin
}

$current = Read-Fixture 'current'
$downgrade = Read-Fixture 'downgrade'
$older = [version]'0.1.0'
Assert-Equal 'UPDATE' (& $module { param($candidate, $installed) Get-PreviewGeneratorUpdateStatus $candidate $installed } $valid $older) 'New version'
Assert-Equal 'CURRENT' (& $module { param($candidate, $installed) Get-PreviewGeneratorUpdateStatus $candidate $installed } $current $older) 'Already current'
Expect-Failure 'LR_UPDATE_DOWNGRADE' {
    & $module { param($candidate, $installed) Get-PreviewGeneratorUpdateStatus $candidate $installed } $downgrade $older
}
Expect-Failure 'LR_UPDATE_DOWNGRADE' {
    $previous = [pscustomobject]@{Version = [version]'0.3.0'; Sha256 = $valid.Sha256}
    & $module { param($candidate, $installed, $previous) Get-PreviewGeneratorUpdateStatus $candidate $installed $previous } $valid $older $previous
}
Expect-Failure 'LR_UPDATE_RELEASE_CHANGED' {
    $previous = [pscustomobject]@{Version = [version]'0.2.0'; Sha256 = ('0' * 64)}
    & $module { param($candidate, $installed, $previous) Get-PreviewGeneratorUpdateStatus $candidate $installed $previous } $valid $older $previous
}
Expect-Failure 'LR_UPDATE_RELEASE_CHANGED' {
    & $module { param($expected, $actual) Assert-PreviewGeneratorApprovedRelease $expected $actual } ('0' * 64) $valid.Fingerprint
}

Expect-Failure 'LR_UPDATE_CONFIG' {
    & $module { ConvertTo-PreviewGeneratorFeedUri 'http://example.invalid/latest.p7m' }
}
Expect-Failure 'LR_UPDATE_CONFIG' {
    & $module { ConvertTo-PreviewGeneratorFeedUri 'https://someone:password@example.invalid/latest.p7m' }
}
Expect-Failure 'LR_UPDATE_CONFIG' {
    & $module { ConvertTo-PreviewGeneratorFeedUri 'https://example.invalid/latest.p7m?key=value' }
}
Expect-Failure 'LR_UPDATE_HTTP' {
    & $module { Assert-PreviewGeneratorResponse 302 0 65536 }
}
Expect-Failure 'LR_UPDATE_DOWNLOAD_SIZE' {
    & $module { Assert-PreviewGeneratorResponse 200 65537 65536 }
}

& $module {
    param($manifest)
    $payload = [IO.MemoryStream]::new([Text.Encoding]::ASCII.GetBytes('12'))
    try { Assert-PreviewGeneratorPackageBytes $payload $manifest } finally { $payload.Dispose() }
} $valid
Expect-Failure 'LR_UPDATE_DOWNLOAD_SIZE' {
    & $module {
        param($manifest)
        $payload = [IO.MemoryStream]::new([Text.Encoding]::ASCII.GetBytes('123'))
        try { Assert-PreviewGeneratorPackageBytes $payload $manifest } finally { $payload.Dispose() }
    } $valid
}
Expect-Failure 'LR_UPDATE_PACKAGE_HASH' {
    & $module {
        param($manifest)
        $payload = [IO.MemoryStream]::new([Text.Encoding]::ASCII.GetBytes('13'))
        try { Assert-PreviewGeneratorPackageBytes $payload $manifest } finally { $payload.Dispose() }
    } $valid
}

$workspace = Join-Path $PSScriptRoot ('.test-' + [Guid]::NewGuid().ToString('N'))
$null = [IO.Directory]::CreateDirectory($workspace)
try {
    $plugin = Join-Path $workspace 'My Lightroom Plug-ins\PreviewGenerator.lrplugin'
    $updateRoot = Join-Path $plugin 'bin\updates'
    $null = [IO.Directory]::CreateDirectory($updateRoot)
    $marker = Join-Path $plugin 'PreviewGenerator.owner'
    [IO.File]::WriteAllText($marker, 'com.previewgenerator.lightroom/1')
    $launchArgs = & $module { param($root) Get-PreviewGeneratorInstallArguments $root } $updateRoot
    Assert-Equal "/D=$plugin" $launchArgs 'NSIS uses the exact loaded plug-in path as the final unquoted switch'
    Expect-Failure 'LR_UPDATE_INSTALL_LOCATION' {
        & $module { param($root) Get-PreviewGeneratorInstallArguments $root } $workspace
    }
    Expect-Failure 'LR_UPDATE_INSTALL_LOCATION' {
        & $module { Get-PreviewGeneratorInstallArguments 'PreviewGenerator.lrplugin\bin\updates' }
    }
    [IO.File]::WriteAllText($marker, 'com.previewgenerator.lightroom/1' + "`n")
    Expect-Failure 'LR_UPDATE_INSTALL_LOCATION' {
        & $module { param($root) Get-PreviewGeneratorInstallArguments $root } $updateRoot
    }
    [IO.File]::Delete($marker)
    Expect-Failure 'LR_UPDATE_INSTALL_LOCATION' {
        & $module { param($root) Get-PreviewGeneratorInstallArguments $root } $updateRoot
    }
    [IO.File]::WriteAllText($marker, 'com.previewgenerator.lightroom/1')
    foreach ($link in @((Join-Path $workspace 'link'), (Join-Path $workspace 'PreviewGenerator.lrplugin'))) {
        $target = if ($link.EndsWith('.lrplugin')) { $plugin } else { Split-Path -Parent $plugin }
        $null = New-Item -ItemType Junction -Path $link -Target $target
        try {
            $redirectedRoot = if ($link.EndsWith('.lrplugin')) {
                Join-Path $link 'bin\updates'
            } else { Join-Path $link 'PreviewGenerator.lrplugin\bin\updates' }
            Expect-Failure 'LR_UPDATE_INSTALL_LOCATION' {
                & $module { param($root) Get-PreviewGeneratorInstallArguments $root } $redirectedRoot
            }
        } finally { [IO.Directory]::Delete($link) }
    }

    & $module {
        param($directory, $root, $candidate, $expected, $verify)
        $observed = @{}
        function Receive-PreviewGeneratorReleaseAsset {
            param($Config, $Asset, $Destination, $Limit, $TimeoutMs)
            $payload = [Text.Encoding]::ASCII.GetBytes('12')
            $Destination.Write($payload, 0, $payload.Length)
        }
        function Assert-PreviewGeneratorInstaller { $observed.verified = $true }
        function Start-Process {
            param($FilePath, $ArgumentList, $WorkingDirectory, $WindowStyle)
            $observed.path = $FilePath
            $observed.arguments = $ArgumentList
            $observed.verifiedBeforeLaunch = $observed.verified
        }
        Start-PreviewGeneratorInstaller $candidate ([pscustomobject]@{InstallerPins = @()}) $directory $root
        & $verify (Join-Path $directory $candidate.File) $observed.path 'Launch the verified staged package'
        & $verify $true $observed.verifiedBeforeLaunch 'Verify the installer before launch'
        & $verify $expected $observed.arguments 'Pass the unquoted NSIS directory override to the installer'
        [IO.File]::Delete($observed.path)
    } $workspace $updateRoot $valid "/D=$plugin" ${function:Assert-Equal}

    $statePath = Join-Path $workspace 'latest.json'
    & $module {
        param($path, $first, $second, $assertEqual)
        Write-PreviewGeneratorUpdateState $path $first
        $previous = Read-PreviewGeneratorUpdateState $path
        & $assertEqual '0.1.0' $previous.Version.ToString() 'Remember the first release'
        Write-PreviewGeneratorUpdateState $path $second
        $previous = Read-PreviewGeneratorUpdateState $path
        & $assertEqual '0.2.0' $previous.Version.ToString() 'Atomically replace the previous state'
        & $assertEqual $second.Sha256 $previous.Sha256 'Preserve the artifact hash'
    } $statePath $current $valid ${function:Assert-Equal}

    Copy-Item -LiteralPath $entry, $modulePath -Destination $workspace
    $testEntry = Join-Path $workspace 'Update.ps1'
    $testConfig = Join-Path $workspace 'Release.json'
    $config = @{
        installedVersion = '0.1.0'
        feedUrl = 'https://updates.example.invalid/latest.p7m'
        manifestSignerSha256 = @($fixtures.pin)
        installerSignerSha256 = @($fixtures.pin)
    }
    [IO.File]::WriteAllText($testConfig, ($config | ConvertTo-Json -Compress), [Text.UTF8Encoding]::new($true))
    Assert-Equal 'LR_UPDATE_APPROVAL_REQUIRED' (Invoke-UpdateCommand 'install' 'en' $testEntry).code 'Approved release required before network I/O'
    foreach ($lang in 'pl', 'en') {
        $rejection = Invoke-UpdateCommand 'install' $lang $testEntry ('1' * 64)
        Assert-Equal 'LR_UPDATE_INSTALL_LOCATION' $rejection.code "Unsafe path stops the worker before downloading ($lang)"
        Assert-Equal $true $rejection.message.Contains($rejection.id) "Installation path error includes incident ID ($lang)"
    }

    $config.githubRepository = 'olywas/lightroom-preview-generator'
    [IO.File]::WriteAllText($testConfig, ($config | ConvertTo-Json -Compress))
    Assert-Equal 'LR_UPDATE_CONFIG' (Invoke-UpdateCommand 'check' 'en' $testEntry).code 'Two configured channels are ambiguous'
    $config.feedUrl = $null
    foreach ($repository in 'https://github.com/olywas/lightroom-preview-generator', 'other-host/olywas/lightroom-preview-generator', 'olywas/..', 'olywas/a --help') {
        $config.githubRepository = $repository
        [IO.File]::WriteAllText($testConfig, ($config | ConvertTo-Json -Compress))
        Assert-Equal 'LR_UPDATE_CONFIG' (Invoke-UpdateCommand 'check' 'en' $testEntry).code 'Reject unsafe GitHub names before contacting the service'
    }
    $config.githubRepository = 'olywas/lightroom-preview-generator'
    $config.Remove('feedUrl')
    [IO.File]::WriteAllText($testConfig, ($config | ConvertTo-Json -Compress))
    $privateConfig = & $module { param($path) Read-PreviewGeneratorConfig $path } $testConfig
    Assert-Equal 'olywas/lightroom-preview-generator' $privateConfig.GitHubRepository 'Select the authenticated GitHub Releases channel'
    Assert-Equal $null $privateConfig.Feed 'No separate public feed is needed'

    $fakeGh = Join-Path $workspace 'Offline GitHub CLI.exe'
    Add-Type -Path (Join-Path $PSScriptRoot 'Fake-GitHubCli.cs') -OutputAssembly $fakeGh -OutputType ConsoleApplication
    $testToken = [Environment]::GetEnvironmentVariable('GH_TOKEN', 'Process')
    try {
        [Environment]::SetEnvironmentVariable('GH_TOKEN', 'offline-test-placeholder', 'Process')
        & $module {
            param($gh, $config, $verify)
            foreach ($asset in 'latest.p7m', 'PreviewGenerator-Setup-0.2.0-x64.exe') {
                $destination = [IO.MemoryStream]::new()
                try {
                    Receive-PreviewGeneratorGitHubAsset $gh $config.GitHubRepository $asset $destination 3 4000
                    & $verify 3 $destination.Length 'GitHub asset length'
                    & $verify 'AP+K' ([Convert]::ToBase64String($destination.ToArray())) 'GitHub CLI binary output is unchanged'
                } finally { $destination.Dispose() }
            }
        } $fakeGh $privateConfig ${function:Assert-Equal}
    } finally { [Environment]::SetEnvironmentVariable('GH_TOKEN', $testToken, 'Process') }
    $githubErrorCases = @(
        @{ Asset = 'latest.p7m'; Limit = 2; Timeout = 4000; Code = 'LR_UPDATE_DOWNLOAD_SIZE' },
        @{ Asset = 'PreviewGenerator-Setup-0.3.0-x64.exe'; Limit = 3; Timeout = 4000; Code = 'LR_UPDATE_GITHUB_RELEASE' },
        @{ Asset = 'PreviewGenerator-Setup-0.4.0-x64.exe'; Limit = 3; Timeout = 500; Code = 'LR_UPDATE_NETWORK' }
    )
    foreach ($case in $githubErrorCases) {
        Expect-Failure $case.Code {
            & $module {
                param($gh, $config, $case)
                Receive-PreviewGeneratorGitHubAsset $gh $config.GitHubRepository $case.Asset ([IO.Stream]::Null) $case.Limit $case.Timeout
            } $fakeGh $privateConfig $case
        }
    }
    $config.installerSignerSha256 = @()
    [IO.File]::WriteAllText($testConfig, ($config | ConvertTo-Json -Compress))
    Assert-Equal 'LR_UPDATE_CONFIG' (Invoke-UpdateCommand 'check' 'en' $testEntry).code 'Reject partial publisher configuration'

    $unsigned = Join-Path $workspace $valid.File
    [IO.File]::WriteAllText($unsigned, '12')
    Expect-Failure 'LR_UPDATE_PACKAGE_SIGNATURE' {
        & $module { param($path, $manifest, $pin) Assert-PreviewGeneratorInstaller $path $manifest @($pin) } $unsigned $valid $fixtures.pin
    }
    $issuer = Join-Path (Split-Path -Parent $PSScriptRoot) 'Publisher/New-ReleaseManifest.ps1'
    $publicCertificate = [Security.Cryptography.X509Certificates.X509Certificate2]::new(
        [Convert]::FromBase64String($fixtures.certificate)
    )
    Expect-Failure 'LR_UPDATE_PACKAGE_SIGNATURE' {
        & $issuer -Version '0.2.0' -InstallerPath $unsigned -InstallerSignerSha256 $fixtures.pin -ManifestCertificate $publicCertificate -OutputDirectory $workspace
    }
    Assert-Equal $false (Test-Path -LiteralPath (Join-Path $workspace 'latest.p7m')) 'No manifest for an unsigned installer'

    $publisher = Join-Path $workspace 'publisher'
    $null = [IO.Directory]::CreateDirectory($publisher)
    $package = Join-Path $publisher 'PreviewGenerator-Setup-0.2.0-x64.exe'
    $installerCode = @'
using System.Reflection;
[assembly: AssemblyProduct("Preview Generator")]
[assembly: AssemblyInformationalVersion("0.2.0")]
[assembly: AssemblyFileVersion("0.2.0.0")]
internal static class OfflineInstaller { public static void Main() {} }
'@
    Add-Type -TypeDefinition $installerCode -OutputAssembly $package -OutputType ConsoleApplication
    $publisherKey = [Security.Cryptography.X509Certificates.X509Certificate2]::new(
        [Convert]::FromBase64String($fixtures.publisherKey), 'offline-fixture',
        [Security.Cryptography.X509Certificates.X509KeyStorageFlags]::UserKeySet
    )
    try {
        Expect-Failure 'LR_UPDATE_PACKAGE_PE' {
            & $issuer -Version '0.2.0' -InstallerPath $unsigned -ManifestCertificate $publisherKey -OutputDirectory $publisher -DownloadOnly
        }
        Expect-Failure 'LR_UPDATE_FEED_EXPIRED' {
            & $issuer -Version '0.2.0' -InstallerPath $package -ManifestCertificate $publisherKey -OutputDirectory $publisher `
                -InstallerSignerSha256 $fixtures.pin -ValidDays 32
        }
        Expect-Failure 'LR_UPDATE_PACKAGE_SIGNATURE' {
            & $issuer -Version '0.2.0' -InstallerPath $package -ManifestCertificate $publisherKey -OutputDirectory $publisher `
                -DownloadOnly -InstallerSignerSha256 $fixtures.pin
        }
        $wrongVersion = Join-Path $publisher 'PreviewGenerator-Setup-0.2.1-x64.exe'
        Copy-Item -LiteralPath $package -Destination $wrongVersion
        Expect-Failure 'LR_UPDATE_PACKAGE_VERSION' {
            & $issuer -Version '0.2.1' -InstallerPath $wrongVersion -ManifestCertificate $publisherKey -OutputDirectory $publisher -DownloadOnly
        }
        $published = & $issuer -Version '0.2.0' -InstallerPath $package -ManifestCertificate $publisherKey -OutputDirectory $publisher -DownloadOnly
    } finally { $publisherKey.Dispose() }
    Assert-Equal 'download' $published.DeliveryMode 'Publisher identifies the download-only manifest'
    Assert-Equal $null $published.InstallerSignerSha256 'Download-only can omit the Authenticode pin'
    Assert-Equal $fixtures.pin $published.ManifestSignerSha256 'Keep the CMS signer pin'

    $downloadConfig = Join-Path $workspace 'DownloadRelease.json'
    $downloadPolicy = @{
        installedVersion = '0.1.1'
        feedUrl = 'https://gist.githubusercontent.com/test-owner/0123456789/raw/latest.p7m'
        deliveryMode = 'download'
        manifestSignerSha256 = @($fixtures.pin)
    }
    [IO.File]::WriteAllText($downloadConfig, ($downloadPolicy | ConvertTo-Json -Compress))
    Assert-Equal 'download' (& $module { param($path) (Read-PreviewGeneratorConfig $path).DeliveryMode } $downloadConfig) 'Explicit download-only policy can omit installer pins'
    $fixtureStore = Join-Path $workspace 'update-store'
    & $module {
        param($settingsPath, $downloadManifest, $installer, $root, $fingerprint, $standardManifest, $verify, $expectFailure)
        $state = @{manifest = $downloadManifest; assetFetches = 0; corrupt = $false}
        function Get-PreviewGeneratorUpdateDirectory {
            param($Path)
            if ([IO.Path]::GetFileName($Path) -eq 'PreviewGeneratorUpdates') { $Path = $root }
            [IO.Directory]::CreateDirectory($Path).FullName
        }
        function Receive-PreviewGeneratorReleaseAsset {
            param($Config, $Asset, $Destination, $Limit, $TimeoutMs)
            if ($Asset -eq 'latest.p7m') { $payload = $state.manifest }
            else {
                $state.assetFetches++
                $payload = [IO.File]::ReadAllBytes($installer)
                if ($state.corrupt) { $payload[0] = 0 }
            }
            $Destination.Write($payload, 0, $payload.Length)
        }
        function Start-Process { throw 'A download-only update must never launch a process.' }
        $check = Invoke-PreviewGeneratorUpdate 'check' '' $settingsPath
        & $verify 'download' $check.deliveryMode 'Offer a download rather than a launch'
        & $expectFailure 'LR_UPDATE_APPROVAL_REQUIRED' { Invoke-PreviewGeneratorUpdate 'install' '' $settingsPath }
        & $expectFailure 'LR_UPDATE_RELEASE_CHANGED' { Invoke-PreviewGeneratorUpdate 'install' ('0' * 64) $settingsPath }
        & $verify 0 $state.assetFetches 'Approval is required before retrieving the EXE'
        $state.corrupt = $true
        & $expectFailure 'LR_UPDATE_PACKAGE_HASH' { Invoke-PreviewGeneratorUpdate 'install' $fingerprint $settingsPath }
        & $verify 0 @(Get-ChildItem -LiteralPath (Join-Path $root 'downloads') -File).Count 'Remove staged files after failure'
        $state.corrupt = $false
        foreach ($attempt in 1, 2) {
            $saved = Invoke-PreviewGeneratorUpdate 'install' $fingerprint $settingsPath
            & $verify 'OK' $saved.status 'Return a successful download status'
            & $verify 'LR_UPDATE_DOWNLOADED' $saved.code 'Report the download instead of the wizard'
            & $verify $true ([IO.Path]::IsPathRooted($saved.output)) 'Return the absolute destination folder'
            $downloaded = Join-Path $saved.output 'PreviewGenerator-Setup-0.2.0-x64.exe'
            & $verify (Get-FileHash $installer).Hash (Get-FileHash $downloaded).Hash 'Keep the exact verified bytes'
            & $verify $true ((Get-Content -LiteralPath $downloaded -Stream Zone.Identifier) -ccontains 'ZoneId=3') 'Keep Mark of the Web on the finished EXE'
        }
        function Set-Content { throw 'Synthetic file system without zone streams.' }
        & $expectFailure 'LR_UPDATE_DOWNLOAD_MARK' { Invoke-PreviewGeneratorUpdate 'install' $fingerprint $settingsPath }
        & $verify 0 @(Get-ChildItem -LiteralPath $saved.output -Filter '*.pending' -File).Count 'Remove temporary files when Windows marking fails'
        & $verify $true ((Get-Content -LiteralPath $downloaded -Stream Zone.Identifier) -ccontains 'ZoneId=3') 'Keep the earlier verified download after a marking failure'
        $state.manifest = $standardManifest
        & $expectFailure 'LR_UPDATE_DELIVERY_MODE' { Invoke-PreviewGeneratorUpdate 'check' '' $settingsPath }
    } $downloadConfig ([IO.File]::ReadAllBytes($published.Manifest)) $package $fixtureStore $published.Release `
        ([Convert]::FromBase64String($fixtures.valid)) ${function:Assert-Equal} ${function:Expect-Failure}

    [IO.File]::WriteAllText($testConfig, ($withChanges.Changes | ConvertTo-Json -Compress))
    $stub = @'
function Invoke-PreviewGeneratorUpdate {
    param($Mode, $Release, $ConfigPath, $ScriptRoot)
    $fixture = [IO.File]::ReadAllText($ConfigPath) | ConvertFrom-Json
    if ($Mode -eq 'install') { return @{ status = 'OK'; code = 'LR_UPDATE_DOWNLOADED'; output = $PSScriptRoot } }
    @{
        status = 'UPDATE'; code = 'LR_UPDATE_AVAILABLE'; release = ('1' * 64); version = '0.2.0'
        changes = $fixture; deliveryMode = $fixture.deliveryMode
    }
}
'@
    [IO.File]::WriteAllText((Join-Path $workspace 'UpdateCore.psm1'), $stub)
    foreach ($lang in 'pl', 'en') {
        $other = if ($lang -eq 'pl') { 'en' } else { 'pl' }
        $notice = Invoke-UpdateCommand 'check' $lang $testEntry
        Assert-Equal 'UPDATE' $notice.status "Localized update state $lang"
        Assert-Equal $true $notice.message.Contains($fixtures.changes.$lang) "Release changes in the message $lang"
        Assert-Equal $false $notice.message.Contains($fixtures.changes.$other) "Only one language in the message $lang"
        Assert-Equal $null $notice.PSObject.Properties['changes'] "The wire protocol still uses message $lang"
    }
    $downloadChanges = [ordered]@{ pl = $fixtures.changes.pl; en = $fixtures.changes.en; deliveryMode = 'download' }
    [IO.File]::WriteAllText($testConfig, ($downloadChanges | ConvertTo-Json -Compress))
    foreach ($lang in 'pl', 'en') {
        $notice = Invoke-UpdateCommand 'check' $lang $testEntry
        $planned = if ($lang -eq 'pl') { 'instalator zostanie pobrany' } else { 'installer will be downloaded' }
        $complete = if ($lang -eq 'pl') { 'Pobrano i sprawdzono instalator' } else { 'installer was downloaded and verified' }
        Assert-Equal $true $notice.message.Contains($planned) "Explain the pending download $lang"
        $saved = Invoke-UpdateCommand 'install' $lang $testEntry ('1' * 64)
        Assert-Equal 'LR_UPDATE_DOWNLOADED' $saved.code "Localized download completion $lang"
        Assert-Equal $workspace $saved.output "The wire protocol returns the installer folder $lang"
        Assert-Equal $true $saved.message.Contains($complete) "Explain how to continue after downloading $lang"
    }
} finally {
    [IO.Directory]::Delete($workspace, $true)
}

'PASS: offline Windows PowerShell update contract and trust boundaries.'
