<p align="center">
  <img src="docs/icon.png" width="100" height="100" alt="">
</p>
<h1 align="center">Preview Generator</h1>
<p align="center"><strong>Podglądy WebP do wyboru zdjęć w Lightroom Classic</strong><br>
Windows x64 &nbsp;·&nbsp; Lightroom Classic 15 &nbsp;·&nbsp; Polski / English</p>

<p align="center">
  <a href="https://github.com/olywas/lightroom-preview-generator/releases/download/v1.8.18/PreviewGenerator-Setup-1.8.18-x64.exe"><strong>Pobierz 1.8.18 dla Windows</strong></a> &nbsp;·&nbsp;
  <a href="integrations/lightroom/README.md">Instalacja i obsługa</a> &nbsp;·&nbsp;
  <a href="integrations/lightroom/README.en.md">English guide</a> &nbsp;·&nbsp;
  <a href="CHANGELOG.md">Co nowego</a> &nbsp;·&nbsp;
  <a href="https://github.com/olywas/lightroom-preview-generator/releases">Wszystkie wydania</a>
</p>

---

W wersji 1.8.18 zaznacz jedno zdjęcie z sesji i otwórz **Plik → Eksportuj… → Eksportuj do → Preview Generator**. Wtyczka zapisuje wyłącznie WebP i indeks JSON w podfolderze przy oryginałach.

> **Przed udostępnieniem sprawdź zakres w galerii.** Generator obejmuje również odrzucone i niezaimportowane zdjęcia z tego folderu.

## Pierwsze uruchomienie

1. Uruchom pobrany instalator 1.8.18 i sprawdź wskazany folder. Jeśli masz starszą wersję, wskaż dotychczasową wtyczkę. Instalator poczeka na zamknięcie Lightrooma i zachowa kopię poprzedniej wersji.
2. W Lightroomie wybierz **Plik → Eksportuj…** (Ctrl+Shift+E), a następnie **Preview Generator** w polu **Eksportuj do**. Preset **Podglądy WebP** przygotowuje podglądy przy oryginałach.
3. Sprawdź liczbę zdjęć, nazwę podfolderu i jakość WebP. Kliknij **Eksportuj**. Po zakończeniu sprawdź wynik.

## Jak odczytać liczniki

Po eksporcie pierwszy rząd pokazuje wszystkie podglądy, nowe i aktualne pliki, jakość WebP oraz liczbę sprawdzonych podglądów. Drugi podsumowuje oznaczenia zapisane w indeksie. **Z flagą** oznacza białą flagę wyboru w Lightroomie. **Bez oznaczeń** obejmuje zdjęcia bez zapisanej preselekcji AI, gwiazdek, flagi wyboru ani odrzucenia, również spoza katalogu. Kreska oznacza brak danych dla całej kategorii.

W oknie przed eksportem zobaczysz także dane o folderze i katalogu.

| Licznik | Przykład | Znaczenie |
| --- | ---: | --- |
| Zdjęcia na dysku | 998 | Obsługiwane pliki w folderze źródłowym |
| W katalogu | 707 | Oryginały z tego folderu dopasowane do katalogu Lightrooma |
| Z gwiazdkami | 334 | Zdjęcia z oceną od 1 do 5 |
| Preselekcja AI | 707 | W tym przykładzie wynika z częściowego importu po selekcji |
| Podglądy WebP | 998 | Przy pracy u źródła powstaje komplet podglądów |

Te grupy mogą się pokrywać. Tryb **Auto z katalogu** zakłada, że częściowy import wynika z preselekcji. Jeśli zdjęcia importujesz ręcznie partiami, wybierz **Zachowaj oznaczenia**. Gwiazdki zmienisz bez ponownego kodowania podglądów.

