# Preview Generator do Lightroom Classic

**Polski** · [English](README.en.md) · Wersja próbna 1.5.0 dla Windows x64 i Lightroom Classic 15

Wtyczka tworzy podglądy WebP eksportowanych zdjęć albo całego folderu. Osobno zapisuje zaznaczenie i gwiazdki z katalogu Lightrooma. Wszystko zostaje na wybranym dysku. Możesz pracować bez połączenia z internetem i bez konta w panelu strony.

## Dodanie bez instalatora

1. Umieść cały gotowy folder `PreviewGenerator.lrplugin` w stałej lokalizacji. W środku powinny być m.in. `Info.lua` i `bin\PreviewGeneratorWorker.exe`. Folder źródłowy Lua z repozytorium nie zawiera generatora.
2. W Lightroom Classic wybierz **Plik → Menedżer wtyczek → Dodaj** (File → Plug-in Manager → Add). Wskaż **cały folder** `PreviewGenerator.lrplugin`. Lightroom będzie z niego korzystać, więc pozostaw go na miejscu. Link do pobrania służy wyłącznie do uzyskania plików.
3. Aby dodać również preset, przy zamkniętym Lightroomie skopiuj plik `ExportPresets\Oryginały RAW + WebP.lrtemplate` z wtyczki do `%APPDATA%\Adobe\Lightroom\Export Presets\Preview Generator`. Utwórz folder, jeżeli go brakuje. Zachowaj istniejący preset, jeśli masz taki sam. Bez tego kroku wciąż możesz wybrać cel **Preview Generator** u góry okna Eksportuj.

Użyj jednej metody. Aktualizując wtyczkę dodaną ręcznie, zachowaj jej dotychczasową ścieżkę.

## Instalacja z użyciem EXE

1. Zamknij Lightroom Classic i poczekaj na zakończenie generowania.
2. Uruchom `PreviewGenerator-Setup-1.5.0-x64.exe`. Instalator zawiera wtyczkę, generator oraz kodeki. Wersja próbna nie ma podpisu wydawcy. Jeśli Windows blokuje instalację, nie wyłączaj zabezpieczeń.
3. Otwórz Lightroom Classic i wybierz **Plik → Eksportuj…**. Instalator dodaje preset do standardowego katalogu ustawień eksportu bieżącego użytkownika.

