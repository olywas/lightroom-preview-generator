param(
    [string]$Mode,
    [string]$Lang = 'pl',
    [string]$Release
)

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
[Console]::OutputEncoding = New-Object Text.UTF8Encoding($false)

$messages = @{
    pl = @{
        LR_UPDATE_UNCONFIGURED = 'Kanał aktualizacji nie jest skonfigurowany. Obecna wersja działa lokalnie.'
        LR_UPDATE_CURRENT = 'Masz aktualną wersję wtyczki Preview Generator do Lightrooma.'
        LR_UPDATE_AVAILABLE = 'Dostępna jest wersja {0}.'
        LR_UPDATE_NEXT = 'Po potwierdzeniu otworzy się kreator. Zamknij Lightroom Classic przed kontynuowaniem w kreatorze.'
        LR_UPDATE_NEXT_DOWNLOAD = 'Po potwierdzeniu instalator zostanie pobrany. Zamknij Lightroom Classic przed jego ręcznym uruchomieniem.'
        LR_UPDATE_DOWNLOADED = 'Pobrano i sprawdzono instalator. Zamknij Lightroom Classic, otwórz folder pobrania i uruchom instalator.'
        LR_UPDATE_INSTALLER_STARTED = 'Kreator aktualizacji jest otwarty. Zakończ generowanie, zamknij Lightroom Classic i kontynuuj w kreatorze.'
        LR_UPDATE_ARGUMENTS = 'Polecenie aktualizacji jest nieprawidłowe. Otwórz aktualizacje ponownie w Lightroom Classic.'
        LR_UPDATE_CONFIG = 'Konfiguracja aktualizacji jest niekompletna lub uszkodzona. Poproś wydawcę o sprawdzony instalator.'
        LR_UPDATE_PLATFORM = 'Aktualizacja wymaga 64-bitowego Windows PowerShell. Poproś wydawcę o sprawdzony instalator.'
        LR_UPDATE_APPROVAL_REQUIRED = 'Brakuje potwierdzenia wersji. Sprawdź aktualizacje ponownie w Lightroom Classic.'
        LR_UPDATE_NETWORK = 'Nie udało się połączyć z kanałem aktualizacji lub zakończyć pobierania w terminie. Sprawdź połączenie i spróbuj ponownie.'
        LR_UPDATE_HTTP = 'Kanał nie udostępnił pliku pod zaufanym adresem. Spróbuj ponownie później.'
        LR_UPDATE_GITHUB_CLI = 'Nie udało się uruchomić zaufanego GitHub CLI. Zainstaluj oficjalną wersję w Program Files i spróbuj ponownie.'
        LR_UPDATE_GITHUB_RELEASE = 'GitHub CLI nie pobrał pliku wydania. Sprawdź połączenie, zaloguj się przez gh auth login --hostname github.com i potwierdź dostęp do repozytorium.'
        LR_UPDATE_DOWNLOAD_SIZE = 'Rozmiar pobranego pliku przekracza limit lub różni się od oczekiwanego. Spróbuj ponownie później.'
        LR_UPDATE_FEED_FORMAT = 'Wykaz aktualizacji ma nieprawidłową zawartość. Skontaktuj się z wydawcą.'
        LR_UPDATE_FEED_SIGNATURE = 'Nie potwierdzono podpisu wykazu aktualizacji. Skontaktuj się z wydawcą.'
        LR_UPDATE_FEED_NAME = 'Nazwa pliku instalatora różni się od oczekiwanej. Skontaktuj się z wydawcą.'
        LR_UPDATE_FEED_EXPIRED = 'Wykaz aktualizacji jest poza okresem ważności. Sprawdź zegar systemowy i spróbuj ponownie później.'
        LR_UPDATE_DELIVERY_MODE = 'Sposób dostarczenia wydania różni się od konfiguracji wtyczki. Skontaktuj się z wydawcą.'
        LR_UPDATE_DOWNGRADE = 'Kanał zwrócił starszą wersję. Skontaktuj się z wydawcą.'
        LR_UPDATE_RELEASE_CHANGED = 'Wydanie zmieniło się od poprzedniego sprawdzenia. Sprawdź aktualizacje ponownie.'
        LR_UPDATE_STORAGE = 'Nie udało się zapisać lub odczytać lokalnych plików aktualizacji. Sprawdź wolne miejsce i dostęp do profilu Windows, potem spróbuj ponownie.'
        LR_UPDATE_BUSY = 'Inna aktualizacja korzysta z lokalnych plików. Zakończ ją lub spróbuj ponownie później.'
        LR_UPDATE_PACKAGE_HASH = 'Pobrany instalator różni się od podpisanego wykazu. Skontaktuj się z wydawcą.'
        LR_UPDATE_PACKAGE_PE = 'Pobrany plik nie jest prawidłowym instalatorem Windows. Skontaktuj się z wydawcą.'
        LR_UPDATE_DOWNLOAD_MARK = 'Nie udało się dodać oznaczenia pliku z internetu. Zapis instalatora wymaga folderu obsługującego to oznaczenie.'
        LR_UPDATE_PACKAGE_SIGNATURE = 'Windows nie potwierdził podpisu oczekiwanego wydawcy instalatora. Skontaktuj się z wydawcą.'
        LR_UPDATE_PACKAGE_VERSION = 'Metadane instalatora różnią się od podpisanego wydania. Skontaktuj się z wydawcą.'
        LR_UPDATE_INSTALL_LOCATION = 'Nie udało się potwierdzić folderu aktywnej wtyczki. Sprawdź jej położenie w Menedżerze wtyczek albo poproś wydawcę o sprawdzony instalator.'
        LR_UPDATE_LAUNCH = 'Nie udało się otworzyć kreatora aktualizacji. Spróbuj ponownie w Lightroom Classic.'
        LR_UPDATE_INTERNAL = 'Nie udało się wykonać aktualizacji z powodu błędu modułu. Spróbuj ponownie lub podaj kod wydawcy.'
    }
    en = @{
        LR_UPDATE_UNCONFIGURED = 'The update channel is not configured. The current version works locally.'
        LR_UPDATE_CURRENT = 'The Preview Generator plug-in is up to date.'
        LR_UPDATE_AVAILABLE = 'Version {0} is available.'
        LR_UPDATE_NEXT = 'The setup wizard will open after confirmation. Close Lightroom Classic before continuing in the wizard.'
        LR_UPDATE_NEXT_DOWNLOAD = 'The installer will be downloaded after confirmation. Close Lightroom Classic before starting it manually.'
        LR_UPDATE_DOWNLOADED = 'The installer was downloaded and verified. Close Lightroom Classic, open the download folder, and run the installer.'
        LR_UPDATE_INSTALLER_STARTED = 'The update wizard is open. Finish generating previews, close Lightroom Classic, and continue in the wizard.'
        LR_UPDATE_ARGUMENTS = 'The update command is invalid. Open updates again from Lightroom Classic.'
        LR_UPDATE_CONFIG = 'The update configuration is incomplete or damaged. Ask the publisher for a verified installer.'
        LR_UPDATE_PLATFORM = 'Updating requires 64-bit Windows PowerShell. Ask the publisher for a verified installer.'
        LR_UPDATE_APPROVAL_REQUIRED = 'No update version was confirmed. Check for updates again in Lightroom Classic.'
        LR_UPDATE_NETWORK = 'The update channel did not respond or the download timed out. Check your connection and try again.'
        LR_UPDATE_HTTP = 'The channel did not serve the file at the trusted address. Try again later.'
        LR_UPDATE_GITHUB_CLI = 'The trusted GitHub CLI could not start. Install the official version in Program Files and try again.'
        LR_UPDATE_GITHUB_RELEASE = 'GitHub CLI could not download the release asset. Check your connection, sign in with gh auth login --hostname github.com, and confirm repository access.'
        LR_UPDATE_DOWNLOAD_SIZE = 'The downloaded file exceeds its limit or has the wrong size. Try again later.'
        LR_UPDATE_FEED_FORMAT = 'The update manifest contains invalid data. Contact the publisher.'
        LR_UPDATE_FEED_SIGNATURE = 'The update manifest signature could not be verified. Contact the publisher.'
        LR_UPDATE_FEED_NAME = 'The installer file name differs from the expected name. Contact the publisher.'
        LR_UPDATE_FEED_EXPIRED = 'The update manifest is outside its validity period. Check your system clock and try again later.'
        LR_UPDATE_DELIVERY_MODE = 'The release delivery method differs from the plug-in configuration. Contact the publisher.'
        LR_UPDATE_DOWNGRADE = 'The channel returned an older version. Contact the publisher.'
        LR_UPDATE_RELEASE_CHANGED = 'The release changed since the previous check. Check for updates again.'
        LR_UPDATE_STORAGE = 'Local update files could not be read or written. Check disk space and access to your Windows profile, then try again.'
        LR_UPDATE_BUSY = 'Another update is using the local update files. Finish it or try again later.'
        LR_UPDATE_PACKAGE_HASH = 'The downloaded installer differs from the signed manifest. Contact the publisher.'
        LR_UPDATE_PACKAGE_PE = 'The downloaded file is not a valid Windows installer. Contact the publisher.'
        LR_UPDATE_DOWNLOAD_MARK = 'The installer could not be marked as a file from the Internet. Saving requires a folder that supports this mark.'
        LR_UPDATE_PACKAGE_SIGNATURE = 'Windows could not verify the expected publisher signature on the installer. Contact the publisher.'
        LR_UPDATE_PACKAGE_VERSION = 'The installer metadata differs from the signed release. Contact the publisher.'
        LR_UPDATE_INSTALL_LOCATION = 'The active plug-in folder could not be verified. Check its location in the Plug-in Manager or ask the publisher for a verified installer.'
        LR_UPDATE_LAUNCH = 'The update wizard could not be opened. Try again in Lightroom Classic.'
        LR_UPDATE_INTERNAL = 'A module error prevented the update. Try again or share the code with the publisher.'
    }
}

