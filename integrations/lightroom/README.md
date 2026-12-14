# Preview Generator do Lightroom Classic

**Polski** · [English](README.en.md) · Wersja próbna 0.1.4 dla Windows x64 i Lightroom Classic 15

Wtyczka tworzy podglądy WebP eksportowanych zdjęć albo całego folderu. Osobno zapisuje zaznaczenie i gwiazdki z katalogu Lightrooma. Wszystko zostaje na wybranym dysku. Możesz pracować bez połączenia z internetem i bez konta w panelu strony.

## Dodanie bez instalatora

1. Umieść cały gotowy folder `PreviewGenerator.lrplugin` w stałej lokalizacji. W środku powinny być m.in. `Info.lua` i `bin\PreviewGeneratorWorker.exe`. Folder źródłowy Lua z repozytorium nie zawiera generatora.
2. W Lightroom Classic wybierz **Plik → Menedżer wtyczek → Dodaj** (File → Plug-in Manager → Add). Wskaż **cały folder** `PreviewGenerator.lrplugin`. Lightroom będzie z niego korzystać, więc pozostaw go na miejscu. Link do pobrania służy wyłącznie do uzyskania plików.
3. Aby dodać również preset, przy zamkniętym Lightroomie skopiuj plik `ExportPresets\Oryginały RAW + WebP.lrtemplate` z wtyczki do `%APPDATA%\Adobe\Lightroom\Export Presets\Preview Generator`. Utwórz folder, jeżeli go brakuje. Zachowaj istniejący preset, jeśli masz taki sam. Bez tego kroku wciąż możesz wybrać cel **Preview Generator** u góry okna Eksportuj.

Użyj jednej metody. Aktualizując wtyczkę dodaną ręcznie, zachowaj jej dotychczasową ścieżkę.

## Instalacja z użyciem EXE

1. Zamknij Lightroom Classic i poczekaj na zakończenie generowania.
2. Uruchom `PreviewGenerator-Setup-0.1.4-x64.exe`. Instalator zawiera wtyczkę, generator oraz kodeki. Wersja próbna nie ma podpisu wydawcy. Jeśli Windows blokuje instalację, nie wyłączaj zabezpieczeń.
3. Otwórz Lightroom Classic i wybierz **Plik → Eksportuj…**. Instalator dodaje preset do standardowego katalogu ustawień eksportu bieżącego użytkownika.

