# Aktualizacje wtyczki Preview Generator do Lightroom Classic

[English](README.en.md)

## Publiczne wydanie od 0.1.2

W trybie `deliveryMode=download` z pustą listą `installerSignerSha256` skrypt budowania umieszcza w `bin/updates` pliki `Release.json` i `PreviewGeneratorUpdate.exe`. [Klient dla Windows](Native/PreviewGeneratorUpdate.cs) działa w .NET Framework 4.8 x64. Sprawdza podpis manifestu oraz zgodność instalatora i pobiera go po potwierdzeniu. Użytkownik zamyka Lightroom Classic i sam uruchamia pobrany plik. Do sprawdzania i pobierania nie potrzeba PowerShella.

## Alternatywny wariant skryptowy

Instalator dostarcza trzy pliki z [Client](Client) w katalogu `bin/updates`. Przy pustym kanale i pustych listach odcisków certyfikatów w `Release.json` obie akcje zwracają `UNCONFIGURED` bez połączenia i bez tworzenia katalogu aktualizacji.

## Wywołanie z workera

Uruchamiaj systemowy Windows PowerShell 5.1 x64 z pełną ścieżką i przekaż pełną ścieżkę do zainstalowanego skryptu. Uwzględnij politykę wykonywania skryptów urządzenia.

```powershell
& "$env:WINDIR/System32/WindowsPowerShell/v1.0/powershell.exe" -NoLogo -NoProfile -NonInteractive -File "$updateScript" -Mode check -Lang pl
& "$env:WINDIR/System32/WindowsPowerShell/v1.0/powershell.exe" -NoLogo -NoProfile -NonInteractive -File "$updateScript" -Mode install -Lang pl -Release "$approvedRelease"
```

