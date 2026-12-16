# Preview Generator do Lightroom Classic

**Polski** · [English](README.en.md) · 1.8.8 dla Windows x64 i Lightroom Classic 15

Wtyczka tworzy podglądy WebP eksportowanych zdjęć albo całego folderu. Osobno zapisuje zaznaczenie i gwiazdki z katalogu Lightrooma. Wszystko zostaje na wybranym dysku. Możesz pracować bez połączenia z internetem i bez konta w panelu strony.

[Pobierz wersję 1.8.8 dla Windows x64](https://github.com/olywas/lightroom-preview-generator/releases/tag/v1.8.8)

## Instalacja i aktualizacja do 1.8.8

Uruchom **PreviewGenerator-Setup-1.8.8-x64.exe** z wydania na GitHubie. Ten sam plik obsługuje nową instalację, aktualizację i naprawę. Możesz przejść od razu z pierwszego wydania HayFoto 0.1.0 lub Preview Generator 0.1.1 i 0.1.2. Stary aktualizator nie musi działać.

1. Uruchom instalator 1.8.8. Sprawdź folder i numer wykrytej wersji. Przy wtyczce dodanej ręcznie wybierz dotychczasowy folder z **Plik → Menedżer wtyczek**. Wskazanie nowej ścieżki oznacza osobną instalację.
2. Kliknij **Aktualizuj**. Dla tej samej wersji zobaczysz **Napraw**, a dla nowej instalacji **Zainstaluj**. Przy kolejnych aktualizacjach z podpisanego kanału wybierz **Biblioteka → Dodatki do wtyczki → Preview Generator – Sprawdź aktualizacje → Aktualizuj**. Ta zgoda wystarczy. Okno samo pobierze i sprawdzi pakiet.
3. Na prośbę instalatora zapisz pracę, dokończ generowanie podglądów i zamknij Lightroom Classic. Pozostaw okno instalatora otwarte. Wznowi pracę automatycznie. Możesz anulować przed podmianą plików. Po komunikacie **Zainstalowano wersję 1.8.8** otwórz Lightroom ponownie i sprawdź wersję w Menedżerze wtyczek.

W razie przerwania podmiany uruchom ponownie ten sam instalator. Po przerwaniu aktualizacji uruchomionej z wtyczki możesz użyć programu odzyskiwania opisanego niżej. Zachowaj folder kopii obok wtyczki oraz kod i ID z okna. Jeżeli wydanie zmieniło się po zatwierdzeniu, sprawdź aktualizacje ponownie. Instalator EXE nie ma podpisu Authenticode. Podpis CMS chroni paczki automatycznych aktualizacji.

## Podglądy przy oryginałach

Preset **Oryginały RAW + WebP** domyślnie ustawia **U źródła, bez kopii** i **Ten sam folder co oryginalne zdjęcia**. Po zmianie gwiazdek zaznacz jedno zdjęcie w tym folderze, naciśnij **Ctrl+Shift+E** i kliknij nazwę presetu. Sprawdź ustawienia i zachowaj dotychczasową nazwę folderu WebP. Kliknij **Eksportuj**, aby odświeżyć oceny.

Przy zmianie samych ocen generator odświeża `.previews-local/manifest-00000000000000000001.json` dla całego folderu. Wartość `lightroom.files` zawiera oceny poszczególnych zdjęć. Wcięcia i podziały wierszy dodawane są, gdy indeks po sformatowaniu mieści się w 8 MiB. Oryginały i aktualne WebP zostają na miejscu.

Instalator rozpoznaje i aktualizuje niezmieniony preset fabryczny. Własne pliki ustawień zachowuje. Stary tryb całego folderu z opcją **Wybierz folder później** otworzy się u źródła. Jeśli potrzebujesz kopii, wybierz jeden z trybów z kopiami i osobny folder docelowy.

W oknie Eksport wybierz **Preview Generator → U źródła, bez kopii**. Generator obejmie wszystkie obsługiwane zdjęcia z jednego folderu, również poza katalogiem Lightrooma. Oryginały pozostaną bez zmian. W polu **Folder WebP** zostaw `.previews-local` lub wpisz np. `.previews-local-studio`. Zmiana nazwy tworzy osobny zestaw.

### Jak sprawdzić liczby przy imporcie po selekcji AI

**Zdjęcia na dysku** obejmują obsługiwane RAW i JPEG bezpośrednio w folderze. W **Szczegółach** sprawdzisz liczbę plików, podfolderów, XMP i pozostałe rozszerzenia. Windows może ukrywać część elementów. **W katalogu** oznacza dopasowane oryginały z tego folderu. Gwiazdki obejmują wszystkie dopasowane zdjęcia z oceną od 1 do 5. Zaznaczenie do eksportu i flaga odrzucenia mają własne liczniki.

Domyślnie działa **Źródło AI → Auto z katalogu**. Jeśli odczyt folderu jest kompletny i Lightroom zawiera tylko część jego obsługiwanych zdjęć, wtyczka oznacza wszystkie dopasowane zdjęcia z katalogu jako wybrane przez AI, także te bez gwiazdek i poza bieżącym zaznaczeniem. Każde pozostałe zdjęcie otrzymuje `ai: false`. Flaga odrzucenia pozostaje osobnym polem Lightrooma. Przy pełnym imporcie wtyczka zachowuje wcześniejsze oznaczenia AI niezmienionych oryginałów. Starsze ustawienie **Nie określono** przechodzi na **Auto z katalogu**.

Jeśli częściowy import wynikał z innego powodu niż preselekcja, wybierz **Zachowaj oznaczenia**, aby wyłączyć automatyczne przypisywanie. Opcja **Import po preselekcji AI** oznacza jako zaakceptowane wszystkie zdjęcia z tego folderu w katalogu. Opcja **Użyj flag wyboru** korzysta z flag wyboru w Lightroomie. W trybie zachowania oznaczeń licznik AI może pokazywać kreskę, a wcześniejsze wartości pozostają w JSON dla niezmienionych plików.

Przykład. Folder ma 998 obsługiwanych zdjęć, 707 z nich zaimportowano po preselekcji, 334 mają gwiazdki, a jedno jest zaznaczone przy eksporcie. Przy takim odczycie **Auto z katalogu** da 707 oznaczeń AI, a generator u źródła przygotuje 998 WebP.

Na dysku sieciowym zaczekaj na zakończenie kopiowania i wybierz **Odśwież**, aby przeliczyć podsumowanie. Jeśli widzisz kod `LR_EXPORT_FOLDER_PATH_MISMATCH`, sprawdź, czy folder w Lightroomie i wszystkie oryginały są dostępne przez tę samą literę dysku lub tę samą ścieżkę sieciową. Po zmianie samych ocen wybierz **Eksportuj** z tym samym folderem WebP. Wtyczka zapisze zmiany w JSON i użyje dotychczasowych podglądów. Wybierz **Zachowaj oznaczenia**, jeśli przy okazji chcesz pozostawić dokładnie wcześniejszą selekcję AI.

W indeksie `files.<oryginał>.preview` wskazuje fizyczny plik WebP, a `display_names.<oryginał>` przechowuje nazwę do wyświetlenia, np. `IMG_0001.CR3__AI__3gw.webp`. Oznaczenia AI to `AI`, `POZA_AI` i `AI_NIEZNANE`. Alias może też zawierać oznaczenie odrzucenia i ocenę. Po zmianie ocen zmienia się alias w JSON, a fizyczna nazwa tego samego WebP zostaje użyta ponownie.

## Dodanie bez instalatora

1. Umieść cały gotowy folder `PreviewGenerator.lrplugin` w stałej lokalizacji. W środku powinny być m.in. `Info.lua` i `bin\PreviewGeneratorWorker.exe`. Folder źródłowy Lua z repozytorium nie zawiera generatora.
2. W Lightroom Classic wybierz **Plik → Menedżer wtyczek → Dodaj** (File → Plug-in Manager → Add). Wskaż **cały folder** `PreviewGenerator.lrplugin`. Lightroom będzie z niego korzystać, więc pozostaw go na miejscu. Link do pobrania służy wyłącznie do uzyskania plików.
3. Aby dodać również preset, przy zamkniętym Lightroomie skopiuj plik `ExportPresets\Oryginały RAW + WebP.lrtemplate` z wtyczki do `%APPDATA%\Adobe\Lightroom\Export Presets\Preview Generator`. Utwórz folder, jeżeli go brakuje. Zachowaj istniejący preset, jeśli masz taki sam. Bez tego kroku wciąż możesz wybrać cel **Preview Generator** u góry okna Eksportuj.

Użyj jednej metody. Aktualizując wtyczkę dodaną ręcznie, zachowaj jej dotychczasową ścieżkę.

## Instalacja z użyciem EXE

1. Zamknij Lightroom Classic i poczekaj na zakończenie generowania.
2. Uruchom `PreviewGenerator-Setup-1.8.8-x64.exe`. Instalator zawiera wtyczkę, generator oraz kodeki. Instalator i aktualizator wymagają systemowego .NET Framework 4.8.
3. Otwórz Lightroom Classic i wybierz **Plik → Eksportuj…**. Instalator dodaje preset do standardowego katalogu ustawień eksportu bieżącego użytkownika.

Wtyczka jest instalowana dla bieżącego użytkownika w `%APPDATA%\Adobe\Lightroom\Modules\PreviewGenerator.lrplugin`. Jeśli menu nie widać, otwórz **Plik → Menedżer wtyczek** (File → Plug-in Manager) i sprawdź, czy Preview Generator jest włączona. Jeśli jej brakuje, użyj **Dodaj** i wskaż cały folder `PreviewGenerator.lrplugin`. [Instrukcja Adobe](https://helpx.adobe.com/pl/lightroom-classic/desktop/export-photos/export-presets-settings-plug-ins.html)

## Opcjonalne kopiowanie wybranych oryginałów z WebP

1. Na próbę przygotuj osobny folder z czterema kopiami RAW lub JPEG. Zaznacz w Bibliotece dwie z nich. Naciśnij **Ctrl+Shift+E**.
2. U góry w **Eksportuj do** wybierz **Preview Generator**. Możesz też kliknąć nazwę presetu **Oryginały RAW + WebP**. Kwadrat obok nazwy dotyczy eksportu wielokrotnego. Post-Processing zostaw bez zmian.
3. W sekcji **Preview Generator** wybierz zakres. **Cały folder z kopiami** przygotuje cztery WebP, w tym zdjęcia odrzucone i spoza katalogu. **Zaznaczone z kopiami** przygotuje dwa WebP. W obu wariantach Lightroom skopiuje dwa oryginały. **Zatrzymaj przy odrzuconych** przerywa operację przed kopiowaniem, gdy w wybranym zakresie wykryje odrzucenie.
4. W trybie **Cały folder z kopiami** wybierz ustawienie **Źródło AI** według sposobu importu opisanego powyżej. **Auto z katalogu** działa na dopasowaniach z folderu, a Lightroom kopiuje bieżące zaznaczenie.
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
- Przy zgłoszeniu problemu dołącz kod i identyfikator z wyniku. Jeśli wynik zawiera przycisk **Pokaż raport**, użyj go do otwarcia raportu konkretnego zadania. Zobacz też [zapis zbiorczego raportu diagnostycznego](#diagnostyka-lokalna).

## Aktualizacja starej wtyczki i odzyskiwanie

- Gdy widzisz **Aktualizuj** i poprawną wersję źródłową, kliknij przycisk raz. Jeżeli wtyczka jest już w Lightroomie, a widzisz **Zainstaluj**, użyj **Wybierz folder** i wskaż jej katalog z Menedżera wtyczek. W razie błędu starego instalatora zamknij jego okno i uruchom 1.8.8.
- Stara nazwa **HayFoto.lrplugin** dotyczy 0.1.0. Instalator wykrywa ten folder także obok proponowanej lokalizacji **PreviewGenerator.lrplugin**. Ten drugi folder będzie docelowy. Jeśli oba już istnieją, sprawdź aktywną ścieżkę w Lightroomie. Instalator nie scala obu kopii.
- Instalator sprawdza zawartość, przenosi poprzedni katalog w całości do **PreviewGenerator-….previous** obok wtyczki i weryfikuje zachowaną kopię przed wstawieniem nowej wersji. **Otwórz kopię** pokazuje ten katalog po udanej aktualizacji. Kopia dotyczy wtyczki. Zdjęcia, katalog Lightrooma i presety zewnętrzne pozostają poza nią.
- Po przerwanej podmianie zamknij Lightroom, uruchom ten sam EXE i użyj wskazanego przez instalator folderu. Przywróci sprawdzoną wcześniejszą wersję i wznowi aktualizację albo potwierdzi kompletność już wstawionej wersji. Jeżeli pliki zostały zmienione i instalator nie może ich potwierdzić, zachowaj oba foldery oraz kod i ID z komunikatu. Nie usuwaj kopii ani dziennika.
- Przy standardowej instalacji w Modules instalator uzupełnia brakujący wpis Windows i preset. Po migracji ręcznej kopii spoza Modules wtyczka pozostaje przenośna. Gdy po zmianie nazwy brakuje jej na liście, wybierz **Plik → Menedżer wtyczek → Dodaj** i wskaż nowy folder **PreviewGenerator.lrplugin**. W oknie **Eksportuj do** wybierz **Preview Generator**. Preset znajduje się też w **ExportPresets**.

## Kolejne aktualizacje

Wybierz **Biblioteka → Dodatki do wtyczki → Preview Generator – Sprawdź aktualizacje (1.8.8)**. Numer w menu wskazuje wersję wczytaną przez Lightroom. Po sprawdzeniu pojawi się także wersja z publicznego kanału GitHuba. Jeśli pliki pochodzą z różnych wydań (`LR_UPDATE_VERSION_MISMATCH`), uruchom Lightroom ponownie i sprawdź folder w Menedżerze wtyczek. Błąd połączenia oznacza, że nie udało się potwierdzić dostępnej wersji. Skopiuj kod i ID do zgłoszenia. Przycisk raportu pojawia się, gdy moduł Windows zapisał raport.

Sprawdzanie aktualizacji nie wymaga zapisywania przez Lightroom pliku zlecenia. Odpowiedź programu i zlecenia generowania nadal wymagają dostępnego folderu tymczasowego. Po błędzie możesz ponowić próbę jeszcze tego samego dnia.

### Okno aktualizacji

Wybierz **Biblioteka → Dodatki do wtyczki → Preview Generator – Sprawdź aktualizacje (1.8.8)**. Jeśli jest nowsze wydanie, kliknij **Aktualizuj**. W oknie Windows zobaczysz liczbę pobranych bajtów, weryfikację podpisu, rozpakowanie i stan instalacji. Sprawdzanie raz dziennie jest opcjonalne i tylko powiadamia.

Zapisz pracę i zamknij Lightroom Classic, gdy pojawi się prośba. Poczekaj na zakończenie generowania podglądów. Aktualizator czeka do 24 godzin. Możesz anulować do chwili podmiany plików. Po komunikacie o sukcesie otwórz Lightroom ponownie. Nie musisz uruchamiać ponownie Windows.

- Po błędzie połączenia kliknij **Ponów**. Przy błędzie podmiany sprawdź, czy okno potwierdziło przywrócenie poprzedniej wersji. Zachowaj katalog `PreviewGenerator-….previous` obok wtyczki.
- Jeśli po przerwaniu instalacji brakuje menu, zamknij Lightroom. W Eksploratorze otwórz `%LOCALAPPDATA%\PreviewGeneratorUpdates` i kliknij dwukrotnie **PreviewGenerator-Recovery.exe**. Po przerwaniu podmiany program sprawdzi dziennik i odzyska pliki bez internetu. Jeśli instalacja odbywała się jednorazowym narzędziem przejściowym, uruchom ponownie to samo narzędzie.
- Gdy program nie potwierdzi odzyskania, zachowaj kopię oraz kod i ID z okna. W folderze stanu znajdziesz `apply-status.json`, `apply.log` i `update-events.jsonl`. Logi pozostają lokalnie. Sprawdź je przed przekazaniem wydawcy.



## Usunięcie lub przywrócenie

- **Instalacja przez EXE od 0.1.2**. Zamknij Lightroom. Na liście zainstalowanych aplikacji Windows wybierz **Preview Generator → Odinstaluj**. Pliki użytkownika, zmienione pliki i wcześniejsze kopie pozostają na dysku.
- **Ręcznie dodany folder**. Usuń wpis w Menedżerze wtyczek i po zamknięciu Lightrooma przenieś folder poza Modules. Samo dodanie folderu nie tworzy wpisu w aplikacjach Windows.
- **Przywrócenie 0.1.1**. Przy aktualizacji instalator zachowuje poprzednią kopię obok wtyczki jako `PreviewGenerator-….previous`. Sprawdź najpierw, czy masz właściwą kopię. Jeśli instalacja figuruje na liście aplikacji Windows, odinstaluj ją, aby usunąć wpis. Umieść kopię poprzedniej wersji w osobnym pustym katalogu pod nazwą `PreviewGenerator.lrplugin` i dodaj ją ręcznie. Nie zastępuj plików pozostawionych przez deinstalator.

Wersja 0.1.0 figuruje jako osobna wtyczka **HayFoto**. Jeśli dodano ją ręcznie, wybierz wyłącznie ten wpis w Menedżerze wtyczek i kliknij **Usuń**. Jeśli folder został już usunięty z Modules, uruchom Lightroom ponownie i sprawdź listę.

## Diagnostyka lokalna

Jeżeli masz zaznaczone zdjęcie, a Lightroom przekazuje pustą listę do eksportu u źródła, wtyczka ponownie sprawdza zaznaczenie z zatwierdzonego okna. Może użyć go tylko raz, w ciągu dwóch minut. Przy zmianie wyboru, wykrytym filtrze lub braku potwierdzenia zatrzyma eksport. Otwórz ponownie okno eksportu, sprawdź folder i poczekaj na liczniki.

Raport rozdziela ostatni błąd Lightrooma i silnika. Zawiera opis i podpowiedź po polsku, liczbę zdjęć przekazanych do eksportu, ustawienia kolizji oraz wersję Lightrooma, jeśli jest dostępna. Dla ścieżek źródła i celu zapisuje m.in. długość, liczbę poziomów, znaki spoza ASCII i rodzaj zapisu. Litera dysku może oznaczać także dysk sieciowy. Jeśli wystąpi wyjątek SDK, wtyczka próbuje określić jego kategorię i numer wiersza skryptu. Treść wyjątku i nazwy folderów są pomijane.

1. Otwórz **Plik → Menedżer wtyczek → Preview Generator → Diagnostyka → Zapisz raport diagnostyczny**.
2. Eksplorator wskaże plik `%LOCALAPPDATA%\PreviewGenerator\Reports\diagnostics-ID.json`. To jeden raport z ostatnimi błędami, kodami Windows, czasami operacji i ostatnim dostępnym stanem zadań, w tym zgłoszeniem anulowania.
3. Do zgłoszenia dołącz kod i identyfikator wystąpienia z okna błędu. Przejrzyj plik i udostępnij go ręcznie. Raport nie zawiera zdjęć ani ich nazw i ścieżek. Wtyczka nie wysyła go automatycznie.

Generator zachowuje do sześciu swoich raportów, po maksymalnie 4 MiB. Jeśli potrzebujesz pliku na później, skopiuj go poza folder `Reports`.

**Gdy postęp stoi.** Jeśli Lightroom odpowiada, możesz zapisać raport także podczas trwającej pracy. Jeżeli chcesz zatrzymać zadanie, użyj anulowania w Lightroomie. Wtyczka informuje, gdy nadal czeka na potwierdzenie zatrzymania. Podczas pracy generator próbuje aktualizować `running-ID.json` co dwie sekundy, a po zakończeniu zapisuje `job-ID.json`. Po awarii może pozostać ostatni zapis stanu. Sprawdź jego datę.

Jeśli interfejs Lightrooma jest niedostępny, otwórz `%LOCALAPPDATA%\PreviewGenerator\Logs` bezpośrednio w Eksploratorze. Otworzą go też **Otwórz logi** w eksporcie oraz **Pokaż folder diagnostyki** w Menedżerze wtyczek i menu Biblioteki. Dopasuj `running-ID.json` lub `job-ID.json` do `lightroom-….jsonl` według czasu i identyfikatora błędu. Przekierowanie profilu Windows może rozdzielić oba rodzaje plików.

**Błędy zapisu**

- `LR_DESTINATION_LOCKED` (Win32 32 lub 33). Zamknij otwarty indeks lub podgląd i poczekaj, aż inne zadanie skończy korzystać z tego samego zestawu. Potem ponów generowanie. Generator może ponowić próbę przy krótkiej blokadzie. Trwała blokada wciąż może zatrzymać zapis.
- `LR_DESTINATION_ACCESS_DENIED` (Win32 5). Ten kod może pojawić się również przy otwartym pliku, np. podczas zastępowania indeksu na udziale sieciowym. Zamknij plik i spróbuj ponownie. Jeśli błąd wróci, sprawdź, czy na bieżącym koncie możesz utworzyć osobny plik próbny i zmienić jego nazwę w folderze docelowym.
- `LR_DESTINATION_FULL` lub `LR_DESTINATION_WRITE_FAILED`. Sprawdź wolne miejsce, limit miejsca na udziale, połączenie z dyskiem i możliwość zapisu. Zachowaj istniejący zestaw zdjęć i podglądów.

Silnik zachowuje do 256 lokalnych zapisów po 16 KiB, a wtyczka do czterech segmentów logu po 64 KiB. Gdy pojawi się `LR_WORKER_TEMP_PATH_WRITE_FAILED`, sprawdź dostęp i wolne miejsce w katalogu tymczasowym Windows. Zachowaj raport, kod i identyfikator zdarzenia.