**Diagnostyka** · Wybierz **Plik → Menedżer wtyczek → Preview Generator → Diagnostyka → Zapisz raport diagnostyczny**. Raport JSON pokazuje wynik ostatniego eksportu, ostatni rozpoznany błąd eksportu oraz statystyki przyczyn z zachowanych dzienników. Pozostaje na komputerze, dopóki go ręcznie nie udostępnisz. [Położenie raportów i wskazówki przy błędach zapisu](integrations/lightroom/README.md#diagnostyka-lokalna)

[Wykaz kodów błędów i zdarzeń](docs/DIAGNOSTYKA.md) · [Jak odczytać wynik ostatniego eksportu](integrations/lightroom/README.md#jak-czytać-raport)

### Aktualizacja

Wybierz **Biblioteka → Dodatki do wtyczki → Preview Generator – Sprawdź aktualizacje**. Aktualizator pokazuje postęp pobierania i weryfikacji. Jeśli prosi o zamknięcie Lightrooma, pozostaw okno aktualizatora otwarte. Starsze wydania mogą wymagać ręcznego uruchomienia instalatora. W razie problemu z wcześniejszą wersją użyj powyższego EXE. Pakiety aktualizacji mają podpisany manifest. Sam EXE nie ma podpisu Authenticode.

## Praca na istniejącym folderze

| Chcę… | Polecenie wtyczki | Co się zmieni |
| --- | --- | --- |
| Przygotować zdjęcia albo dokończyć pracę | Generuj podglądy WebP | Powstaną brakujące podglądy. Prawidłowe pliki zostaną wykorzystane ponownie. |
| Poprawić oceny po obejrzeniu zdjęć | Odśwież gwiazdki z Lightrooma | Wtyczka odczyta oceny bez ponownego kodowania obrazów. |
| Zmienić listę wybranych kadrów | Zastąp zapisaną selekcję | Po potwierdzeniu bieżące zaznaczenie zastąpi poprzednie. |

## Gdzie trafiają zdjęcia

Nowe zestawy powstają w ukrytym podfolderze `.previews-local` w folderze ze zdjęciami. Można nadać podfolderowi własną nazwę z przyrostkiem, np. `.previews-local-studio`.

- **WebP** · dłuższy bok do 1600 px, jakość 1–100 w eksporcie, domyślnie 80.
- **Jeden plik JSON** · `manifest-00000000000000000001.json` łączy nazwy oryginałów z WebP, zaznaczeniem i ocenami. Starsze zestawy zachowują swój format.

Dla `HAY_0027.CR3` możesz wyszukać nowy podgląd po `*0027.webp`. W indeksie pole `files["HAY_0027.CR3"].preview` wskazuje dokładny plik. Wcześniejsze zestawy zachowują swoje nazwy. [Jak czytać indeks](integrations/lightroom/README.md#jak-czytać-indeks)

Generowanie działa lokalnie i nie wymaga logowania. Wtyczka nie publikuje galerii ani zdjęć.

## English

[Download 1.8.18 for Windows x64](https://github.com/olywas/lightroom-preview-generator/releases/download/v1.8.18/PreviewGenerator-Setup-1.8.18-x64.exe) · [Installation and usage](integrations/lightroom/README.en.md)

In version 1.8.18 open **File → Export → Export To → Preview Generator**. The plug-in creates WebP previews of all supported photos in one folder, including rejects and uncatalogued originals. It writes one JSON index and leaves the originals in place. **In catalog** counts matching originals. **AI shortlist** can reflect a partial import after culling. If you imported only part of the folder for another reason, pick **Keep existing marks**. [Local diagnostic reports](integrations/lightroom/README.en.md#local-diagnostics)

The local report now distinguishes completed, failed and cancelled exports from those without a recorded result. It shows where a temporary file or preview write failed when the logs identify the step. [Reading the report](integrations/lightroom/README.en.md#reading-the-report) · [Index of 378 codes and events in Polish](docs/DIAGNOSTYKA.md)

After export, the first row shows preview totals, new and up-to-date files, quality and verified previews. The second row shows the saved AI shortlist, star ratings, pick and reject flags, and photos with no recorded marks. A dash means no data was available for that category.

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
