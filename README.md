<p align="center">
  <img src="docs/icon.png" width="100" height="100" alt="">
</p>
<h1 align="center">Preview Generator</h1>
<p align="center"><strong>Podglądy WebP do wyboru zdjęć w Lightroom Classic</strong><br>
Windows x64 &nbsp;·&nbsp; Lightroom Classic 15 &nbsp;·&nbsp; Polski / English</p>

<p align="center">
  <a href="https://github.com/olywas/lightroom-preview-generator/releases/download/v0.1.4/PreviewGenerator-Setup-0.1.4-x64.exe"><strong>Pobierz 0.1.4 dla Windows</strong></a> &nbsp;·&nbsp;
  <a href="integrations/lightroom/README.md">Instalacja i obsługa</a> &nbsp;·&nbsp;
  <a href="integrations/lightroom/README.en.md">English guide</a> &nbsp;·&nbsp;
  <a href="CHANGELOG.md">Co nowego</a> &nbsp;·&nbsp;
  <a href="https://github.com/olywas/lightroom-preview-generator/releases">Wszystkie wydania</a>
</p>

---

Zaznacz zdjęcia w Lightroom Classic i wybierz **Plik → Eksportuj → Preview Generator → Oryginały RAW + WebP**. Lightroom zapisze kopie oryginałów w wybranym folderze. Wtyczka przygotuje podglądy tych samych zdjęć, razem z ocenami z katalogu. Wszystko pozostaje na dysku.

## Pierwsze uruchomienie

