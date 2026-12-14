param([Parameter(Mandatory = $true)][string]$Executable)

$ErrorActionPreference = 'Stop'
$executablePath = [IO.Path]::GetFullPath($Executable)
$utf8 = New-Object Text.UTF8Encoding($false, $true)

function Invoke-UpdateCommand([string]$Arguments) {
    $start = New-Object Diagnostics.ProcessStartInfo
    $start.FileName = $executablePath
    $start.Arguments = $Arguments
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
        if ($process.ExitCode -ne 0 -or $stderr -or $stdout -cnotmatch '\A[^\r\n]+\r?\n\z') {
            throw "Unexpected process protocol for $Arguments."
        }
        $stdout | ConvertFrom-Json
    } finally { $process.Dispose() }
}

$pl = Invoke-UpdateCommand '-Mode check -Lang pl'
if ($pl.status -cne 'UNCONFIGURED' -or $pl.code -cne 'LR_UPDATE_UNCONFIGURED' -or
    $pl.message -cnotmatch '[\p{IsLatin-1Supplement}\p{IsLatinExtended-A}]') {
    throw 'The offline template must return a Polish, UTF-8 UNCONFIGURED notice.'
}
$en = Invoke-UpdateCommand '-Mode invalid -Lang en'
if ($en.status -cne 'ERROR' -or $en.code -cne 'LR_UPDATE_ARGUMENTS' -or
    $en.id -cnotmatch '\A[a-f0-9]{32}\z' -or !$en.message.StartsWith('The update command is invalid.') -or
    !$en.message.EndsWith("[$($en.code) / $($en.id)]")) {
    throw 'Invalid arguments must produce a localized error and a matching incident ID.'
}
Write-Output 'Native updater CLI tests passed.'
