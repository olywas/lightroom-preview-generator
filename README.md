<p align="center">
  <img src="docs/icon.png" width="100" height="100" alt="">
</p>
<h1 align="center">Preview Generator</h1>
<p align="center"><strong>Podglądy WebP do wyboru zdjęć w Lightroom Classic</strong><br>
Windows x64 &nbsp;·&nbsp; Lightroom Classic 15 &nbsp;·&nbsp; Polski / English</p>

<p align="center">
  <a href="https://github.com/olywas/lightroom-preview-generator/releases/download/v1.8.8/PreviewGenerator-Setup-1.8.8-x64.exe"><strong>Pobierz 1.8.8 dla Windows</strong></a> &nbsp;·&nbsp;
  <a href="integrations/lightroom/README.md">Instalacja i obsługa</a> &nbsp;·&nbsp;
  <a href="integrations/lightroom/README.en.md">English guide</a> &nbsp;·&nbsp;
  <a href="CHANGELOG.md">Co nowego</a> &nbsp;·&nbsp;
  <a href="https://github.com/olywas/lightroom-preview-generator/releases">Wszystkie wydania</a>
</p>

---

Zaznacz jedno zdjęcie z sesji i otwórz **Plik → Eksportuj… → Eksportuj do → Preview Generator**. W trybie **U źródła, bez kopii** powstaną podglądy wszystkich obsługiwanych RAW i JPEG z tego folderu. Oryginały pozostaną na miejscu.

> **Przed udostępnieniem sprawdź zakres.** Cały folder obejmuje również odrzucone i niezaimportowane zdjęcia. Jeżeli chcesz wyeksportować podglądy wyłącznie zaznaczonych kadrów, wybierz **Zaznaczone z kopiami** i osobny folder docelowy.

## Pierwsze uruchomienie

1. Pobierz [instalator dla Windows x64](https://github.com/olywas/lightroom-preview-generator/releases/download/v1.8.8/PreviewGenerator-Setup-1.8.8-x64.exe). Otwórz EXE i sprawdź wskazany folder. Jeśli masz starszą wersję, wskaż dotychczasową wtyczkę. Instalator poczeka na zamknięcie Lightrooma i zachowa kopię poprzedniej wersji.
2. W Lightroomie wybierz **Plik → Eksportuj…** (Ctrl+Shift+E), a następnie **Preview Generator** w polu **Eksportuj do**. Preset **Oryginały RAW + WebP** domyślnie przygotowuje podglądy u źródła, bez kopiowania oryginałów.
3. Sprawdź zakres, miejsce zapisu i jakość WebP. Jeśli kopiujesz oryginały, wskaż pusty folder. Kliknij **Eksportuj**. Po zakończeniu sprawdź liczbę podglądów.

## Jak odczytać liczniki

| Licznik | Przykład | Znaczenie |
| --- | ---: | --- |
| Zdjęcia na dysku | 998 | Obsługiwane pliki w folderze źródłowym |
| W katalogu | 707 | Oryginały z tego folderu dopasowane do katalogu Lightrooma |
| Z gwiazdkami | 334 | Zdjęcia z oceną od 1 do 5 |
| Preselekcja AI | 707 | W tym przykładzie wynika z częściowego importu po selekcji |
| Podglądy WebP | 998 | Przy pracy u źródła powstaje komplet podglądów |

Te grupy mogą się pokrywać. Tryb **Auto z katalogu** zakłada, że częściowy import wynika z preselekcji. Jeśli zdjęcia importujesz ręcznie partiami, wybierz **Zachowaj oznaczenia**. Gwiazdki zmienisz bez ponownego kodowania podglądów.

**Diagnostyka** · Wybierz **Plik → Menedżer wtyczek → Preview Generator → Diagnostyka → Zapisz raport diagnostyczny**. Jeden plik JSON zawiera ostatnie błędy i ostatni zapis stanu zadań. Pozostaje na komputerze, dopóki go ręcznie nie udostępnisz. [Położenie raportów i wskazówki przy błędach zapisu](integrations/lightroom/README.md#diagnostyka-lokalna)

### Aktualizacja

Wybierz **Biblioteka → Dodatki do wtyczki → Preview Generator – Sprawdź aktualizacje**. Aktualizator pokazuje postęp pobierania i weryfikacji. Jeśli prosi o zamknięcie Lightrooma, pozostaw okno aktualizatora otwarte. Starsze wydania mogą wymagać ręcznego uruchomienia instalatora. W razie problemu z wcześniejszą wersją użyj powyższego EXE. Pakiety aktualizacji mają podpisany manifest. Sam EXE nie ma podpisu Authenticode.

## Praca na istniejącym folderze

| Chcę… | Polecenie wtyczki | Co się zmieni |
| --- | --- | --- |
| Przygotować zdjęcia albo dokończyć pracę | Generuj podglądy WebP | Powstaną brakujące podglądy. Prawidłowe pliki zostaną wykorzystane ponownie. |
| Poprawić oceny po obejrzeniu zdjęć | Odśwież gwiazdki z Lightrooma | Wtyczka odczyta oceny bez ponownego kodowania obrazów. |
| Zmienić listę wybranych kadrów | Zastąp zapisaną selekcję | Po potwierdzeniu bieżące zaznaczenie zastąpi poprzednie. |

## Gdzie trafiają zdjęcia

Nowe zestawy powstają w ukrytym podfolderze `.previews-local`. Możesz wskazać inny dysk lub osobny katalog docelowy. Dla każdej sesji zachowaj oddzielny folder.

- **WebP** · dłuższy bok do 1600 px, jakość 1–100 w eksporcie, domyślnie 80.
- **Jeden plik JSON** · `manifest-00000000000000000001.json` łączy nazwy oryginałów z WebP, zaznaczeniem i ocenami. Starsze zestawy zachowują swój format.

Lightroom może dołączyć własny XMP do kopii RAW. Wtyczka go zachowuje. Jeśli zapis oryginałów zakończył się pomyślnie, a podglądy się nie udały, użyj **Ponów tylko WebP** w oknie błędu. [Instrukcja krok po kroku](integrations/lightroom/README.md#opcjonalne-kopiowanie-wybranych-oryginałów-z-webp)

Generowanie działa lokalnie i nie wymaga logowania. Wtyczka nie publikuje galerii ani zdjęć.

## English

[Download for Windows x64](https://github.com/olywas/lightroom-preview-generator/releases/download/v1.8.8/PreviewGenerator-Setup-1.8.8-x64.exe) · [Installation and usage](integrations/lightroom/README.en.md)

Open **File → Export → Export To → Preview Generator**. **At source, no copies** creates WebP previews of all supported photos in one folder, including rejects and uncatalogued originals. Use **Selected + copies** with a separate destination to export previews of only the selected photos. **In catalog** counts matching originals. **AI shortlist** can reflect a partial import after culling. If you imported only part of the folder for another reason, pick **Keep existing marks**. [Local diagnostic reports](integrations/lightroom/README.en.md#local-diagnostics)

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
