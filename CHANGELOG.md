# Historia zmian

## 1.8.8 · 16 grudnia 2026

- Eksport WebP u źródła pomija renderowanie oryginałów i chroni zaznaczenie przed pominięciem podczas planowania nazw. Gdy Lightroom zwróci pustą listę, wtyczka sprawdza, czy nadal aktywny jest ten sam wybór z zatwierdzonego okna. Przy niejednoznacznym wyborze zatrzymuje eksport i podaje dokładniejszy kod.
- Raport pokazuje wersję Lightrooma, liczniki eksportu, cechy ścieżek i kategorię wyjątku SDK, jeśli są dostępne. Osobno opisuje ostatni błąd Lightrooma i silnika wraz z dalszym krokiem. Nazwy klientów i pełne ścieżki pozostają poza raportem.
- Gdy zabraknie miejsca w limicie raportów tymczasowych Lightrooma, silnik usuwa najstarsze rozpoznane raporty tego typu. Raporty wewnątrz folderów sesji pozostają chronione.

## 1.8.7 · 16 grudnia 2026

- Generator ponawia zapis przy przejściowej blokadzie. Przy ponowieniu zmiany nazwy pliku sprawdza jego tożsamość i zawartość. Przy zastępowaniu otwartego indeksu na udziale sieciowym Windows może zwrócić kod 5 zamiast kodu blokady. Generator osobno sprawdza, czy plik jest zablokowany.
- Seria kolejnych błędów zapisu WebP przerywa zadanie. Potwierdzona odmowa dostępu lub pełny dysk przerywa je wcześniej. Niekompletny zestaw u źródła nie zastępuje poprzedniego indeksu.
- **Zapisz raport diagnostyczny** w Menedżerze wtyczek zbiera do jednego pliku JSON ostatnie błędy, kody Windows, czasy operacji i ostatni dostępny stan zadań. Program zachowuje do sześciu swoich raportów `Reports/diagnostics-ID.json`, po maksymalnie 4 MiB. Udostępnienie jest ręczne.
- Lightroom pokazuje, gdy od dłuższego czasu nie ma postępu lub generator nadal zatrzymuje zadanie. W trakcie pracy generator aktualizuje lokalny zapis stanu, który może pozostać dostępny po awarii.
- Preset **Oryginały RAW + WebP** używa opcji **Ten sam folder co oryginalne zdjęcia**. Także przy ponownym eksporcie u źródła Lightroom otrzymuje folder zdjęć, bez pytania o katalog tymczasowy. Kopie wymagają wyboru trybu z kopiami.
- Instalator odświeża niezmieniony preset fabryczny. Wtyczka rozpoznaje również stare ustawienie całego folderu z wyborem miejsca później. Po zmianie samych gwiazdek aktualizuje jeden czytelny indeks JSON i zachowuje gotowe WebP.
- Podczas eksportu generator przekazuje kolejne liczniki WebP i odbiera anulowanie bez czekania na koniec całego zadania.
- Przy przerwaniu przed zapisem indeksu generator zachowuje poprzedni zestaw i próbuje usunąć nowe pliki tej operacji u źródła. Po zapisaniu indeksu kończy weryfikację wyniku.
- Indeks Lightrooma zawiera źródło preselekcji `ai_source` oraz liczniki w `summary`. Łączny zakres AI i gwiazdek liczy każde zdjęcie raz. Czytelny JSON ma wcięcia do limitu 8 MiB. Zmiana ocen nie wymaga ponownego kodowania niezmienionych WebP.

## 1.8.5 · 15 grudnia 2026

- Tryb **U źródła, bez kopii** pokazuje własny postęp. Usunięto przyczynę błędu `configureProgress` przy eksporcie bez renderowania. Zapis kopii nadal korzysta z postępu Lightrooma.
- **W katalogu** i **Preselekcja AI** mają osobne znaczenia. Przy preselekcji na podstawie importu panel wskazuje źródło liczby. Nazwy angielskie to **In catalog** i **AI shortlist**.
- Pierwsze wydanie ogólne po wersjach próbnych zawiera także opisane niżej zmiany dotyczące eksportu, odświeżania ocen, instalatora i aktualizacji.


## 1.8.4 · Kandydat lokalny

