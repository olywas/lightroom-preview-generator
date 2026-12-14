Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'

$script:ManifestLimit = 64KB
$script:PackageLimit = 160MB
$script:VersionPattern = '(?:0|[1-9][0-9]{0,9})\.(?:0|[1-9][0-9]{0,9})\.(?:0|[1-9][0-9]{0,9})'
$script:Utf8 = New-Object Text.UTF8Encoding($false, $true)

function Get-PreviewGeneratorHash {
    param($InputData)
    $sha = [Security.Cryptography.SHA256]::Create()
    try { [BitConverter]::ToString($sha.ComputeHash($InputData)).Replace('-', '').ToLowerInvariant() }
    finally { $sha.Dispose() }
}

function ConvertTo-PreviewGeneratorVersion {
    param($Value, [string]$ErrorCode)
    if ($Value -isnot [string] -or $Value -cnotmatch "\A${script:VersionPattern}\z") { throw $ErrorCode }
    $parsed = [version]'0.0.0'
    if (![version]::TryParse($Value, [ref]$parsed)) { throw $ErrorCode }
    $parsed
}

function ConvertTo-PreviewGeneratorFeedUri {
    param($Value)
    if ($Value -isnot [string] -or $Value.Length -gt 1024 -or
        $Value -cnotmatch '\Ahttps://[a-zA-Z0-9][a-zA-Z0-9.-]*(?::443)?/(?:[a-zA-Z0-9_-]+/)*latest\.p7m\z') {
        throw 'LR_UPDATE_CONFIG'
    }

    $uri = [Uri]$Value
    if ($uri.HostNameType -ne [UriHostNameType]::Dns -or $uri.IsLoopback) { throw 'LR_UPDATE_CONFIG' }
    $uri
}

function Read-PreviewGeneratorConfig {
    param([string]$Path)
    try {
        if ((Get-Item -LiteralPath $Path).Length -gt 8KB) { throw 'LR_UPDATE_CONFIG' }
        $json = $script:Utf8.GetString([IO.File]::ReadAllBytes($Path))
        $config = $json.TrimStart([char]0xFEFF) | ConvertFrom-Json
        $version = ConvertTo-PreviewGeneratorVersion $config.installedVersion 'LR_UPDATE_CONFIG'
        $feedProperty = $config.PSObject.Properties['feedUrl']
        $repoProperty = $config.PSObject.Properties['githubRepository']
        $modeProperty = $config.PSObject.Properties['deliveryMode']
        $installerProperty = $config.PSObject.Properties['installerSignerSha256']
        $feed = $null
        $repo = $null
        $deliveryMode = 'install'
        $installerPins = $null
        if ($null -ne $feedProperty) { $feed = $feedProperty.Value }
        if ($null -ne $repoProperty) { $repo = $repoProperty.Value }
        if ($null -ne $installerProperty) { $installerPins = $installerProperty.Value }
        if ($null -ne $modeProperty -and $null -ne $modeProperty.Value) {
            if ($modeProperty.Value -isnot [string] -or $modeProperty.Value -cnotin 'install', 'download') {
                throw 'LR_UPDATE_CONFIG'
            }
            $deliveryMode = $modeProperty.Value
        }
        $downloadOnly = $deliveryMode -ceq 'download'
        if ($downloadOnly -and $null -eq $installerPins) { $installerPins = @() }
        if ($config.manifestSignerSha256 -isnot [array] -or $installerPins -isnot [array]) { throw 'LR_UPDATE_CONFIG' }
        if (!$downloadOnly -and $null -eq $feed -and $null -eq $repo -and
            $config.manifestSignerSha256.Count -eq 0 -and $installerPins.Count -eq 0) { return $null }
        if (($null -eq $feed) -eq ($null -eq $repo)) { throw 'LR_UPDATE_CONFIG' }
        if ($downloadOnly -and $null -ne $repo) { throw 'LR_UPDATE_CONFIG' }
        if ($null -ne $repo -and ($repo -isnot [string] -or
            $repo -cnotmatch '\A[A-Za-z0-9](?:[A-Za-z0-9]|-(?=[A-Za-z0-9])){0,38}/(?!(?:\.{1,2})\z)[A-Za-z0-9_.-]{1,100}\z')) {
            throw 'LR_UPDATE_CONFIG'
        }

        if ($config.manifestSignerSha256.Count -lt 1 -or (!$downloadOnly -and $installerPins.Count -lt 1)) {
            throw 'LR_UPDATE_CONFIG'
        }
        foreach ($pins in @($config.manifestSignerSha256, $installerPins)) {
            if ($pins.Count -gt 4) { throw 'LR_UPDATE_CONFIG' }
            foreach ($pin in $pins) {
                if ($pin -isnot [string] -or $pin -cnotmatch '\A[a-f0-9]{64}\z') { throw 'LR_UPDATE_CONFIG' }
            }
        }
        $feedUri = if ($null -ne $feed) { ConvertTo-PreviewGeneratorFeedUri $feed }
        [pscustomobject]@{
            Installed = $version
            Feed = $feedUri
            GitHubRepository = $repo
            GitHubCli = $null
            ManifestPins = $config.manifestSignerSha256
            InstallerPins = $installerPins
            DeliveryMode = $deliveryMode
        }
    } catch { throw 'LR_UPDATE_CONFIG' }
}

