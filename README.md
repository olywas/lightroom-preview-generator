<p align="center">
  <img src="docs/icon.png" width="100" height="100" alt="">
</p>
<h1 align="center">Preview Generator</h1>
<p align="center"><strong>Podglądy WebP do wyboru zdjęć w Lightroom Classic</strong><br>
Windows x64 &nbsp;·&nbsp; Lightroom Classic 15 &nbsp;·&nbsp; Polski / English</p>

<p align="center">
  <a href="https://github.com/olywas/lightroom-preview-generator/releases/download/v0.1.2/PreviewGenerator-Setup-0.1.2-x64.exe"><strong>Pobierz 0.1.2 dla Windows</strong></a> &nbsp;·&nbsp;
  <a href="integrations/lightroom/README.md">Instalacja i obsługa</a> &nbsp;·&nbsp;
  <a href="integrations/lightroom/README.en.md">English guide</a> &nbsp;·&nbsp;
  <a href="CHANGELOG.md">Co nowego</a> &nbsp;·&nbsp;
  <a href="https://github.com/olywas/lightroom-preview-generator/releases">Wszystkie wydania</a>
</p>

---

Zaznacz najlepsze kadry w Lightroomie. Wtyczka odczyta folder sesji i przygotuje lekkie podglądy wszystkich obsługiwanych zdjęć, także tych, których nie ma w katalogu. Zaznaczenie i gwiazdki zapisze osobno. Oryginały RAW, JPEG i pliki XMP pozostają bez zmian.

## Pierwsze uruchomienie

Pobierz plik **PreviewGenerator-Setup-0.1.2-x64.exe** z [wydania 0.1.2](https://github.com/olywas/lightroom-preview-generator/releases/tag/v0.1.2). Plik `latest.p7m` służy do sprawdzania aktualizacji przez wtyczkę.

1. Zamknij Lightroom Classic i uruchom **instalator EXE**. Jeśli masz już zbudowany folder `PreviewGenerator.lrplugin`, możesz go zamiast tego dodać w **Plik → Menedżer wtyczek → Dodaj**.
2. W Bibliotece zaznacz oryginały z jednego folderu. Po selekcji AI zaznacz wszystkie zaakceptowane kadry.
3. Uruchom **Biblioteka → Dodatki do wtyczki → Preview Generator – Generuj podglądy**. Sprawdź liczbę zdjęć i kliknij **Wykonaj**.

> **Wersja próbna 0.1.2** · Zacznij od kopii kilku zdjęć. Weryfikacja w aplikacji Lightroom Classic pozostaje otwarta. Archiwum źródeł GitHuba nie zawiera skompilowanego generatora.

### Aktualizujesz wersję 0.1.1?

Jeżeli pojawia się `LR_UPDATE_CLIENT`, pobierz powyższy instalator. Zamknij Lightroom Classic. Jeśli poprzednią wtyczkę dodano ręcznie, wybierz jej istniejący folder `PreviewGenerator.lrplugin`. Po zamknięciu programu kliknij **Ponów**, jeśli instalator o to poprosi. Od wersji 0.1.2 publiczna wtyczka sprawdza aktualizacje bez PowerShella. Instalacja przez EXE dodaje wpis **Preview Generator** na liście zainstalowanych aplikacji Windows.

## Jedna sesja, trzy czynności

| Chcę… | Polecenie wtyczki | Co się zmieni |
| --- | --- | --- |
| Przygotować zdjęcia albo dokończyć pracę | Generuj podglądy WebP | Powstaną brakujące podglądy. Prawidłowe pliki zostaną wykorzystane ponownie. |
| Poprawić oceny po obejrzeniu zdjęć | Odśwież gwiazdki z Lightrooma | Wtyczka odczyta oceny bez ponownego kodowania obrazów. |
| Zmienić listę wybranych kadrów | Zastąp zapisaną selekcję | Po potwierdzeniu bieżące zaznaczenie zastąpi poprzednie. |

## Gdzie trafiają zdjęcia

Nowe zestawy powstają w ukrytym podfolderze `.previews-local`. Możesz wskazać inny dysk lub osobny katalog docelowy. Dla każdej sesji zachowaj oddzielny folder.

- **WebP** · dłuższy bok do 1600 px, jakość 80 w nowych zestawach.
- **lightroom-selection.json** · oryginalna nazwa pliku, informacja o zaznaczeniu i ocena. Brak danych o ocenie jest odróżniony od zera gwiazdek.
- **Manifest** · przypisuje oryginały do podglądów i pozwala sprawdzić, które pliki można wykorzystać ponownie.

Generowanie działa lokalnie i nie wymaga logowania. Wtyczka nie publikuje galerii ani zdjęć. W wydaniu 0.1.2 polecenie **Sprawdź aktualizacje** po potwierdzeniu pobiera instalator. Wtyczka sprawdza podpis manifestu i skrót pliku. Zamknij Lightroom i uruchom EXE samodzielnie. Instalator testowy nie ma podpisu Authenticode.

## Sprawdzone w wersji 0.1.2

| Próba | Wynik |
| --- | --- |
| Generowanie podglądów z próbek RAW, w tym CR3 | Odczytano osadzony JPEG i dane matrycy. |
| Uszkodzony plik w sesji | Po naprawie powstał tylko brakujący podgląd. |
| Oryginały na dysku sieciowym | Podglądy i oceny zapisano w osobnym folderze lokalnym. |
| Aktualizacja z GitHuba | Nowy moduł sprawdził podpisany wykaz również przy zablokowanym uruchamianiu skryptów. |

## English

[Download the Windows x64 preview](https://github.com/olywas/lightroom-preview-generator/releases/download/v0.1.2/PreviewGenerator-Setup-0.1.2-x64.exe) · [Installation and usage](integrations/lightroom/README.en.md)

Generate WebP previews for a folder of RAW and JPEG files. Keep Lightroom selections and star ratings separate from the originals. If version 0.1.1 reports LR_UPDATE_CLIENT, download the installer above and select the existing plug-in folder. The 0.1.2 preview uses a signed update manifest without running PowerShell on your PC. The installer is unsigned and testing inside Lightroom Classic is still pending.

## Dla programistów

| Katalog | Zawartość |
| --- | --- |
| [Wtyczka](integrations/lightroom/PreviewGenerator.lrplugin) | Menu, okna i odczyt zaznaczenia w Lua |
| [Generator](integrations/lightroom/worker) | Lokalny proces Rust dla Windows |
| [Silnik](integrations/kadrproof/src) | Odczyt RAW i JPEG, WebP, kontrole spójności oraz zapis |
| [Aktualizacje](integrations/lightroom/updates) | Kontrola wersji, integralności i podpisów |
| [Instalator](integrations/lightroom/installer) | Budowa pakietu dla Windows x64 |
| [Testy](integrations/lightroom/tests) | Symulator SDK i próba instalatora w izolacji |

[Budowanie i testy](docs/BUILD.md) · [Składniki zewnętrzne](NOTICE.md)
