[CmdletBinding()]
param(
    [Parameter(Mandatory)]
    [string]$Destination,
    [string]$CacheDirectory,
    [string]$MsvcRedistDirectory
)

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
$version = '0.22.3'
$archiveRoot = "LibRaw-$version"
$sourceArchiveName = "$archiveRoot.zip"
$windowsArchiveName = "$archiveRoot-Win64.zip"
$sourceSha = '114CA5CF9F774114CB99CE7ACBB521AF5F6895E76372098EA4BEF5741BD089AC'
$windowsSha = '4E2213A0B10E32199A30B9114A61376CDB40F94DF861262B4A6DCA659701276B'
$dllSha = '2C4DF36D9011267FD3FFD5C23E80D69D5F42C3D503F03AC02448F5C8A7FE0FA2'
$crtFiles = @('msvcp140.dll', 'vcruntime140.dll', 'vcruntime140_1.dll')

if (-not $CacheDirectory) {
    $CacheDirectory = Join-Path (Resolve-Path (Join-Path $PSScriptRoot '../../..')).Path 'work/kadrproof-codec-1209'
}

function Get-VerifiedArchive([string]$Name, [string]$Hash) {
    $archive = Join-Path $CacheDirectory $Name
    if ((Test-Path -LiteralPath $archive -PathType Leaf) -and
        (Get-FileHash -LiteralPath $archive -Algorithm SHA256).Hash -eq $Hash) {
        return $archive
    }

    $download = "$archive.download-$([Guid]::NewGuid().ToString('N'))"
    try {
        Invoke-WebRequest -UseBasicParsing -Uri "https://www.libraw.org/data/$Name" -OutFile $download
        if ((Get-FileHash -LiteralPath $download -Algorithm SHA256).Hash -ne $Hash) {
            throw "Nieprawidłowa suma SHA-256 archiwum LibRaw $Name."
        }
        Move-Item -LiteralPath $download -Destination $archive -Force
    } finally {
        if (Test-Path -LiteralPath $download) {
            Remove-Item -LiteralPath $download -Force
        }
    }
    return $archive
}

function Assert-X64Dll([string]$DllPath) {
    $stream = [IO.File]::OpenRead((Resolve-Path -LiteralPath $DllPath).Path)
    try {
        $pe = [IO.BinaryReader]::new($stream)
        if ($pe.ReadUInt16() -ne 0x5A4D) {
            throw "Nieprawidłowy nagłówek DLL: $DllPath."
        }
        $stream.Position = 0x3C
        $stream.Position = $pe.ReadUInt32()
        if ($pe.ReadUInt32() -ne 0x4550 -or $pe.ReadUInt16() -ne 0x8664) {
            throw "Biblioteka $DllPath nie ma architektury x64."
        }
    } finally {
        $stream.Dispose()
    }
}

if (-not $MsvcRedistDirectory) {
    $redistRoots = @()
    if ($env:VCToolsRedistDir) {
        $redistRoots += $env:VCToolsRedistDir
    }
    $vswhere = Join-Path ${env:ProgramFiles(x86)} 'Microsoft Visual Studio/Installer/vswhere.exe'
    if (Test-Path -LiteralPath $vswhere -PathType Leaf) {
        foreach ($installation in (& $vswhere -all -prerelease -products '*' -property installationPath)) {
            $redistRoot = Join-Path $installation 'VC/Redist/MSVC'
            $redistRoots += Get-ChildItem -LiteralPath $redistRoot -Directory -ErrorAction SilentlyContinue |
                Where-Object Name -Match '^\d+(\.\d+)+$' |
                Sort-Object { [version]$_.Name } -Descending |
                ForEach-Object FullName
        }
    }
    $MsvcRedistDirectory = $redistRoots |
        ForEach-Object { Join-Path $_ 'x64/Microsoft.VC143.CRT' } |
        Where-Object { Test-Path -LiteralPath (Join-Path $_ 'msvcp140.dll') -PathType Leaf } |
        Select-Object -First 1
}
if (-not $MsvcRedistDirectory) {
    throw 'Nie znaleziono plików x64 Microsoft.VC143.CRT w Visual Studio. Wskaż katalog w -MsvcRedistDirectory.'
}
foreach ($crt in $crtFiles) {
    $p = Join-Path $MsvcRedistDirectory $crt
    if (-not (Test-Path -LiteralPath $p -PathType Leaf)) {
        throw "Brakuje pliku Microsoft Visual C++ Redistributable $crt."
    }
    $signature = Get-AuthenticodeSignature -LiteralPath $p
    if ($signature.Status -ne 'Valid' -or
        $signature.SignerCertificate.Subject -notmatch '(?:^|,\s*)O=Microsoft Corporation(?:,|$)') {
        throw "Plik Microsoft Visual C++ Redistributable $crt ma nieprawidłowy podpis cyfrowy."
    }
    Assert-X64Dll $p
}

New-Item -ItemType Directory -Force -Path $CacheDirectory | Out-Null
$windowsArchive = Get-VerifiedArchive $windowsArchiveName $windowsSha
$sourceArchive = Get-VerifiedArchive $sourceArchiveName $sourceSha
$licenseDirectory = Join-Path $Destination 'licencje'
New-Item -ItemType Directory -Force -Path $Destination, $licenseDirectory | Out-Null
$Destination = (Resolve-Path -LiteralPath $Destination).Path
$licenseDirectory = Join-Path $Destination 'licencje'

Add-Type -AssemblyName System.IO.Compression.FileSystem
$zip = [IO.Compression.ZipFile]::OpenRead((Resolve-Path -LiteralPath $windowsArchive).Path)
try {
    $entries = @{
        'bin/libraw.dll' = Join-Path $Destination 'libraw.dll'
        'LICENSE.CDDL' = Join-Path $licenseDirectory 'LibRaw-LICENSE.CDDL.txt'
        'COPYRIGHT' = Join-Path $licenseDirectory 'LibRaw-COPYRIGHT.txt'
    }
    foreach ($file in $entries.Keys) {
        $item = $zip.GetEntry("$archiveRoot/$file")
        if ($null -eq $item) {
            throw "W oficjalnym archiwum LibRaw brakuje pliku $file."
        }
        [IO.Compression.ZipFileExtensions]::ExtractToFile($item, $entries[$file], $true)
    }
} finally {
    $zip.Dispose()
}
if ((Get-FileHash -LiteralPath (Join-Path $Destination 'libraw.dll') -Algorithm SHA256).Hash -ne $dllSha) {
    throw 'Nieprawidłowa suma SHA-256 libraw.dll po rozpakowaniu.'
}
Assert-X64Dll (Join-Path $Destination 'libraw.dll')

foreach ($crt in $crtFiles) {
    Copy-Item -LiteralPath (Join-Path $MsvcRedistDirectory $crt) -Destination (Join-Path $Destination $crt) -Force
}
Copy-Item -LiteralPath $sourceArchive -Destination (Join-Path $licenseDirectory $sourceArchiveName) -Force
Copy-Item -LiteralPath (Join-Path $PSScriptRoot '../licencje/Kodek.txt') -Destination $licenseDirectory -Force
Get-ChildItem -LiteralPath $Destination -Recurse -File |
    Select-Object FullName, Length