function Assert-PreviewGeneratorPlainPath {
    param([string]$Path, [bool]$IsDirectory)
    $item = Get-Item -LiteralPath $Path -Force
    while ($null -ne $item) {
        if (($item -is [IO.DirectoryInfo]) -ne $IsDirectory -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
            throw 'Unexpected file type or reparse point.'
        }
        if ($IsDirectory) { $item = $item.Parent }
        else { $item = $item.Directory; $IsDirectory = $true }
    }
}

function Get-PreviewGeneratorInstallArguments {
    param([string]$ScriptRoot)
    try {
        if ($ScriptRoot -notmatch '\A[A-Za-z]:\\(?:[^<>:"/\\|?*\p{Cc}]+\\)*bin\\updates\z' -or
            $ScriptRoot -ne [IO.Path]::GetFullPath($ScriptRoot) -or $ScriptRoot -match '[. ]\\') {
            throw 'LR_UPDATE_INSTALL_LOCATION'
        }
        $bin = [IO.Path]::GetDirectoryName($ScriptRoot)
        $plugin = [IO.Path]::GetDirectoryName($bin)
        $parent = [IO.Path]::GetDirectoryName($plugin)
        if ([IO.Path]::GetFileName($plugin) -ne 'PreviewGenerator.lrplugin' -or $parent.Length -gt 155) {
            throw 'LR_UPDATE_INSTALL_LOCATION'
        }
        $markerPath = Join-Path $plugin 'PreviewGenerator.owner'
        Assert-PreviewGeneratorPlainPath $ScriptRoot $true
        Assert-PreviewGeneratorPlainPath $markerPath $false
        $marker = [IO.File]::Open($markerPath, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::Read)
        try {
            $owner = 'com.previewgenerator.lightroom/1'
            if ($marker.Length -ne $owner.Length) { throw 'LR_UPDATE_INSTALL_LOCATION' }
            $reader = [IO.StreamReader]::new($marker, [Text.Encoding]::ASCII, $false)
            try {
                if ($reader.ReadToEnd() -cne $owner) { throw 'LR_UPDATE_INSTALL_LOCATION' }
            } finally { $reader.Dispose() }
        } finally { $marker.Dispose() }
        # NSIS consumes the rest of the raw command line after /D=, including spaces.
        "/D=$plugin"
    } catch { throw 'LR_UPDATE_INSTALL_LOCATION' }
}

function Get-PreviewGeneratorGitHubCli {
    try {
        $programFiles = [Environment]::GetFolderPath([Environment+SpecialFolder]::ProgramFiles)
        if ([string]::IsNullOrWhiteSpace($programFiles)) { throw 'LR_UPDATE_GITHUB_CLI' }
        $gh = Join-Path $programFiles 'GitHub CLI\gh.exe'
        Assert-PreviewGeneratorPlainPath $gh $false
        $signature = Get-AuthenticodeSignature -LiteralPath $gh
        if ($signature.Status -ne 'Valid' -or $signature.SignatureType -ne 'Authenticode' -or
            $null -eq $signature.SignerCertificate -or $signature.SignerCertificate.GetNameInfo('SimpleName', $false) -cnotmatch '\AGitHub,? Inc\.?\z') {
            throw 'LR_UPDATE_GITHUB_CLI'
        }
        $gh
    } catch { throw 'LR_UPDATE_GITHUB_CLI' }
}

function Assert-PreviewGeneratorResponse {
    param([int]$Status, [long]$Length, [long]$Limit)
    if ($Status -ne 200) { throw 'LR_UPDATE_HTTP' }
    if ($Length -gt $Limit) { throw 'LR_UPDATE_DOWNLOAD_SIZE' }
}