- `check` zwraca `UPDATE`, `CURRENT`, `UNCONFIGURED` lub `ERROR`. Przy `UPDATE` zapamiętaj `release` z tej odpowiedzi. Pole `version` zawiera numer z podpisanego wykazu, a `message` zawiera opis zmian w wybranym języku, jeśli wydawca go dołączył.
- Po jawnym potwierdzeniu przez użytkownika wywołaj `install -Release`, przekazując zapamiętany 64-znakowy odcisk. Klient pobiera i weryfikuje manifest od nowa i odrzuca jego zmianę. Przy zmianie poproś o ponowne sprawdzenie.
- Zawsze odczytuj `status`, `code` i `message` z jednego wiersza JSON w UTF-8. Błędy wewnątrz modułu zwracają `ERROR` i `id`; komunikat zawiera też kod i ID do skopiowania. Worker odpowiada za błędy uruchomienia PowerShella i przekroczenia limitu całej operacji.
- `OK` z kodem `LR_UPDATE_INSTALLER_STARTED` potwierdza otwarcie kreatora. `OK` z kodem `LR_UPDATE_DOWNLOADED` potwierdza zapis sprawdzonego pliku i zwraca bezwzględną ścieżkę folderu w `output`. Po pobraniu użytkownik zamyka Lightroom Classic i sam uruchamia instalator z tego folderu. `install` może też zwrócić `CURRENT` lub `UNCONFIGURED`, jeśli w międzyczasie zainstalowano to samo wydanie lub wyłączono kanał.
- Połączenie i odczyt wykazu mają budżet 12 s. Pobranie instalatora ma budżet 120 s. Po nawiązaniu połączenia w kanale HTTPS lub po odebraniu pierwszych bajtów w kanale GitHub limit pojedynczego odczytu wynosi 5 s. Uwzględnij także czas uruchamiania PowerShella, weryfikacji Windows i otwarcia kreatora.
- Przy automatycznym otwarciu kreatora klient sprawdza istniejący folder aktywnego `PreviewGenerator.lrplugin`, dokładną zawartość `PreviewGenerator.owner` i drogę do katalogu, w tym brak junctionów i dowiązań symbolicznych. Przekazuje ścieżkę bez cudzysłowów w ostatnim argumencie `/D=`, również przy spacjach. Błąd weryfikacji kończy instalację kodem `LR_UPDATE_INSTALL_LOCATION`. [Składnia NSIS](https://nsis.sourceforge.io/Docs/Chapter3.html#3.2.1).

## Przygotowanie podpisanego wydania

1. W kopii `Client/Release.json` przeznaczonej dla wydania wpisz `installedVersion` zgodny z wersją instalatora. Wybierz stały `feedUrl` HTTPS kończący się `/latest.p7m` albo `githubRepository` w formacie `właściciel/repozytorium`, np. `olywas/lightroom-preview-generator`. Drugie pole pomiń lub ustaw na `null`. W listach `manifestSignerSha256` i `installerSignerSha256` wpisz po jednym do czterech zatwierdzonych odcisków SHA-256 certyfikatów DER w małych znakach szesnastkowych. Dla kompilacji offline oba pola kanału pomiń lub ustaw na `null`, a obie listy pozostaw puste.
2. Przygotuj zasób wersji NSIS. Nazwa pliku dla wersji 0.1.1 to `PreviewGenerator-Setup-0.1.1-x64.exe`. Wymagane są `ProductName = Preview Generator`, tekstowy `ProductVersion = 0.1.1` i stały numer pliku `0.1.1.0`. Zmieniony instalator dostaje kolejny numer wersji.
3. Podpisz gotowy EXE ważnym certyfikatem podpisywania kodu. Użyj SHA-256 i kwalifikowanego dla tego certyfikatu serwera znacznika czasu. Zweryfikuj podpis poleceniem `signtool verify /pa /v <instalator.exe>`. Podpis jest osadzony w EXE. [Microsoft SignTool](https://learn.microsoft.com/en-us/windows/win32/seccrypto/signtool).
4. W Windows PowerShell 5.1 wywołaj generator poniżej. Zaufany certyfikat manifestu ma klucz prywatny dostępny dla wydawcy. Generator sprawdza podpis i metadane EXE, liczy rozmiar i skrót ze sprawdzonego pliku, podpisuje wykaz za pomocą CMS SHA-256 i sam weryfikuje jego bajty. Zapisuje nowe `latest.p7m` w istniejącym katalogu. Zwrócone odciski można porównać z konfiguracją wydania. Aby dodać podpisany opis zmian, podaj `-ChangesPl` i `-ChangesEn` razem. Każda wersja językowa mieści do 500 znaków w jednym wierszu.
5. Na kanale HTTPS opublikuj EXE, potem podmień `latest.p7m` w tym samym katalogu. Dla GitHub Releases dodaj oba pliki do jednego wydania i opublikuj je jako najnowsze wydanie stabilne. Utrzymuj dostępność właściwego wykazu w okresie ważności. Odnowienie wykazu może wskazać identyczne bajty EXE pod tym samym numerem.
6. Przed włączeniem kanału sprawdź na czystym Windows aktualizację z wcześniejszej wersji, potwierdzenie, zamknięcie Lightroom Classic i ponowne uruchomienie wtyczki. Przy rotacji z wyprzedzeniem dostarcz klienta z odciskami obecnych i nowych certyfikatów.

```powershell
$manifestCert = Get-Item "Cert:\CurrentUser\My\$manifestThumbprint"
$installerCert = Get-Item "Cert:\CurrentUser\My\$installerThumbprint"
$sha = [Security.Cryptography.SHA256]::Create()
try {
    $installerPin = [BitConverter]::ToString($sha.ComputeHash($installerCert.RawData)).Replace('-', '').ToLowerInvariant()
} finally {
    $sha.Dispose()
}

.\Publisher\New-ReleaseManifest.ps1 -Version '0.1.1' `
    -InstallerPath $signedInstaller -InstallerSignerSha256 $installerPin `
    -ManifestCertificate $manifestCert -OutputDirectory $releaseDirectory -ValidDays 7
```

## Kanał HTTPS z ręcznym uruchomieniem

W wydawniczej kopii `Release.json` ustaw `deliveryMode` na `download`, `feedUrl` na bezpośredni adres HTTPS kończący się `/latest.p7m`, a `manifestSignerSha256` na odcisk zaufanego certyfikatu CMS. Pole `installerSignerSha256` może być puste lub pominięte. Jeśli wpiszesz odciski Authenticode, klient wymaga także prawidłowego podpisu EXE. Adres kanału Windows pobiera bez logowania. Niepubliczny Gist może udostępnić pliki każdemu, kto zna odnośnik, więc umieszczaj w nim wyłącznie artefakty dystrybucyjne. [Udostępnianie Gist](https://docs.github.com/en/get-started/writing-on-github/editing-and-sharing-content-with-gists/creating-gists).

Wydawca podpisuje CMS z osobną polityką `deliveryMode: download`. Użyj `-DownloadOnly`, a w `-ValidDays` ustaw do 180 dni w granicach ważności certyfikatu. Generator sprawdza format PE, produkt, wersję, rozmiar i skrót. Udostępnij dokładne bajty obu plików pod stabilnymi adresami w tym samym katalogu. Kanał HTTPS pobiera bez przekierowań.

```powershell
.\Publisher\New-ReleaseManifest.ps1 -Version '0.1.1' `
    -InstallerPath $installer -ManifestCertificate $manifestCert `
    -OutputDirectory $releaseDirectory -DownloadOnly -ValidDays 180
```

Po potwierdzeniu klient ponownie sprawdza CMS i pobiera instalator do `%LOCALAPPDATA%\PreviewGeneratorUpdates\downloads`. Zapisuje go pod nazwą EXE po sprawdzeniu skrótu, wersji i typu pliku oraz po nadaniu Windows Mark of the Web (`ZoneId=3`). Użytkownik uruchamia EXE ręcznie. [Strumień `Zone.Identifier` w Windows PowerShell](https://learn.microsoft.com/en-us/powershell/module/microsoft.powershell.management/set-content?view=powershell-5.1#-stream).

## Dostęp do prywatnego GitHub Releases

Zainstaluj oficjalny GitHub CLI x64 w standardowej lokalizacji `Program Files\GitHub CLI\gh.exe`. Windows musi potwierdzić autentyczność podpisu GitHub na tym pliku. Zaloguj się poleceniem `gh auth login --hostname github.com` w tym samym profilu Windows, w którym działa Lightroom Classic, używając konta z dostępem do repozytorium. Użyj domyślnej konfiguracji GitHub CLI. [GitHub CLI](https://cli.github.com/), [Logowanie](https://cli.github.com/manual/gh_auth_login).

Klient pobiera wyłącznie wskazane nazwy plików z najnowszego stabilnego wydania `github.com` przez `gh release download`. Poświadczenia i sposób dostarczania pliku z GitHub obsługuje GitHub CLI. Klient przekazuje do CLI tylko repozytorium i nazwę pliku oraz weryfikuje strumień pobranych bajtów. Wtyczka nie pobiera tokenu i nie dodaje go do konfiguracji. GitHub może przekazać CLI tymczasowy adres dostawy zawartości. [Pobieranie wydań przez gh](https://cli.github.com/manual/gh_release_download), [Dostawa zasobów GitHub Releases](https://docs.github.com/en/rest/releases/assets#get-a-release-asset).

## Weryfikacja i pliki lokalne

Kanał `feedUrl` pobiera przez TLS 1.2 z ustalonego hosta, bez przekierowań, poświadczeń, systemowego proxy i parametrów URL. Każdy kanał stosuje limit manifestu 64 KiB i EXE 160 MiB. Wykaz standardowy ma do 31 dni ważności, a wykaz ręcznego pobrania do 180 dni. Nazwę EXE wyznacza podpisana wersja i stały wzór. Przed automatycznym otwarciem kreatora klient wymaga zgodności całego SHA-256 i rozmiaru, osadzonego Authenticode uznanego przez Windows, odcisku certyfikatu wydawcy oraz metadanych produktu i wersji.

`%LOCALAPPDATA%\PreviewGeneratorUpdates` przechowuje najwyższą zweryfikowaną wersję i skrót pakietu. Blokada plikowa serializuje operacje. Kreator jest uruchamiany z katalogu pobierania klienta. Pobrany EXE po uruchomieniu kreatora pozostaje do następnej operacji aktualizacji, która usuwa zarządzane pliki, gdy Windows pozwala je usunąć.

## Test offline

Z katalogu `updates`, w PowerShell 7 z Windows PowerShell 5.1 dostępnym w systemie

```powershell
$fixtureShell = (Get-Command pwsh).Source
& "$env:WINDIR/System32/WindowsPowerShell/v1.0/powershell.exe" -NoProfile -NonInteractive -File .\tests\Test-Update.ps1 -FixturePowerShell $fixtureShell
```

PowerShell 7 generuje syntetyczne podpisy CMS. Windows PowerShell 5.1 sprawdza klienta i wydawcę, w tym podpis i ważność wykazów, zgodność ścieżki instalacji, zapis i oznaczenie sprawdzonego EXE do ręcznego uruchomienia oraz binarny strumień podstawionego procesu GitHub CLI. Rzeczywiste certyfikaty, kanały sieciowe i kreator sprawdź w teście wydania.