$language = if ($Lang -eq 'en') { 'en' } else { 'pl' }
$locale = $messages[$language]
try {
    if ($Mode -notin 'check', 'install' -or $Lang -notin 'pl', 'en') { throw 'LR_UPDATE_ARGUMENTS' }
    Import-Module (Join-Path $PSScriptRoot 'UpdateCore.psm1') -DisableNameChecking
    $result = Invoke-PreviewGeneratorUpdate -Mode $Mode -Release $Release -ConfigPath (Join-Path $PSScriptRoot 'Release.json') -ScriptRoot $PSScriptRoot
    $result.message = $locale[$result.code]
    if ($result.status -eq 'UPDATE') {
        $message = @($result.message -f $result.version)
        if ($null -ne $result.changes) { $message += $result.changes.$language }
        $next = if ($result.deliveryMode -ceq 'download') { $locale.LR_UPDATE_NEXT_DOWNLOAD } else { $locale.LR_UPDATE_NEXT }
        $result.message = ($message + $next) -join ' '
        $result.Remove('changes')
        $result.Remove('deliveryMode')
    }
} catch {
    $code = $_.Exception.Message
    if (!$locale.ContainsKey($code)) { $code = 'LR_UPDATE_INTERNAL' }
    $incident = [Guid]::NewGuid().ToString('N')
    $result = @{
        status = 'ERROR'
        code = $code
        message = '{0} [{1} / {2}]' -f $locale[$code], $code, $incident
        id = $incident
    }
}

[Console]::Out.WriteLine(($result | ConvertTo-Json -Compress))