Pobierz plik **PreviewGenerator-Setup-0.1.4-x64.exe** z [wydania 0.1.4](https://github.com/olywas/lightroom-preview-generator/releases/tag/v0.1.4). Plik `latest.p7m` służy do sprawdzania aktualizacji przez wtyczkę.

1. Zamknij Lightroom Classic i uruchom **instalator EXE**. Jeśli masz już zbudowany folder `PreviewGenerator.lrplugin`, możesz go zamiast tego dodać w **Plik → Menedżer wtyczek → Dodaj**.
2. W Bibliotece zaznacz zdjęcia do przekazania. Otwórz **Plik → Eksportuj…** (Ctrl+Shift+E). Po lewej kliknij nazwę **Preview Generator → Oryginały RAW + WebP**. U góry w polu **Eksportuj do** sprawdź, czy wybrano **Preview Generator**. Możesz go też wybrać bez presetu.
3. Kliknij **Eksportuj** i wskaż pusty folder. Po zakończeniu sprawdź liczbę oryginałów i podglądów. Dla 707 wyeksportowanych oryginałów otrzymasz 707 WebP, nawet gdy w katalogu źródłowym jest więcej zdjęć.

**Masz już komplet oryginałów w jednym folderze?** Wybierz **Biblioteka → Dodatki do wtyczki → Preview Generator – Generuj podglądy**. To polecenie skanuje wszystkie obsługiwane oryginały w tym folderze, także spoza katalogu Lightrooma. Zaznaczenie i gwiazdki zapisuje we wspólnym indeksie JSON.

> **Wersja próbna 0.1.4** · Zacznij od kopii kilku zdjęć. Weryfikacja w aplikacji Lightroom Classic pozostaje otwarta. Archiwum źródeł GitHuba nie zawiera skompilowanego generatora.

### Jak sprawdzić wersję i pobrać aktualizację?

Wybierz **Biblioteka → Dodatki do wtyczki → Preview Generator – Sprawdź aktualizacje (0.1.4)**. Numer w menu wskazuje wczytaną wersję. Komunikat porównuje ją z podpisanym wydaniem z GitHuba. Jeśli połączenie się nie uda, skopiuj kod i identyfikator z okna błędu.

Jeżeli stara wersja zgłasza `LR_WORKER_JOB_MOVE_FAILED`, `LR_UPDATE_CLIENT` albo `LR_WORKER_WRITE_FAILED`, pobierz powyższy instalator. Zamknij Lightroom Classic. Jeśli poprzednią wtyczkę dodano ręcznie, wybierz jej istniejący folder `PreviewGenerator.lrplugin`. Po zamknięciu programu kliknij **Ponów**, jeśli instalator o to poprosi. Od wersji 0.1.2 publiczna wtyczka sprawdza aktualizacje bez PowerShella. Instalacja przez EXE dodaje wpis **Preview Generator** na liście zainstalowanych aplikacji Windows.

## Praca na istniejącym folderze

| Chcę… | Polecenie wtyczki | Co się zmieni |
| --- | --- | --- |
| Przygotować zdjęcia albo dokończyć pracę | Generuj podglądy WebP | Powstaną brakujące podglądy. Prawidłowe pliki zostaną wykorzystane ponownie. |
| Poprawić oceny po obejrzeniu zdjęć | Odśwież gwiazdki z Lightrooma | Wtyczka odczyta oceny bez ponownego kodowania obrazów. |
| Zmienić listę wybranych kadrów | Zastąp zapisaną selekcję | Po potwierdzeniu bieżące zaznaczenie zastąpi poprzednie. |

## Gdzie trafiają zdjęcia

Nowe zestawy powstają w ukrytym podfolderze `.previews-local`. Możesz wskazać inny dysk lub osobny katalog docelowy. Dla każdej sesji zachowaj oddzielny folder.

- **WebP** · dłuższy bok do 1600 px, jakość 80 w nowych zestawach.
- **Jeden plik JSON** · `manifest-00000000000000000001.json` łączy nazwy oryginałów z WebP, zaznaczeniem i ocenami. Starsze zestawy zachowują swój format.

Lightroom może dołączyć własny XMP do kopii RAW. Wtyczka go zachowuje. Jeśli zapis oryginałów zakończył się pomyślnie, a podglądy się nie udały, użyj **Ponów tylko WebP** w oknie błędu. [Instrukcja krok po kroku](integrations/lightroom/README.md#eksport-wybranych-oryginałów-z-webp)

Generowanie działa lokalnie i nie wymaga logowania. Wtyczka nie publikuje galerii ani zdjęć. W wydaniu 0.1.4 polecenie **Sprawdź aktualizacje** po potwierdzeniu pobiera instalator. Wtyczka sprawdza podpis manifestu i skrót pliku. Zamknij Lightroom i uruchom EXE samodzielnie. Instalator testowy nie ma podpisu Authenticode.

## Sprawdzone w wersji 0.1.4

| Próba | Wynik |
| --- | --- |
| Generowanie podglądów z próbek RAW, w tym CR3 | Odczytano osadzony JPEG i dane matrycy. |
| Uszkodzony plik w sesji | Po naprawie powstał tylko brakujący podgląd. |
| Eksport na danych próbnych | Symulator przekazał 707 pozycji. Generator zapisany w instalatorze przygotował 707 WebP i ocen z listy 707 spośród 990 plików. |
| Aktualizacja z GitHuba | Nowy moduł sprawdził podpisany wykaz również przy zablokowanym uruchamianiu skryptów. |

## English

[Download the Windows x64 preview](https://github.com/olywas/lightroom-preview-generator/releases/download/v0.1.4/PreviewGenerator-Setup-0.1.4-x64.exe) · [Installation and usage](integrations/lightroom/README.en.md)

Select photos and open **File → Export**. Choose **Oryginały RAW + WebP** under Preview Generator, then export to a new empty folder. For previews of a complete folder, use **Library → Plug-in Extras → Generate previews**. Keep Lightroom selections and star ratings separate from the originals. If an older version reports LR_WORKER_JOB_MOVE_FAILED, LR_UPDATE_CLIENT or LR_WORKER_WRITE_FAILED, download the installer above and select the existing plug-in folder. The 0.1.4 preview uses a signed update manifest without running PowerShell on your PC. The installer is unsigned and testing inside Lightroom Classic is still pending.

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
