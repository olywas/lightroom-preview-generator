# Budowanie i testy na Windows x64

[Strona projektu](../README.md) · [Wydawanie po polsku](../integrations/lightroom/updates/README.md) · [Publisher guide in English](../integrations/lightroom/updates/README.en.md)

## Przygotowanie

Użyj PowerShell 7 z katalogu głównego repozytorium. Potrzebne są Git, Node.js z npm, Rust stable dla x86_64-pc-windows-msvc, narzędzia C++ Visual Studio z Windows SDK i plikami redystrybucyjnymi VC143. Test klienta aktualizacji wymaga również Windows PowerShell 5.1. Test instalacji wymaga Pythona 3.11 lub nowszego i własnej kopii próbnego pliku CR3.

## Sprawdzenie kodu

```powershell
npm ci --ignore-scripts
npm test
$manifest = 'integrations/lightroom/worker/Cargo.toml'
cargo test --locked --release --manifest-path $manifest
cargo clippy --locked --release --manifest-path $manifest --bin PreviewGeneratorWorker -- -D warnings
& "$env:SystemRoot/System32/WindowsPowerShell/v1.0/powershell.exe" -NoProfile -NonInteractive -File integrations/lightroom/updates/tests/Test-Update.ps1 -FixturePowerShell (Get-Command pwsh).Source
```

Testy Lua korzystają z symulatora SDK. Testy Rust używają syntetycznych zdjęć w `tests/fixtures`. Próby wymagające zewnętrznych RAW-ów lub udziału sieciowego są domyślnie pomijane. Klient publicznego wydania wymaga systemowego .NET Framework 4.8 x64. Kompilator C# jest wywoływany tylko podczas budowy paczki. Do odbioru wydania w Lightroomie użyj katalogu próbnego i kopii zdjęć.

## Budowanie

Wskaż katalog NSIS zawierający `makensis.exe`, MUI2 i wtyczki StdUtils oraz NsProcess w wersji Unicode. Obok tego katalogu przygotuj `LICENSES/StdUtils` i `LICENSES/NsProcess` z dołączonymi do nich plikami licencji. Skrypt pobiera archiwa LibRaw i weryfikuje ich skróty. Opcjonalny argument `-CodecCache` wskazuje lokalną pamięć podręczną.

```powershell
./integrations/lightroom/installer/build.ps1 -NsisDirectory 'C:\Build\nsis-bundle\windows'
```

Wynik znajdziesz w `output/lightroom-preview-generator-<wersja>`. Wiersz **Staged** wskazuje gotowy folder do ręcznego dodania. Domyślna kompilacja ma wyłączone aktualizacje. Wydawca podaje przygotowany poza repozytorium plik przez `-ChannelConfig`. Tylko gotowe wydanie zawiera aktywny adres i odcisk certyfikatu. Klucz podpisujący pozostaje u wydawcy.

## Próba instalatora

```powershell
$env:PREVIEW_TEST_CR3 = 'C:\Test\sample.CR3'
python integrations/lightroom/tests/installed.py output/lightroom-preview-generator-1.8.18/PreviewGenerator-Setup-1.8.18-x64.exe
```

Test tworzy izolowany katalog roboczy. Sprawdza ponowną instalację, ochronę obcych folderów, obsługę błędu i wznowienie. Aby zweryfikować aktualne wydanie po opublikowaniu podpisanego manifestu, ustaw także `$env:PREVIEW_TEST_LIVE = '1'`. Test oczekuje wówczas odpowiedzi `CURRENT` po polsku i angielsku.

Dodatkowa próba z ustawieniem `$env:PREVIEW_TEST_DOWNLOAD = '1'` sprawdza odrzucenie rozbieżnych wersji przez proces Rust i osobno symuluje starszą wersję klienta .NET w kopii testowej. Pobiera instalator do folderu aktualizacji bieżącego użytkownika i sprawdza jego skrót oraz oznaczenie źródła internetowego Windows. Przed próbą sprawdź, czy w folderze pobrań aktualizatora nie ma już tego pliku. Plik pozostaje na dysku.

Test instalacji i usuwania uruchom w PowerShell 7 z katalogu repozytorium poleceniem `./tests/setup.ps1 -Package ./output/lightroom-preview-generator-1.8.18/PreviewGenerator-Setup-1.8.18-x64.exe`. Test z przełącznikiem /ISOLATED pomija wpisy rejestru. Weryfikuje zachowanie po zamknięciu próbnych procesów, kopie poprzednich wersji i ochronę obcych plików.

## Kolejne wydanie

Zmień wersję w Cargo.toml, Cargo.lock, Info.lua, PreviewGeneratorVersion.lua, konfiguracji aktualizacji i instrukcjach. Zbuduj pakiet i przetestuj go lokalnie. Podpisz manifest za pomocą certyfikatu zgodnego z odciskiem zaszytym w poprzednim wydaniu. Wydanie 1.5.0 pobiera aktualizacje przez HTTPS z GitHub Gist. Wydawca znajdzie adres w pliku `bin/updates/Release.json` gotowej wtyczki. Najpierw udostępnij EXE o unikatowej nazwie dla tej wersji, następnie manifest. Sprawdź anonimowe pobranie obu plików oraz ich SHA-256. Dołącz dokładnie te same pliki do wydania GitHub. Odnów manifest przed upływem jego ważności, także jeśli wersja programu pozostaje bez zmian.