function Receive-PreviewGeneratorFile {
    param([Uri]$Uri, [IO.Stream]$Destination, [long]$Limit, [int]$TimeoutMs)
    $response = $null
    $stream = $null
    $clock = [Diagnostics.Stopwatch]::StartNew()
    $previousProtocol = [Net.ServicePointManager]::SecurityProtocol
    try {
        [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
        $request = [Net.HttpWebRequest][Net.WebRequest]::Create($Uri)
        $request.Method = 'GET'
        $request.AllowAutoRedirect = $false
        $request.UseDefaultCredentials = $false
        $request.Proxy = $null
        $request.Timeout = [Math]::Min(8000, $TimeoutMs)
        $request.ReadWriteTimeout = 5000
        $request.CachePolicy = [Net.Cache.RequestCachePolicy]::new([Net.Cache.RequestCacheLevel]::NoCacheNoStore)
        $response = [Net.HttpWebResponse]$request.GetResponse()
        Assert-PreviewGeneratorResponse ([int]$response.StatusCode) $response.ContentLength $Limit
        $stream = $response.GetResponseStream()
        $buffer = New-Object byte[] 65536
        $received = 0L
        while ($true) {
            $remainingTime = $TimeoutMs - $clock.ElapsedMilliseconds
            if ($remainingTime -le 0) { throw 'LR_UPDATE_NETWORK' }
            $stream.ReadTimeout = [int][Math]::Min(5000, $remainingTime)
            $read = $stream.Read($buffer, 0, $buffer.Length)
            if ($read -eq 0) { break }
            $received += $read
            if ($received -gt $Limit) { throw 'LR_UPDATE_DOWNLOAD_SIZE' }
            try { $Destination.Write($buffer, 0, $read) } catch { throw 'LR_UPDATE_STORAGE' }
        }
        if ($response.ContentLength -ge 0 -and $received -ne $response.ContentLength) {
            throw 'LR_UPDATE_DOWNLOAD_SIZE'
        }
    } catch [Net.WebException] {
        if ($null -ne $_.Exception.Response) {
            $_.Exception.Response.Dispose()
            throw 'LR_UPDATE_HTTP'
        }
        throw 'LR_UPDATE_NETWORK'
    } catch [IO.IOException] {
        throw 'LR_UPDATE_NETWORK'
    } finally {
        if ($null -ne $stream) { $stream.Dispose() }
        if ($null -ne $response) { $response.Dispose() }
        [Net.ServicePointManager]::SecurityProtocol = $previousProtocol
    }
}

function Receive-PreviewGeneratorGitHubAsset {
    param([string]$Cli, [string]$Repository, [string]$Asset, [IO.Stream]$Destination, [long]$Limit, [int]$TimeoutMs)
    $start = [Diagnostics.ProcessStartInfo]::new()
    $start.FileName = $Cli
    $start.WorkingDirectory = [IO.Path]::GetDirectoryName($Cli)
    # Repository is a validated owner/repo. Asset is a fixed name or the exact signed package name.
    # Omitting a tag selects the latest stable GitHub release. The CLI handles GitHub asset delivery.
    $start.Arguments = "release download --repo github.com/$Repository --pattern $Asset --output -"
    $start.UseShellExecute = $false
    $start.CreateNoWindow = $true
    $start.RedirectStandardOutput = $true
    $start.RedirectStandardError = $true
    $start.RedirectStandardInput = $true
    foreach ($name in 'GH_TOKEN', 'GITHUB_TOKEN', 'GH_ENTERPRISE_TOKEN', 'GITHUB_ENTERPRISE_TOKEN', 'GH_REPO',
        'GH_CONFIG_DIR', 'XDG_CONFIG_HOME', 'GH_FORCE_TTY', 'GH_DEBUG', 'DEBUG', 'GH_PAGER', 'PAGER',
        'HTTP_PROXY', 'HTTPS_PROXY', 'ALL_PROXY', 'GH_REFRESH_LOG_PATH') {
        $start.EnvironmentVariables.Remove($name)
    }
    $start.EnvironmentVariables['GH_HOST'] = 'github.com'
    $start.EnvironmentVariables['GH_PROMPT_DISABLED'] = '1'
    $start.EnvironmentVariables['GH_NO_UPDATE_NOTIFIER'] = '1'
    $start.EnvironmentVariables['GH_TELEMETRY'] = 'false'
    $start.EnvironmentVariables['DO_NOT_TRACK'] = '1'
    $clock = [Diagnostics.Stopwatch]::StartNew()
    try { $process = [Diagnostics.Process]::Start($start) }
    catch { throw 'LR_UPDATE_GITHUB_CLI' }
    try {
        $process.StandardInput.Close()
        $null = $process.StandardError.BaseStream.CopyToAsync([IO.Stream]::Null)
        $stream = $process.StandardOutput.BaseStream
        $buffer = New-Object byte[] 65536
        $received = 0L
        $readTimeout = 8000
        while ($true) {
            $remaining = $TimeoutMs - $clock.ElapsedMilliseconds
            if ($remaining -le 0) { throw 'LR_UPDATE_NETWORK' }
            $readTask = $stream.ReadAsync($buffer, 0, $buffer.Length)
            if (!$readTask.Wait([int][Math]::Min($readTimeout, $remaining))) { throw 'LR_UPDATE_NETWORK' }
            $read = $readTask.Result
            if ($read -eq 0) { break }
            $readTimeout = 5000
            $received += $read
            if ($received -gt $Limit) { throw 'LR_UPDATE_DOWNLOAD_SIZE' }
            try { $Destination.Write($buffer, 0, $read) } catch { throw 'LR_UPDATE_STORAGE' }
        }
        $remaining = $TimeoutMs - $clock.ElapsedMilliseconds
        if ($remaining -le 0 -or !$process.WaitForExit([int]$remaining)) { throw 'LR_UPDATE_NETWORK' }
        if ($process.ExitCode -ne 0) { throw 'LR_UPDATE_GITHUB_RELEASE' }
    } catch [AggregateException] { throw 'LR_UPDATE_NETWORK' }
    catch [IO.IOException] { throw 'LR_UPDATE_NETWORK' }
    finally {
        # The CLI can exit between HasExited and Kill. Keep the original
        # download error if Windows denies termination of the exiting process.
        try { if (!$process.HasExited) { $process.Kill() } }
        catch [InvalidOperationException] {}
        catch [ComponentModel.Win32Exception] {}
        finally { $process.Dispose() }
    }
}

function Receive-PreviewGeneratorReleaseAsset {
    param($Config, [string]$Asset, [IO.Stream]$Destination, [long]$Limit, [int]$TimeoutMs)
    if ($null -ne $Config.GitHubRepository) {
        Receive-PreviewGeneratorGitHubAsset $Config.GitHubCli $Config.GitHubRepository $Asset $Destination $Limit $TimeoutMs
    } else {
        Receive-PreviewGeneratorFile ([Uri]::new($Config.Feed, $Asset)) $Destination $Limit $TimeoutMs
    }
}

function ConvertTo-PreviewGeneratorReleaseChanges {
    param($Changes)
    if ($Changes -isnot [pscustomobject] -or @($Changes.PSObject.Properties).Count -ne 2) {
        throw 'LR_UPDATE_FEED_FORMAT'
    }
    foreach ($lang in 'pl', 'en') {
        $property = $Changes.PSObject.Properties[$lang]
        if ($null -eq $property -or $property.Name -cne $lang -or $property.Value -isnot [string] -or
            [string]::IsNullOrWhiteSpace($property.Value) -or $property.Value.Length -gt 500 -or
            $property.Value -match '[\p{Cc}\p{Cf}\p{Zl}\p{Zp}]') {
            throw 'LR_UPDATE_FEED_FORMAT'
        }
    }
    [pscustomobject]@{ pl = $Changes.pl.Trim(); en = $Changes.en.Trim() }
}

function Read-PreviewGeneratorManifest {
    param([byte[]]$Bytes, [string[]]$Pins, [DateTimeOffset]$Now)
    if ($Bytes.Length -eq 0 -or $Bytes.Length -gt $script:ManifestLimit) { throw 'LR_UPDATE_FEED_FORMAT' }
    try {
        Add-Type -AssemblyName System.Security
        $cms = New-Object Security.Cryptography.Pkcs.SignedCms
        $cms.Decode($Bytes)
        if ($cms.Detached -or $cms.ContentInfo.ContentType.Value -ne '1.2.840.113549.1.7.1' -or
            $cms.SignerInfos.Count -ne 1) { throw 'LR_UPDATE_FEED_SIGNATURE' }
        $signer = $cms.SignerInfos[0]
        if ($signer.DigestAlgorithm.Value -ne '2.16.840.1.101.3.4.2.1' -or $null -eq $signer.Certificate -or
            $Pins -cnotcontains (Get-PreviewGeneratorHash $signer.Certificate.RawData)) { throw 'LR_UPDATE_FEED_SIGNATURE' }
        $cms.CheckSignature($true)
        if ($Now.UtcDateTime -lt $signer.Certificate.NotBefore.ToUniversalTime() -or
            $Now.UtcDateTime -gt $signer.Certificate.NotAfter.ToUniversalTime()) { throw 'LR_UPDATE_FEED_SIGNATURE' }
    } catch { throw 'LR_UPDATE_FEED_SIGNATURE' }

    try {
        $data = $script:Utf8.GetString($cms.ContentInfo.Content) | ConvertFrom-Json
        if ($data.schema -isnot [int] -or $data.schema -ne 1 -or $data.product -cne 'lightroom-preview-generator' -or
            $data.platform -cne 'windows-x64' -or ($data.size -isnot [int] -and $data.size -isnot [long]) -or
            $data.size -le 0 -or $data.size -gt $script:PackageLimit -or $data.sha256 -isnot [string] -or
            $data.sha256 -cnotmatch '\A[a-f0-9]{64}\z') { throw 'LR_UPDATE_FEED_FORMAT' }
        $version = ConvertTo-PreviewGeneratorVersion $data.version 'LR_UPDATE_FEED_FORMAT'
        $format = "yyyy-MM-dd'T'HH:mm:ss'Z'"
        $culture = [Globalization.CultureInfo]::InvariantCulture
        $dateStyle = [Globalization.DateTimeStyles]::AssumeUniversal
        if ($data.issued -isnot [string] -or $data.expires -isnot [string]) { throw 'LR_UPDATE_FEED_FORMAT' }
        $issued = [DateTimeOffset]::ParseExact($data.issued, $format, $culture, $dateStyle)
        $expires = [DateTimeOffset]::ParseExact($data.expires, $format, $culture, $dateStyle)
        $deliveryMode = 'install'
        if ($null -ne $data.PSObject.Properties['deliveryMode']) {
            if ($data.deliveryMode -isnot [string] -or $data.deliveryMode -cnotin 'install', 'download') {
                throw 'LR_UPDATE_FEED_FORMAT'
            }
            $deliveryMode = $data.deliveryMode
        }
        $changes = $null
        if ($null -ne $data.PSObject.Properties['changes']) {
            $changes = ConvertTo-PreviewGeneratorReleaseChanges $data.changes
        }
    } catch { throw 'LR_UPDATE_FEED_FORMAT' }
    if ($data.file -isnot [string] -or $data.file -cne "PreviewGenerator-Setup-$version-x64.exe") {
        throw 'LR_UPDATE_FEED_NAME'
    }
    $maxDays = if ($deliveryMode -ceq 'download') { 180 } else { 31 }
    if ($Now -ge $expires -or $issued -gt $Now.AddMinutes(5) -or $expires -le $issued -or
        $expires -gt $issued.AddDays($maxDays)) { throw 'LR_UPDATE_FEED_EXPIRED' }

    [pscustomobject]@{
        Version = $version
        File = $data.file
        Sha256 = $data.sha256
        Size = $data.size
        Expires = $expires
        DeliveryMode = $deliveryMode
        Changes = $changes
        Fingerprint = Get-PreviewGeneratorHash $cms.ContentInfo.Content
    }
}

function Get-PreviewGeneratorUpdateStatus {
    param($Candidate, [version]$Installed, $Previous)
    if ($Candidate.Version -lt $Installed -or
        ($null -ne $Previous -and $Candidate.Version -lt $Previous.Version)) { throw 'LR_UPDATE_DOWNGRADE' }
    if ($null -ne $Previous -and $Candidate.Version -eq $Previous.Version -and
        $Candidate.Sha256 -cne $Previous.Sha256) { throw 'LR_UPDATE_RELEASE_CHANGED' }
    if ($Candidate.Version -eq $Installed) { return 'CURRENT' }
    'UPDATE'
}

function Assert-PreviewGeneratorApprovedRelease {
    param([string]$Expected, [string]$Fingerprint)
    if ($Expected -cne $Fingerprint) { throw 'LR_UPDATE_RELEASE_CHANGED' }
}

function Get-PreviewGeneratorUpdateDirectory {
    param([string]$Path)
    try {
        $directory = [IO.Directory]::CreateDirectory($Path)
        if ($directory.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw 'LR_UPDATE_STORAGE' }
        $directory.FullName
    } catch { throw 'LR_UPDATE_STORAGE' }
}

function Read-PreviewGeneratorUpdateState {
    param([string]$Path)
    try {
        if (![IO.File]::Exists($Path)) { return $null }
        $file = Get-Item -LiteralPath $Path
        if ($file.Length -gt 2KB -or ($file.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
            throw 'LR_UPDATE_STORAGE'
        }
        $data = $script:Utf8.GetString([IO.File]::ReadAllBytes($Path)) | ConvertFrom-Json
        if ($data.sha256 -isnot [string] -or $data.sha256 -cnotmatch '\A[a-f0-9]{64}\z') {
            throw 'LR_UPDATE_STORAGE'
        }
        [pscustomobject]@{
            Version = ConvertTo-PreviewGeneratorVersion $data.version 'LR_UPDATE_STORAGE'
            Sha256 = $data.sha256
        }
    } catch { throw 'LR_UPDATE_STORAGE' }
}

function Write-PreviewGeneratorUpdateState {
    param([string]$Path, $Candidate)
    $pending = "$Path.$([Guid]::NewGuid().ToString('N')).tmp"
    $created = $false
    try {
        $data = @{version = $Candidate.Version.ToString(); sha256 = $Candidate.Sha256} | ConvertTo-Json -Compress
        $bytes = $script:Utf8.GetBytes($data)
        $file = [IO.File]::Open($pending, [IO.FileMode]::CreateNew, [IO.FileAccess]::Write, [IO.FileShare]::None)
        $created = $true
        try {
            $file.Write($bytes, 0, $bytes.Length)
            $file.Flush($true)
        } finally { $file.Dispose() }
        if ([IO.File]::Exists($Path)) { [IO.File]::Replace($pending, $Path, [NullString]::Value) }
        else { [IO.File]::Move($pending, $Path) }
        $created = $false
    } catch { throw 'LR_UPDATE_STORAGE' }
    finally {
        if ($created) { try { [IO.File]::Delete($pending) } catch [IO.IOException] {} catch [UnauthorizedAccessException] {} }
    }
}

function Assert-PreviewGeneratorPackageBytes {
    param([IO.Stream]$Stream, $Candidate)
    if ($Stream.Length -ne $Candidate.Size) { throw 'LR_UPDATE_DOWNLOAD_SIZE' }
    $Stream.Position = 0
    if ((Get-PreviewGeneratorHash $Stream) -cne $Candidate.Sha256) { throw 'LR_UPDATE_PACKAGE_HASH' }
}

function Assert-PreviewGeneratorInstaller {
    param([string]$Path, $Candidate, [string[]]$Pins)
    try {
        $signature = Get-AuthenticodeSignature -LiteralPath $Path
        if ($signature.Status -ne 'Valid' -or $signature.SignatureType -ne 'Authenticode' -or
            $null -eq $signature.SignerCertificate -or
            $Pins -cnotcontains (Get-PreviewGeneratorHash $signature.SignerCertificate.RawData)) {
            throw 'LR_UPDATE_PACKAGE_SIGNATURE'
        }
    } catch { throw 'LR_UPDATE_PACKAGE_SIGNATURE' }
    Assert-PreviewGeneratorInstallerVersion $Path $Candidate
}

function Assert-PreviewGeneratorInstallerVersion {
    param([string]$Path, $Candidate)
    $version = [Diagnostics.FileVersionInfo]::GetVersionInfo($Path)
    if ($version.ProductName -cne 'Preview Generator' -or $version.ProductVersion -cne $Candidate.Version.ToString() -or
        $version.FileMajorPart -ne $Candidate.Version.Major -or $version.FileMinorPart -ne $Candidate.Version.Minor -or
        $version.FileBuildPart -ne $Candidate.Version.Build -or $version.FilePrivatePart -ne 0) {
        throw 'LR_UPDATE_PACKAGE_VERSION'
    }
}

function Assert-PreviewGeneratorPortableExecutable {
    param([IO.Stream]$Stream)
    $reader = [IO.BinaryReader]::new($Stream, [Text.Encoding]::ASCII, $true)
    try {
        $Stream.Position = 0
        if ($Stream.Length -lt 64 -or $reader.ReadUInt16() -ne 0x5A4D) { throw 'LR_UPDATE_PACKAGE_PE' }
        $Stream.Position = 60
        $offset = $reader.ReadUInt32()
        if ($offset -lt 64 -or $offset -gt $Stream.Length - 26) { throw 'LR_UPDATE_PACKAGE_PE' }
        $Stream.Position = $offset
        if ($reader.ReadUInt32() -ne 0x00004550) { throw 'LR_UPDATE_PACKAGE_PE' }
        $machine = $reader.ReadUInt16()
        $sections = $reader.ReadUInt16()
        $Stream.Position = $offset + 20
        $optionalSize = $reader.ReadUInt16()
        $flags = $reader.ReadUInt16()
        $format = $reader.ReadUInt16()
        $windowsImage = ($machine -eq 0x014C -and $format -eq 0x010B -and $optionalSize -ge 96) -or
            ($machine -eq 0x8664 -and $format -eq 0x020B -and $optionalSize -ge 112)
        if (!$windowsImage -or ($flags -band 0x0002) -eq 0 -or ($flags -band 0x2000) -ne 0 -or
            $sections -eq 0 -or $offset + 24 + $optionalSize + 40 * $sections -gt $Stream.Length) {
            throw 'LR_UPDATE_PACKAGE_PE'
        }
    } finally { $reader.Dispose() }
}

function Save-PreviewGeneratorDownloadedInstaller {
    param($Candidate, $Config, [string]$Directory)
    $path = Join-Path $Directory $Candidate.File
    $pending = Join-Path $Directory ("$([Guid]::NewGuid().ToString('N')).pending")
    $created = $false
    try {
        try {
            Assert-PreviewGeneratorPlainPath $Directory $true
            $destination = [IO.File]::Open($pending, [IO.FileMode]::CreateNew, [IO.FileAccess]::Write, [IO.FileShare]::None)
            $created = $true
        } catch { throw 'LR_UPDATE_STORAGE' }
        try {
            Receive-PreviewGeneratorReleaseAsset $Config $Candidate.File $destination $Candidate.Size 120000
            try { $destination.Flush($true) } catch { throw 'LR_UPDATE_STORAGE' }
        } finally { $destination.Dispose() }

        try { $locked = [IO.File]::Open($pending, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::Read) }
        catch { throw 'LR_UPDATE_STORAGE' }
        try {
            Assert-PreviewGeneratorPackageBytes $locked $Candidate
            Assert-PreviewGeneratorPortableExecutable $locked
            if ($Config.InstallerPins.Count -gt 0) { Assert-PreviewGeneratorInstaller $pending $Candidate $Config.InstallerPins }
            else { Assert-PreviewGeneratorInstallerVersion $pending $Candidate }
            if ([DateTimeOffset]::UtcNow -ge $Candidate.Expires) { throw 'LR_UPDATE_FEED_EXPIRED' }
        } finally { $locked.Dispose() }

        try {
            Set-Content -LiteralPath $pending -Stream Zone.Identifier -Encoding Ascii -Value '[ZoneTransfer]', 'ZoneId=3'
            if ((Get-Content -LiteralPath $pending -Stream Zone.Identifier) -cnotcontains 'ZoneId=3') {
                throw 'LR_UPDATE_DOWNLOAD_MARK'
            }
        } catch { throw 'LR_UPDATE_DOWNLOAD_MARK' }
        try {
            if ([IO.File]::Exists($path)) {
                Assert-PreviewGeneratorPlainPath $path $false
                [IO.File]::Replace($pending, $path, [NullString]::Value)
            } else { [IO.File]::Move($pending, $path) }
            $created = $false
        } catch { throw 'LR_UPDATE_STORAGE' }
        [IO.Path]::GetFullPath($Directory)
    } finally {
        if ($created) { try { [IO.File]::Delete($pending) } catch [IO.IOException] {} catch [UnauthorizedAccessException] {} }
    }
}

function Remove-PreviewGeneratorStagedInstallers {
    param([string]$Directory)
    foreach ($file in Get-ChildItem -LiteralPath $Directory -Filter 'PreviewGenerator-Setup-*-x64.exe' -File) {
        if ($file.Name -cmatch "\APreviewGenerator-Setup-${script:VersionPattern}-x64\.exe\z" -and
            !($file.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
            try { [IO.File]::Delete($file.FullName) } catch [IO.IOException] {} catch [UnauthorizedAccessException] {}
        }
    }
}

function Start-PreviewGeneratorInstaller {
    param($Candidate, $Config, [string]$Directory, [string]$ScriptRoot)
    $path = Join-Path $Directory $Candidate.File
    $created = $false
    $started = $false
    try {
        try {
            $destination = [IO.File]::Open($path, [IO.FileMode]::CreateNew, [IO.FileAccess]::Write, [IO.FileShare]::None)
            $created = $true
        } catch { throw 'LR_UPDATE_STORAGE' }
        try { Receive-PreviewGeneratorReleaseAsset $Config $Candidate.File $destination $Candidate.Size 120000 }
        finally { $destination.Dispose() }

        try { $locked = [IO.File]::Open($path, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::Read) }
        catch { throw 'LR_UPDATE_STORAGE' }
        try {
            Assert-PreviewGeneratorPackageBytes $locked $Candidate
            Assert-PreviewGeneratorInstaller $path $Candidate $Config.InstallerPins
            if ([DateTimeOffset]::UtcNow -ge $Candidate.Expires) { throw 'LR_UPDATE_FEED_EXPIRED' }
            $arguments = Get-PreviewGeneratorInstallArguments $ScriptRoot
            try {
                Start-Process -FilePath $path -ArgumentList $arguments -WorkingDirectory $Directory -WindowStyle Normal
                $started = $true
            } catch { throw 'LR_UPDATE_LAUNCH' }
        } finally { $locked.Dispose() }
    } finally {
        if ($created -and !$started) {
            try { [IO.File]::Delete($path) } catch [IO.IOException] {} catch [UnauthorizedAccessException] {}
        }
    }
}

function Invoke-PreviewGeneratorUpdate {
    param([string]$Mode, [string]$Release, [string]$ConfigPath, [string]$ScriptRoot)
    $config = Read-PreviewGeneratorConfig $ConfigPath
    if ($null -eq $config) { return @{status = 'UNCONFIGURED'; code = 'LR_UPDATE_UNCONFIGURED'} }
    if ($Mode -eq 'install' -and $Release -cnotmatch '\A[a-f0-9]{64}\z') { throw 'LR_UPDATE_APPROVAL_REQUIRED' }
    if (![Environment]::Is64BitProcess) { throw 'LR_UPDATE_PLATFORM' }
    if ($Mode -eq 'install' -and $config.DeliveryMode -ceq 'install') {
        $null = Get-PreviewGeneratorInstallArguments $ScriptRoot
    }
    if ($null -ne $config.GitHubRepository) { $config.GitHubCli = Get-PreviewGeneratorGitHubCli }

    $local = [Environment]::GetFolderPath([Environment+SpecialFolder]::LocalApplicationData)
    if ([string]::IsNullOrWhiteSpace($local)) { throw 'LR_UPDATE_STORAGE' }
    $store = Get-PreviewGeneratorUpdateDirectory (Join-Path $local 'PreviewGeneratorUpdates')
    try {
        $lockPath = Join-Path $store 'update.lock'
        if ([IO.File]::Exists($lockPath) -and
            ([IO.File]::GetAttributes($lockPath) -band [IO.FileAttributes]::ReparsePoint)) { throw 'LR_UPDATE_STORAGE' }
        $lock = [IO.File]::Open($lockPath, [IO.FileMode]::OpenOrCreate, [IO.FileAccess]::ReadWrite, [IO.FileShare]::None)
    } catch [IO.IOException] { throw 'LR_UPDATE_BUSY' }
    catch { throw 'LR_UPDATE_STORAGE' }
    try {
        if ($config.DeliveryMode -ceq 'install') {
            $packageDirectory = Get-PreviewGeneratorUpdateDirectory (Join-Path $store 'installers')
            Remove-PreviewGeneratorStagedInstallers $packageDirectory
        }
        $manifest = New-Object IO.MemoryStream
        try {
            Receive-PreviewGeneratorReleaseAsset $config 'latest.p7m' $manifest $script:ManifestLimit 12000
            $candidate = Read-PreviewGeneratorManifest $manifest.ToArray() $config.ManifestPins ([DateTimeOffset]::UtcNow)
        } finally { $manifest.Dispose() }
        if ($candidate.DeliveryMode -cne $config.DeliveryMode) { throw 'LR_UPDATE_DELIVERY_MODE' }
        $statePath = Join-Path $store 'latest.json'
        $previous = Read-PreviewGeneratorUpdateState $statePath
        $status = Get-PreviewGeneratorUpdateStatus $candidate $config.Installed $previous
        if ($null -eq $previous -or $candidate.Version -gt $previous.Version) {
            Write-PreviewGeneratorUpdateState $statePath $candidate
        }
        if ($Mode -eq 'install') { Assert-PreviewGeneratorApprovedRelease $Release $candidate.Fingerprint }
        if ($status -eq 'CURRENT') { return @{status = 'CURRENT'; code = 'LR_UPDATE_CURRENT'} }
        if ($Mode -eq 'check') {
            return @{
                status = 'UPDATE'
                code = 'LR_UPDATE_AVAILABLE'
                release = $candidate.Fingerprint
                version = $candidate.Version.ToString()
                changes = $candidate.Changes
                deliveryMode = $candidate.DeliveryMode
            }
        }
        if ($config.DeliveryMode -ceq 'download') {
            $downloads = Get-PreviewGeneratorUpdateDirectory (Join-Path $store 'downloads')
            $output = Save-PreviewGeneratorDownloadedInstaller $candidate $config $downloads
            return @{status = 'OK'; code = 'LR_UPDATE_DOWNLOADED'; output = $output}
        }
        Start-PreviewGeneratorInstaller $candidate $config $packageDirectory $ScriptRoot
        @{status = 'OK'; code = 'LR_UPDATE_INSTALLER_STARTED'}
    } finally { $lock.Dispose() }
}

Export-ModuleMember -Function Invoke-PreviewGeneratorUpdate