- **Selekcja AI → Auto z katalogu** przy kompletnym odczycie częściowego importu oznacza jako wybrane wszystkie dopasowane zdjęcia z folderu obecne w Lightroomie. Przy pełnym imporcie zachowuje wcześniejsze oznaczenia AI dla niezmienionych oryginałów. Opcja **Zachowaj oznaczenia** wyłącza automatyczne przypisywanie także przy częściowym imporcie.
- **U źródła, bez kopii** tworzy WebP dla wszystkich obsługiwanych zdjęć w folderze. Indeks oddzielnie przechowuje wybór AI, gwiazdki, flagi Lightrooma i zaznaczenie do eksportu.
- Indeks ma mapę `display_names` z czytelnymi nazwami podglądów, np. `IMG_0001.CR3__AI__3gw.webp`. Fizyczne nazwy z `files.<oryginał>.preview` są nadal odnośnikami do plików. Po zmianie samych ocen ponowny zapis uaktualnia indeks i wykorzystuje istniejące WebP.

## 1.8.3 · Kandydat lokalny

- Okno eksportu rozdziela elementy folderu, obsługiwane zdjęcia, dopasowania w Lightroomie, zaznaczenie, gwiazdki i odrzucenia.
- Po imporcie tylko wybranych kadrów można jednym kliknięciem potwierdzić ich liczbę jako selekcję AI. Ponowne generowanie u źródła z opcją **Zachowaj oznaczenia** utrzymuje poprzednie oznaczenia dla niezmienionych oryginałów.
- Przy zmianie zawartości folderu podczas odczytu wtyczka prosi o odświeżenie. Rozbieżne ścieżki do katalogu i oryginałów mają osobny komunikat.

## 1.8.2 · Kandydat lokalny

- Instalator obsługuje pierwsze wydanie HayFoto 0.1.0 i wersje 0.1.1 oraz 0.1.2 bez osobnego pliku wersji.
- Przed podmianą instalator zapisuje stan operacji i sprawdza poprzednią zawartość. Po aktualizacji przycisk **Otwórz kopię** prowadzi do zachowanego katalogu.
- Przy przerwaniu podmiany można ponowić próbę lub uruchomić ten sam EXE. Instalator rozpoznaje również stary folder chwilowo przeniesiony do kopii. Jeśli pliki się zmieniły, zachowuje je do sprawdzenia.
- Po migracji w standardowym folderze Modules instalator uzupełnia brakujący wpis Windows i preset eksportu. Zachowuje własny preset użytkownika.

## 1.8.1 · Kandydat lokalny

- Instalator rozpoznaje 0.1.1 oraz 0.1.2 z oryginalnym `Info.lua`. W starszych wydaniach brakowało osobnego pliku z numerem wersji. Instalator weryfikuje tożsamość wtyczki przed aktualizacją i przed przywróceniem kopii.
- Okno instalacji, naprawy i aktualizacji ma wygląd Windows 11. Długa ścieżka zawija się, a wybór katalogu korzysta z systemowego okna Windows.
- W nowej konfiguracji eksportu domyślną opcją jest **U źródła, bez kopii**. Podglądy i jeden indeks powstają w `.previews-local` przy oryginałach. Istniejące ustawienia użytkownika pozostają bez zmian. Dołączony preset **Oryginały RAW + WebP** służy do eksportu kopii.

## 1.8.0 · Kandydat lokalny

- Jedno okno Windows do pierwszej instalacji, aktualizacji i naprawy. Pokazuje wersje, folder wtyczki, postęp i wynik.
- Po zakończeniu Lightrooma i generatora okno automatycznie wznawia pracę. Podczas pobierania i rozpakowywania pasek pokazuje postęp w bajtach.
- Instalator sprawdza pakiet przed podmianą, zachowuje poprzednią wersję i rozpoznaje przerwaną operację. Po zmianie wydania wymaga nowej zgody.
- Pierwsza instalacja informuje o zachowaniu istniejącego presetu. Błąd zapisu presetu pozwala ponowić próbę po bezpiecznym wycofaniu zmian.

## 1.7.0 · Kandydat lokalny

- Natywne okno aktualizacji pokazuje postęp pobierania w bajtach, weryfikację i oczekiwanie na zamknięcie Lightrooma. Można anulować do podmiany oraz ponowić próbę po błędzie.
- Po przerwaniu podmiany dostępne jest odzyskiwanie offline poza folderem wtyczki. Osobny dziennik aktualizacji zapisuje kod i ID błędu. Okno potwierdza przywrócenie dopiero po weryfikacji.
- Bez automatycznego zamykania Lightrooma, usługi w tle i restartu systemu.

## 1.6.0 · Kandydat lokalny