Wtyczka jest instalowana dla bieżącego użytkownika w `%APPDATA%\Adobe\Lightroom\Modules\PreviewGenerator.lrplugin`. Jeśli menu nie widać, otwórz **Plik → Menedżer wtyczek** (File → Plug-in Manager) i sprawdź, czy Preview Generator jest włączona. Jeśli jej brakuje, użyj **Dodaj** i wskaż cały folder `PreviewGenerator.lrplugin`. [Instrukcja Adobe](https://helpx.adobe.com/lightroom-classic/desktop/export-photos/export-presets-settings-plug-ins.html)

## Eksport wybranych oryginałów z WebP

1. Na próbę przygotuj osobny folder z czterema kopiami RAW lub JPEG. Zaznacz w Bibliotece dwie z nich. Naciśnij **Ctrl+Shift+E**.
2. U góry w **Eksportuj do** wybierz **Preview Generator**. Możesz też kliknąć nazwę presetu **Oryginały RAW + WebP**. Kwadrat obok nazwy dotyczy eksportu wielokrotnego. Post-Processing zostaw bez zmian.
3. W sekcji **Preview Generator** wybierz zakres. **Cały folder** przygotuje cztery WebP, w tym zdjęcia odrzucone i spoza katalogu. **Tylko zaznaczone** przygotuje dwa WebP. W obu wariantach Lightroom skopiuje dwa oryginały. **Zatrzymaj przy odrzuconych** przerywa operację przed kopiowaniem, gdy w wybranym zakresie wykryje odrzucenie.
4. Ustaw **Selekcja AI** tylko jeśli znasz sposób selekcji. **Import tylko po selekcji AI** traktuje zdjęcia z tego folderu obecne w katalogu jako przyjęte. **Flagi po selekcji AI** odczytuje flagi wyboru i odrzucenia. Po ręcznej zmianie flag nie da się odtworzyć wcześniejszej decyzji AI. Przy nieznanym źródle pozostaw **Nie określono**. Zmiana licznika nie zmienia zaznaczenia.
5. Ustaw **Jakość WebP** od 1 do 100 (domyślnie 80). **Szczegóły** pokazują folder, podział plików i gwiazdki. Odczyt nie obejmuje podfolderów. Po zmianie zawartości użyj **Odśwież**.
6. Kliknij **Eksportuj** i wskaż nowy pusty folder. Po zakończeniu sprawdź w oknie wyniku liczbę oryginałów oraz sprawdzonych WebP. W Eksploratorze włącz **Widok → Pokaż → Ukryte elementy**. W `.previews-local` znajdziesz WebP oraz jeden indeks JSON. Obok oryginałów Lightroom może zapisać własne XMP.

W indeksie całego folderu `lightroom.files` rozróżnia kopię wykonaną przez Adobe (`selected`), ocenę (`rating`), flagę (`flag` przyjmuje 1, 0 lub −1) i znany wynik selekcji (`ai`). Brak flagi lub `ai` oznacza brak wiedzy. W trybie tylko zaznaczonych zapisywane są zaznaczenie i ocena. Zmiana licznika AI nie ukrywa plików. **Sprawdź zakres przed wysłaniem podglądów.**

Przy włączonym przechowywaniu ustawień z katalogiem preset może być niewidoczny. Wybierz wtedy cel z górnej listy. Możesz go zachować przyciskiem **Dodaj** pod listą ustawień eksportu.

Jeśli wszystkie oryginały już się zapisały, a generator zgłasza błąd, użyj **Ponów tylko WebP** w tym samym oknie. Oryginały nie będą ponownie eksportowane. Przy pominiętych zdjęciach, kolizji nazw lub niepełnym eksporcie zachowaj dotychczasowe pliki i powtórz eksport do pustego folderu.

## Same podglądy dla całego folderu

Na początek użyj kopii kilku zdjęć. W tej wersji sprawdzono generator z symulowanym katalogiem. Próba w rzeczywistym Lightroomie pozostaje do wykonania.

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

Jeśli poprzednia wersja zgłasza `LR_UPDATE_CLIENT` lub `LR_WORKER_WRITE_FAILED`, pobierz [instalator 1.5.0](https://github.com/olywas/lightroom-preview-generator/releases/download/v1.5.0/PreviewGenerator-Setup-1.5.0-x64.exe) ręcznie. Zakończ poprzedni instalator. Jeśli stary instalator już nie odpowiada, zamknij tylko jego okno. Przed zamknięciem Lightrooma sprawdź w Menedżerze wtyczek, z którego folderu korzysta Preview Generator. Zakończ generowanie i zamknij Lightroom Classic.

W instalatorze **wybierz ten sam folder** zakończony nazwą `PreviewGenerator.lrplugin`. Jeśli wtyczka była dodana ręcznie, użycie innego folderu może utworzyć drugą kopię. Jeśli instalator zgłasza aktywny program, poczekaj na jego zamknięcie i wybierz **Ponów**. **Anuluj** kończy instalację. Po uruchomieniu Lightrooma sprawdź w Menedżerze wtyczek, czy aktywna jest wersja 1.5.0.

## Kolejne aktualizacje

Wybierz **Biblioteka → Dodatki do wtyczki → Preview Generator – Sprawdź aktualizacje (1.5.0)**. Numer w menu wskazuje wersję wczytaną przez Lightroom. Po sprawdzeniu pojawi się także wersja z GitHuba. Jeśli pliki pochodzą z różnych wydań (`LR_UPDATE_VERSION_MISMATCH`), uruchom Lightroom ponownie i sprawdź folder w Menedżerze wtyczek. Błąd połączenia oznacza, że nie udało się potwierdzić dostępnej wersji. Skopiuj kod i ID do zgłoszenia. Przycisk raportu pojawia się, gdy moduł Windows zapisał raport.

Sprawdzanie aktualizacji nie wymaga zapisywania przez Lightroom pliku zlecenia. Odpowiedź programu i zlecenia generowania nadal wymagają dostępnego folderu tymczasowego. Po błędzie możesz ponowić próbę jeszcze tego samego dnia.

Opcjonalnie włącz sprawdzanie raz dziennie podczas korzystania z wtyczki. Publiczne wydanie 1.5.0 korzysta z osobnego modułu Windows bez uruchamiania skryptów PowerShell. Po potwierdzeniu pobiera instalator i sprawdza go według podpisanego manifestu. Zamknij Lightroom i uruchom pobrany EXE samodzielnie. Szablon źródłowy działa offline. [Konfiguracja dla wydawcy](updates/README.md)

## Usunięcie lub przywrócenie

- **Instalacja przez EXE od 0.1.2**. Zamknij Lightroom. Na liście zainstalowanych aplikacji Windows wybierz **Preview Generator → Odinstaluj**. Pliki użytkownika, zmienione pliki i wcześniejsze kopie pozostają na dysku.
- **Ręcznie dodany folder**. Usuń wpis w Menedżerze wtyczek i po zamknięciu Lightrooma przenieś folder poza Modules. Samo dodanie folderu nie tworzy wpisu w aplikacjach Windows.
- **Przywrócenie 0.1.1**. Przy aktualizacji instalator zachowuje poprzednią kopię obok wtyczki jako `PreviewGenerator-….previous`. Sprawdź najpierw, czy masz właściwą kopię. Odinstaluj aktywną 1.5.0 przez Windows, żeby usunąć jej wpis. Umieść kopię poprzedniej wersji w osobnym pustym katalogu pod nazwą `PreviewGenerator.lrplugin` i dodaj ją ręcznie. Nie zastępuj plików pozostawionych przez deinstalator.

Wersja 0.1.0 figuruje jako osobna wtyczka **HayFoto**. Jeśli dodano ją ręcznie, wybierz wyłącznie ten wpis w Menedżerze wtyczek i kliknij **Usuń**. Jeśli folder został już usunięty z Modules, uruchom Lightroom ponownie i sprawdź listę.

## Diagnostyka lokalna

Wybierz **Otwórz logi** w eksporcie lub **Plik → Menedżer wtyczek → Preview Generator → Diagnostyka**. Polecenie jest dostępne również w **Biblioteka → Dodatki do wtyczki → Preview Generator – Pokaż folder diagnostyki**. Na standardowym profilu Windows raporty są w `%LOCALAPPDATA%\PreviewGenerator\Logs`. Użyj czasu i ID błędu do wybrania pliku `job-….json` oraz odpowiadających mu wpisów `lightroom-….jsonl`. Przejrzyj raport przed ręcznym przekazaniem. Wtyczka nie wysyła raportów.

Logi zawierają czas, wersję, kody zdarzeń, liczniki, czas odczytu, kodowania, zapisu i kontroli. Powolne operacje silnika trwają co najmniej 2 sekundy. Silnik zachowuje do 256 raportów po 4 KiB, wtyczka do czterech plików po 64 KiB. Przekierowanie katalogu profilu może rozdzielić oba rodzaje raportów. W środowisku testowym Adobe zapis w ścieżce TEMP z polskimi znakami mógł zakończyć się błędem `LR_WORKER_TEMP_PATH_WRITE_FAILED`. Zachowaj kopie i przekaż kod błędu oraz ID.