Wtyczka jest instalowana dla bieżącego użytkownika w `%APPDATA%\Adobe\Lightroom\Modules\PreviewGenerator.lrplugin`. Jeśli menu nie widać, otwórz **Plik → Menedżer wtyczek** (File → Plug-in Manager) i sprawdź, czy Preview Generator jest włączona. Jeśli jej brakuje, użyj **Dodaj** i wskaż cały folder `PreviewGenerator.lrplugin`. [Instrukcja Adobe](https://helpx.adobe.com/lightroom-classic/desktop/export-photos/export-presets-settings-plug-ins.html)

## Eksport wybranych oryginałów z WebP

1. W **Bibliotece** zaznacz na próbę jeden RAW. Naciśnij **Ctrl+Shift+E** lub wybierz **Plik → Eksportuj…**.
2. Po lewej rozwiń **Preview Generator**. Kliknij **nazwę** presetu **Oryginały RAW + WebP**. Kwadracik obok służy do eksportu wielokrotnego.
3. Na górze w polu **Eksportuj do** powinien pojawić się **Preview Generator**. Jeśli nadal widzisz **Dysk twardy** albo brakuje presetu, rozwiń tę listę i wybierz **Preview Generator** ręcznie. Nie ustawiaj aplikacji w **Post-Processing**. Jeśli brakuje samego celu, sprawdź w **Plik → Menedżer wtyczek**, czy wersja 0.1.4 jest włączona.
4. Kliknij **Eksportuj** i wskaż nowy, pusty folder, np. `Dokumenty\test-2`. Jeśli Lightroom zapyta o folder wcześniej, wybierz go wtedy. Zostaw oryginalną nazwę zdjęcia.
5. Po komunikacie o ukończeniu otwórz folder docelowy w Eksploratorze. Włącz **Widok → Pokaż → Ukryte elementy**. Obok oryginału Lightroom może zapisać własny XMP. W `.previews-local` powinien być jeden WebP na każdy wyeksportowany oryginał i jeden zbiorczy `manifest-00000000000000000001.json`. Otwórz jeden WebP, aby sprawdzić obraz.

Przy włączonym przechowywaniu ustawień z katalogiem preset może być niewidoczny. Wybierz wtedy cel z górnej listy. Możesz go zachować przyciskiem **Dodaj** pod listą ustawień eksportu.

Jeśli wszystkie oryginały już się zapisały, a generator zgłasza błąd, użyj **Ponów tylko WebP** w tym samym oknie. Oryginały nie będą ponownie eksportowane. Przy pominiętych zdjęciach, kolizji nazw lub niepełnym eksporcie zachowaj dotychczasowe pliki i powtórz eksport do pustego folderu.

## Same podglądy dla całego folderu

Na początek użyj kopii kilku zdjęć. W tej wersji przetestowano instalator oraz generator z symulowanym katalogiem. Próba w rzeczywistym Lightroomie pozostaje do wykonania.

1. W Bibliotece zaznacz zachowane kadry z **jednego folderu**. Wybierz oryginały, pomiń kopie wirtualne. Po selekcji AI zaznacz dokładnie zaakceptowane zdjęcia. Wtyczka zapisuje bieżące zaznaczenie, bez zgadywania, co wybrał algorytm.
2. Otwórz **Preview Generator – Generuj podglądy**. Sprawdź liczbę oryginałów, zaznaczenie, gwiazdki i ścieżkę zapisu.
3. Zostaw **Generuj podglądy WebP**. Przy pierwszym uruchomieniu domyślnie powstanie ukryty folder `.previews-local` obok RAW-ów. **Zmień miejsce zapisu** pozwala wskazać inny folder nadrzędny, np. na dysku lokalnym przy źródle na NAS. Wybierz osobne miejsce dla każdej sesji. Przy kolejnych uruchomieniach wskaż ten sam folder nadrzędny.
4. Kliknij **Wykonaj** i po zakończeniu **Otwórz folder**. Zachowaj WebP razem z jednym plikiem manifestu JSON. W starszych zestawach zostaw też osobne pliki metadanych. Dla starszych sesji wtyczka potrafi użyć istniejącego zestawu `.kadrproof-previews` z obrazami w `webp`.

Na przykład przy 3000 obsługiwanych oryginałów w folderze i 1000 zaznaczonych w Lightroomie po pełnym sukcesie otrzymasz 3000 podglądów i 1000 oznaczeń. Wtyczka czyta RAW i JPEG bezpośrednio z dysku, również spoza katalogu Lightrooma. Pomija podfoldery. Nowe zestawy używają jakości 80 i dłuższego boku do 1600 px. Istniejący zestaw zachowuje swoją jakość. Podglądy służą do wyboru kadrów i nie uwzględniają obróbki z modułu Develop.

## Zmiana ocen i zaznaczenia

| Cel | Polecenie |
| --- | --- |
| Dodanie nowych zdjęć lub ponowienie po błędzie | **Generuj podglądy WebP**. Wtyczka wykorzysta gotowe obrazy i zachowa zapisane zaznaczenie niezmienionych oryginałów. |
| Odświeżenie gwiazdek | **Odśwież gwiazdki z Lightrooma**. Po sprawdzeniu kompletu aktualizuje tylko oznaczenia, bez ponownego kodowania. |
| Zapis nowej listy wybranych kadrów | **Zastąp zapisaną selekcję**. Zaznacz całą nową listę i potwierdź zmianę. Wtyczka sprawdzi również podglądy i uzupełni brakujące. |

W spisie `selected` oznacza przynależność do selekcji. Pole `rating` to ocena 1–5, zero dla zdjęcia bez gwiazdek lub `null`, gdy brak danych. Zdjęcie z pięcioma gwiazdkami może być poza selekcją. Jeśli Lightroom nie zwróci informacji o pozostałych kadrach, wtyczka uprzedzi o ograniczeniu. Oryginały i XMP pozostają bez zmian.

**Przed udostępnieniem** sprawdź zakres w galerii. W tej wersji oznaczenia są tylko lokalne. Sam JSON nie ukrywa pozostałych zdjęć przed klientem. Wtyczka nie tworzy sesji na stronie i nie wysyła zdjęć.

## Gdy coś się nie uda

- W razie błędu dekodowania skopiuj listę plików z okna wyniku. Sprawdź dostęp do oryginałów, wolne miejsce i połączenie z NAS. Po usunięciu przyczyny ponów generowanie. Niekompletny przebieg nie zatwierdza nowej selekcji.
- Jeśli folder wynikowy jest uszkodzony lub należy do innej sesji, wybierz nowy, pusty folder nadrzędny. Zachowaj dotychczasowe pliki.
- Przy zgłoszeniu problemu dołącz kod i identyfikator z wyniku. Jeśli dostępny jest przycisk **Pokaż raport**, możesz otworzyć raport diagnostyczny. Przed wysłaniem sprawdź jego treść.

## Aktualizacja z wersji 0.1.1 lub 0.1.2

Jeśli poprzednia wersja zgłasza `LR_UPDATE_CLIENT` lub `LR_WORKER_WRITE_FAILED`, pobierz [instalator 0.1.4](https://github.com/olywas/lightroom-preview-generator/releases/download/v0.1.4/PreviewGenerator-Setup-0.1.4-x64.exe) ręcznie. Zakończ poprzedni instalator. Jeśli stary instalator już nie odpowiada, zamknij tylko jego okno. Przed zamknięciem Lightrooma sprawdź w Menedżerze wtyczek, z którego folderu korzysta Preview Generator. Zakończ generowanie i zamknij Lightroom Classic.

W instalatorze **wybierz ten sam folder** zakończony nazwą `PreviewGenerator.lrplugin`. Jeśli wtyczka była dodana ręcznie, użycie innego folderu może utworzyć drugą kopię. Jeśli instalator zgłasza aktywny program, poczekaj na jego zamknięcie i wybierz **Ponów**. **Anuluj** kończy instalację. Po uruchomieniu Lightrooma sprawdź w Menedżerze wtyczek, czy aktywna jest wersja 0.1.4.

## Kolejne aktualizacje

Wybierz **Biblioteka → Dodatki do wtyczki → Preview Generator – Sprawdź aktualizacje (0.1.4)**. Numer w menu wskazuje wersję wczytaną przez Lightroom. Po sprawdzeniu pojawi się także wersja z GitHuba. Jeśli pliki pochodzą z różnych wydań (`LR_UPDATE_VERSION_MISMATCH`), uruchom Lightroom ponownie i sprawdź folder w Menedżerze wtyczek. Błąd połączenia oznacza, że nie udało się potwierdzić dostępnej wersji. Skopiuj kod i ID do zgłoszenia. Przycisk raportu pojawia się, gdy moduł Windows zapisał raport.

Sprawdzanie aktualizacji nie wymaga zapisywania przez Lightroom pliku zlecenia. Odpowiedź programu i zlecenia generowania nadal wymagają dostępnego folderu tymczasowego. Po błędzie możesz ponowić próbę jeszcze tego samego dnia.

Opcjonalnie włącz sprawdzanie raz dziennie podczas korzystania z wtyczki. Publiczne wydanie 0.1.4 korzysta z osobnego modułu Windows bez uruchamiania skryptów PowerShell. Po potwierdzeniu pobiera instalator i sprawdza go według podpisanego manifestu. Zamknij Lightroom i uruchom pobrany EXE samodzielnie. Szablon źródłowy działa offline. [Konfiguracja dla wydawcy](updates/README.md)

## Usunięcie lub przywrócenie

- **Instalacja przez EXE od 0.1.2**. Zamknij Lightroom. Na liście zainstalowanych aplikacji Windows wybierz **Preview Generator → Odinstaluj**. Pliki użytkownika, zmienione pliki i wcześniejsze kopie pozostają na dysku.
- **Ręcznie dodany folder**. Usuń wpis w Menedżerze wtyczek i po zamknięciu Lightrooma przenieś folder poza Modules. Samo dodanie folderu nie tworzy wpisu w aplikacjach Windows.
- **Przywrócenie 0.1.1**. Przy aktualizacji instalator zachowuje poprzednią kopię obok wtyczki jako `PreviewGenerator-….previous`. Sprawdź najpierw, czy masz właściwą kopię. Odinstaluj aktywną 0.1.4 przez Windows, żeby usunąć jej wpis. Umieść kopię poprzedniej wersji w osobnym pustym katalogu pod nazwą `PreviewGenerator.lrplugin` i dodaj ją ręcznie. Nie zastępuj plików pozostawionych przez deinstalator.

Wersja 0.1.0 figuruje jako osobna wtyczka **HayFoto**. Jeśli dodano ją ręcznie, wybierz wyłącznie ten wpis w Menedżerze wtyczek i kliknij **Usuń**. Jeśli folder został już usunięty z Modules, uruchom Lightroom ponownie i sprawdź listę.