- Jedno potwierdzenie w Lightroomie pobiera i weryfikuje pełną paczkę. Podmiana odbywa się po zwykłym zamknięciu programu.
- Poprzedni folder zostaje jako kopia. Wtyczka rozróżnia instalację oczekującą, aktualną wersję i błąd. Ponowna kontrola podczas oczekiwania nie pobiera plików po raz drugi.
- Naprawa komunikacji z procesem Windows przy różnych ścieżkach TEMP. Przejście ze starszego klienta wymaga jednokrotnego uruchomienia wersji przejściowej lub instalacji pełnego wydania.
- Podglądy przy oryginałach i oznaczenia selekcji zgodnie z opisem w dokumentacji wtyczki.

## 1.5.0 · Wydanie testowe

- Panel w górnej części okna Eksportuj, osobne liczniki i regulacja jakości WebP.
- Domyślnie cały folder źródłowy, wraz z odrzuconymi i zdjęciami poza katalogiem. Opcja ograniczenia do zaznaczenia i blokada odrzuconych.
- Jeden indeks z ocenami i znanymi flagami. Sprawdzenie powiązań oraz sum WebP przed komunikatem sukcesu.
- Diagnostyka lokalna z czasami operacji i ręcznym dostępem do raportów.

## 0.1.4 · Wydanie testowe

- Usunięto krok, który po udanym zapisie RAW mógł zatrzymać generator błędem LR_WORKER_JOB_MOVE_FAILED.
- Po zapisaniu wszystkich oryginałów można ponowić samo generowanie WebP. Komunikat błędu mieści dłuższy opis.
- Nowy zestaw zawiera WebP i jeden indeks JSON z ocenami i zaznaczeniem. Zachowano odczyt starszych zestawów i pliki XMP Adobe.
- Instalator dodaje preset eksportu w profilu użytkownika i zachowuje własne presety fotografów.
- Testy izolowane obejmują oryginał CR3, obsługę błędu i 707 podglądów z 990 plików. Próba w interfejsie Adobe pozostaje otwarta.

## 0.1.3 · Wydanie testowe

- W menu widać numer wczytanej wersji. Sprawdzanie aktualizacji z GitHuba omija zapis zlecenia przez Lua i pokazuje obie wersje po weryfikacji podpisu.
- Dokładniejsze kody określają etap błędu. Identyfikator w oknie aktualizacji odpowiada identyfikatorowi w raporcie.
- Preset **Oryginały RAW + WebP** tworzy podglądy dla ukończonego eksportu. Dotychczasowy generator całego folderu pokazuje osobno liczbę plików na dysku, obsługiwanych, ocenionych i zaznaczonych.
- Próby w izolacji objęły instalację, aktualizator, usuwanie i 707 podglądów z 990 zdjęć. Weryfikacja presetu w Lightroom Classic pozostaje otwarta.

## 0.1.2 · Wydanie testowe

- Aktualizacje w publicznej wersji działają bez uruchamiania skryptów PowerShell. Moduł nadal sprawdza podpis wykazu, wersję, rozmiar i skrót instalatora.
- Instalator odróżnia Lightroom Classic od pracującego generatora. Po zamknięciu programu można ponowić sprawdzenie lub anulować instalację.
- Instalacja przez EXE dodaje wpis w aplikacjach Windows. Odinstalowanie zachowuje zmienione pliki i kopie poprzednich wersji.
- Raport rozróżnia m.in. brak plików, błąd startu i przekroczenie czasu. Jeśli moduł nie nadał identyfikatora zdarzenia, raport używa identyfikatora zlecenia.

## 0.1.1 · Wydanie testowe

- Wtyczka i instalator noszą nazwę Preview Generator.
- Nowe sesje wykorzystują folder `.previews-local`. Istniejące zestawy zachowują swój katalog.
- Wydanie pobiera nowszy instalator po potwierdzeniu i sprawdza jego zgodność z podpisanym manifestem.
- Weryfikacja aktualizacji uwzględnia ścieżkę ręcznie dodanej wtyczki.
- Testy korzystają z syntetycznych zdjęć i działają niezależnie od strony internetowej.

## 0.1.0 · Próba lokalna

- Podglądy JPEG i RAW w WebP, osobne zaznaczenie i oceny 0–5.
- Wznawianie pracy, lista nieudanych plików i raport diagnostyczny.
- Instalator Windows x64 i gotowy folder do dodania w menedżerze wtyczek.
