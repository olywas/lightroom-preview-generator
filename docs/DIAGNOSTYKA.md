# Kody diagnostyczne Preview Generatora

W komunikacie skopiuj **kod oraz ID wystąpienia**. W Lightroom Classic wybierz **Plik → Menedżer wtyczek → Preview Generator → Diagnostyka → Zapisz raport diagnostyczny**. W raporcie JSON wyszukaj ID albo ostatnią próbę. Zacznij od głównego kodu, a potem sprawdź wpisy z tym samym ID. Jeśli raport nie powstał, użyj **Pokaż folder diagnostyki** i zachowaj kod z komunikatu. Raporty są zapisywane lokalnie i udostępnia się je ręcznie. [Instrukcja diagnostyki lokalnej](../integrations/lightroom/README.md#diagnostyka-lokalna)

- `last_export` opisuje ostatnią widoczną próbę. Może być zakończona, anulowana lub jeszcze bez końcowego wyniku. `last_incident` wskazuje ostatni rozpoznany błąd eksportu, także gdy nowsza próba się udała.
- `statistics.exports` liczy próby eksportu według ID, bez aktualizacji. `statistics.failure_groups` pokazuje do dziesięciu najczęściej wykrywanych przyczyn. Statystyki obejmują zdarzenia zachowane w raporcie.
- `errors` zawiera błędy silnika, a `communication_details` błędy przekazywania plików między Lightroomem a generatorem. Jeśli są dostępne, sprawdź w nich `stage`, `role`, `operation`, `reason` i `os_code`. Pole `terminal` wskazuje błąd kończący pracę, a `attempts` i `wait_ms` pokazują próby i czas oczekiwania przy ponawianiu.

- [Folder, katalog i wybór zdjęć](#folder-katalog-i-wybór-zdjęć)
- [Zapis WebP i indeksu](#zapis-webp-i-indeksu)
- [Zlecenie, folder tymczasowy i raport](#zlecenie-folder-tymczasowy-i-raport)
- [Odczyt zdjęć i konwersja](#odczyt-zdjęć-i-konwersja)
- [Aktualizacja, instalacja i odinstalowanie](#aktualizacja-instalacja-i-odinstalowanie)
- [Stany, potwierdzenia i ostrzeżenia](#stany-potwierdzenia-i-ostrzeżenia)
- [Kontrole przygotowania](#kontrole-przygotowania)

## Folder, katalog i wybór zdjęć

Eksport u źródła korzysta z jednego folderu oryginałów i obejmuje jego obsługiwane pliki, również poza katalogiem Lightrooma. Jeśli sesja lub folder nie zgadzają się z odczytem, otwórz **Eksport**, sprawdź pole **Zapis** i kliknij **Odśwież**.

| Kod | Znaczenie i bezpieczny następny krok |
| --- | --- |
| `LR_EXPORT_SOURCE_UNVERIFIED` | Wtyczka nie mogła potwierdzić źródła. Sprawdź szczegółowy wpis `LR_EXPORT_SOURCE_…` dla tego samego ID. Ponownie wybierz oryginał z właściwego folderu i odśwież eksport. |
| `LR_EXPORT_SOURCE_REVERIFY_FAILED` | Ponowny odczyt folderu i zaznaczenia nie dostarczył danych potrzebnych do potwierdzenia źródła. Sprawdź wskazany razem z nim kod odczytu i odśwież eksport. |
| `LR_EXPORT_SOURCE_EMPTY_SESSION_NO_TICKET` | Lightroom przekazał pustą sesję, a wtyczka nie ma potwierdzonego odczytu do jej odzyskania. Otwórz okno eksportu po zaznaczeniu oryginału i zaczekaj na podsumowanie. |
| `LR_EXPORT_SOURCE_FILTERED` | Filtr eksportu uniemożliwił ponowne potwierdzenie źródła. Sprawdź filtry w oknie eksportu i ponów próbę. |
| `LR_EXPORT_SOURCE_NO_ACTIVE` | Brak aktywnego zdjęcia wymaganego do potwierdzenia źródła. Kliknij oryginał z właściwego folderu. |
| `LR_EXPORT_SOURCE_SELECTION_INCOMPLETE` | Sesja nie przekazała całej listy potrzebnej do weryfikacji. Wybierz zdjęcia ponownie i otwórz eksport. |
| `LR_EXPORT_SOURCE_CATALOG_MISMATCH`, `LR_EXPORT_FOLDER_PATH_MISMATCH` | Katalog sesji różni się od aktywnego katalogu lub ścieżka oryginału od ścieżki folderu Lightrooma. Otwórz właściwy katalog i sprawdź, czy folder oraz oryginały używają tej samej litery dysku albo tej samej ścieżki sieciowej. |
| `LR_EXPORT_SOURCE_CHANGED`, `LR_SELECTION_CHANGED` | Podczas sprawdzania zmieniły się źródło lub zaznaczenie. Ustal docelowy zakres i odśwież odczyt. W raporcie mogą pojawić się węższe przyczyny. |
| `LR_EXPORT_SOURCE_PREVIEW_DIRECTORY_CHANGED`, `LR_EXPORT_SOURCE_FOLDER_CHANGED` | Zmieniła się nazwa podfolderu WebP albo folder oryginałów. Sprawdź, do której sesji i którego zestawu mają trafić podglądy, po czym odśwież. |
| `LR_EXPORT_SOURCE_DISK_COUNT_CHANGED`, `LR_EXPORT_SOURCE_DISK_MEMBERS_CHANGED` | Zmieniła się liczba plików na dysku lub ich skład. Poczekaj na zakończenie kopiowania i odśwież. Skład może się zmienić przy tej samej liczbie zdjęć. |
| `LR_EXPORT_SOURCE_CATALOG_MEMBERS_CHANGED` | Zmieniła się lista zdjęć z tego folderu w katalogu Lightrooma. Sprawdź ostatnie importy lub usunięcia i odśwież. |
| `LR_EXPORT_SOURCE_SELECTION_COUNT_CHANGED`, `LR_EXPORT_SOURCE_SELECTION_MEMBERS_CHANGED`, `LR_EXPORT_SOURCE_ACTIVE_PHOTO_CHANGED`, `LR_EXPORT_SOURCE_SELECTION_PATH_CHANGED` | Zmieniła się odpowiednio liczba zaznaczonych zdjęć, skład zaznaczenia, aktywne zdjęcie lub ścieżka zaznaczonego oryginału. Wybierz zdjęcia ponownie i sprawdź folder w oknie eksportu. |
| `LR_EXPORT_SOURCE_TICKET_NOT_READY`, `LR_EXPORT_SOURCE_TICKET_PENDING`, `LR_EXPORT_SOURCE_TICKET_EXPIRED`, `LR_EXPORT_SOURCE_TICKET_UNKNOWN`, `LR_EXPORT_SOURCE_TICKET_REUSED` | Potwierdzenie źródła jest niepełne, trwa, wygasło, nie jest rozpoznane albo zostało już użyte. Zaczekaj na aktualne liczniki. Gdy eksport jest zatrzymany, otwórz okno ponownie i kliknij **Odśwież**. |
| `LR_EXPORT_FOLDER_METADATA_FAILED`, `LR_EXPORT_METADATA_UNAVAILABLE` | Nie udało się odczytać metadanych folderu lub zdjęć potrzebnych przy eksporcie. Sprawdź dostępność źródła w Lightroomie i powtórz odczyt. |
| `LR_EXPORT_FLAGS_UNKNOWN` | W trybie **Użyj flag wyboru** Lightroom nie zwrócił wszystkich flag niezbędnych do tego eksportu. Sprawdź oznaczenia w Bibliotece i ponów. |
| `LR_EXPORT_STATS_FOLDER_UNAVAILABLE`, `LR_EXPORT_STATS_FOLDER_SCAN_FAILED`, `LR_EXPORT_STATS_ENTRIES_SCAN_FAILED` | Folder jest niedostępny albo nie udało się odczytać listy jego elementów. Otwórz ten folder w Eksploratorze i po przywróceniu dostępu kliknij **Odśwież**. |
| `LR_EXPORT_STATS_ENTRIES_CHANGED` | Zawartość folderu zmieniła się w trakcie odczytu liczników. Poczekaj na zakończenie kopiowania i odśwież. |
| `LR_EXPORT_STATS_CATALOG_FOLDER_FAILED`, `LR_EXPORT_STATS_CATALOG_METADATA_FAILED`, `LR_EXPORT_STATS_CATALOG_METADATA_INCOMPLETE` | Lightroom nie zwrócił listy zdjęć z folderu albo zwrócił brakujące lub niedostępne metadane. Sprawdź folder w aktywnym katalogu i odśwież. |
| `LR_EXPORT_STATS_CATALOG_FILE_MISSING` | Zdjęcie z katalogu nie odpowiada plikowi w odczytanym folderze. Sprawdź brakujące zdjęcia i ścieżki w Lightroomie. |
| `LR_EXPORT_STATS_SELECTION_READ_FAILED`, `LR_EXPORT_STATS_SELECTION_METADATA_INCOMPLETE`, `LR_SELECTION_READ_FAILED` | Nie udało się odczytać zaznaczenia lub brakuje metadanych wybranych zdjęć. Wybierz oryginały ponownie i odśwież odczyt. |
| `LR_SELECTION_EMPTY`, `LR_JOB_SELECTION`, `LR_SELECTION_MODE` | Zlecenie ma pusty lub nieprawidłowy wybór zdjęć albo tryb selekcji. Wybierz oryginały z jednego folderu i uruchom właściwe polecenie z menu. |
| `LR_SELECTION_MIXED_FOLDERS`, `LR_SELECTION_VIRTUAL_COPY` | Zaznaczenie pochodzi z kilku folderów lub zawiera kopię wirtualną. Wybierz oryginały z jednego folderu. |
| `LR_SELECTION_DUPLICATE_NAME`, `LR_SELECTION_NAMES` | Nazwy są niejednoznaczne albo lista nazw nie zgadza się z folderem. Sprawdź nazwy, również różnice wyłącznie w wielkości liter, i odśwież. |
| `LR_SELECTION_INVALID_PATH`, `LR_SELECTION_SOURCE_MISSING`, `LR_SELECTION_SOURCE_UNSUPPORTED` | Ścieżka jest nieprawidłowa, oryginału nie można znaleźć albo typ pliku jest nieobsługiwany. Sprawdź dostępność i wybierz obsługiwany oryginał. |
| `LR_SELECTION_INVALID_RATING`, `LR_SELECTION_RATING` | Odczytano niepoprawną ocenę. Sprawdź zdjęcie w Lightroomie i ponów odczyt. |
| `LR_SELECTION_FOLDER_UNAVAILABLE`, `LR_SELECTION_FOLDER_SCAN_FAILED` | Nie udało się otworzyć lub odczytać folderu zaznaczenia. Sprawdź, czy widać go w Eksploratorze, i ponów polecenie. |
| `LR_SELECTION_MISSING`, `LR_SELECTION_STALE`, `LR_SELECTION_DAMAGED` | Brakuje zapisanego zestawu, zestaw się zmienił albo jego spis jest uszkodzony. Wygeneruj podglądy ponownie. Przy uszkodzeniu zachowaj poprzedni folder i wybierz nową nazwę folderu WebP. |
| `LR_SOURCE_EMPTY` | Folder nie zawiera obsługiwanych zdjęć. Wybierz inny folder. |
| `LR_SOURCE_REVIEW_STALE` | Po wyświetleniu kontroli zmieniły się zdjęcia lub indeks. Odśwież i sprawdź zmiany ponownie przed ich potwierdzeniem. |
| `LR_SOURCE_SET_MISMATCH`, `LR_EXPORT_SET_CONFLICT` | Brak wspólnych, niezmienionych oryginałów albo w miejscu zapisu jest inny zestaw. Zachowaj istniejący zestaw. Dla tej sesji wybierz osobną nazwę folderu WebP. |
| `LR_EXPORT_FILE_UNAVAILABLE`, `LR_EXPORT_OUTPUT_MISSING`, `LR_EXPORT_NO_OUTPUT` | Nie można potwierdzić pliku lub wyjścia wymaganego przez eksport, albo Lightroom nie oddał plików. Powtórz eksport po sprawdzeniu dostępności źródła i folderu wyniku. |
| `LR_EXPORT_RENDER_INTERRUPTED`, `LR_EXPORT_RENDER_PARTIAL`, `LR_EXPORT_SKIP_RENDER_FAILED` | Lightroom przerwał renderowanie, zwrócił część wyników lub nie pozwolił wtyczce pominąć renderowania w trybie u źródła. Otwórz ponownie okno eksportu i uruchom polecenie z właściwym presetem. |

## Zapis WebP i indeksu

W raporcie sprawdź też operację i jej etap. Zapis pliku roboczego, zmiana nazwy WebP, publikacja folderu i zastąpienie indeksu mają różne przyczyny oraz kroki naprawy. Zachowaj istniejący indeks i podglądy WebP. Na udziale sieciowym sprawdź dokładnie ten folder i tę samą ścieżkę, których używa Lightroom.

| Kod | Znaczenie i bezpieczny następny krok |
| --- | --- |
| `LR_DESTINATION_WRITE_FAILED`, `KADR_OUTPUT_WRITE`, `LR_SELECTION_WRITE` | Nie udało się zapisać wyniku. Sam kod nie rozstrzyga przyczyny. Sprawdź etap, szczegółowy kod i numer systemowy w raporcie. Przy błędzie selekcji sprawdź też zapis istniejącego indeksu. |
| `LR_DESTINATION_ACCESS_DENIED` | System odmówił operacji zapisu. Sprawdź uprawnienia do konkretnego folderu, w tym dostęp do udziału. |
| `LR_DESTINATION_FULL` | System zgłosił brak miejsca lub przekroczenie limitu zapisu. Sprawdź `reason` oraz wolne miejsce i limit na docelowym dysku albo udziale. |
| `LR_DESTINATION_LOCKED`, `LR_STAGED_WRITE_LOCKED` | System zgłosił konflikt dostępu w miejscu zapisu. Drugi kod dotyczy zapisu pliku roboczego. Zamknij aplikację korzystającą z tego zestawu i ponów. |
| `LR_FILE_RENAME_LOCKED`, `LR_GALLERY_RENAME_LOCKED`, `LR_GALLERY_RENAME_DENIED` | Zablokowano zmianę nazwy pliku lub folderu podglądów, albo system odmówił zmiany nazwy folderu. Przy blokadzie zamknij aplikację korzystającą z miejsca zapisu. Przy odmowie sprawdź prawo do zmiany nazwy folderu. |
| `LR_INDEX_IN_USE`, `LR_INDEX_READ_LOCKED`, `LR_INDEX_RENAME_LOCKED`, `LR_INDEX_RENAME_DENIED` | Indeks jest używany, zablokowano jego odczyt lub podmianę, albo system odmówił podmiany. Zamknij program korzystający z JSON. Przy odmowie sprawdź prawo do zastąpienia pliku w tym folderze. |
| `LR_INDEX_CHANGED` | Indeks zmienił się podczas pracy. Zakończ równoległą pracę na tym zestawie, sprawdź obecny indeks i ponów eksport. |
| `LR_EXPORT_DESTINATION_BUSY`, `KADR_SESSION_BUSY` | Inna operacja wtyczki lub generatora korzysta z tego samego zestawu. Zaczekaj na jej zakończenie. |
| `LR_OUTPUT_OVERLAP`, `LR_OUTPUT_FOREIGN`, `KADR_OUTPUT_UNSAFE` | Miejsce wyniku nakłada się na chroniony obszar lub zawiera obce pliki, albo nie przeszło sprawdzenia bezpieczeństwa. Użyj domyślnego podfolderu lub wybierz nowy, dozwolony folder. |
| `LR_OUTPUT_NAME`, `LR_EXPORT_PREVIEW_DIRECTORY_INVALID` | Niedozwolona nazwa podfolderu. Użyj `.previews-local` lub `.previews-local-` z przyrostkiem do 32 małych liter ASCII, cyfr, łączników i podkreśleń, zaczynając od litery lub cyfry. |
| `LR_OUTPUT_UNVERIFIED`, `KADR_OUTPUT_VERIFY` | Nie udało się sprawdzić zapisanych podglądów lub wyniku zapisu. Przywróć dostęp do folderu i ponów generowanie. |
| `LR_PREVIEW_MAPPING_MISMATCH`, `KADR_MANIFEST_INVALID` | Indeks nie przeszedł sprawdzenia formatu lub powiązania oryginału z WebP. Zachowaj bieżące pliki i wygeneruj zestaw w osobnym podfolderze. |
| `LR_STAGE_CLEANUP_FAILED`, `LR_SOURCE_CANCEL_CLEANUP` | Generator nie mógł usunąć własnych plików roboczych podczas sprzątania lub po anulowaniu. Zachowaj raport i folder do sprawdzenia. |

Najczęstsze rozróżnienia w polu `reason` to `sharing_violation` (blokada współdzielenia), `access_denied` (odmowa dostępu), `write_protected` (ochrona przed zapisem), `disk_full` (brak miejsca), `quota_exceeded` (przekroczony limit), `network_unavailable` (sieć lub udział niedostępne), `timed_out` (przekroczony czas) i `changed` (zmieniony indeks). Ogólne `io_error` oznacza, że dostępne dane nie pozwoliły ustalić węższej przyczyny. Sprawdź, czy `operation` dotyczyło tworzenia pliku roboczego, odczytu indeksu, podmiany pliku lub folderu.

## Zlecenie, folder tymczasowy i raport

Przed generowaniem Lightroom zapisuje plik zlecenia w folderze tymczasowym Windows. Generator odczytuje zlecenie i zapisuje tam odpowiedź. To osobne operacje od publikacji WebP i JSON przy oryginałach. Jeśli raport podaje `luaErrno` lub numer systemowy, dołącz go razem z kodem i ID. Zachowaj istniejące pliki nawet przy zgłoszeniu kolizji.

W szczegółach wtyczki `ioRole` oznacza rolę pliku (1 zlecenie, 2 zatrzymanie, 3 dziennik, 4 odpowiedź, 5 postęp, 6 lista zdjęć bez podglądu). `ioOperation` rozróżnia otwarcie (1), zapis (2), opróżnienie bufora (3), zamknięcie (4), odczyt kontrolny (5), kolizję (6) i przygotowanie dziennika (7). `ioFailureKind` odróżnia zwrócony błąd (1), wyjątek (2), rozbieżność lub kolizję (3) i zajęty mechanizm logowania (4). `ioOperationMs` pokazuje czas, a `diagnosticLogFailures` liczbę nieudanych zapisów dziennika.

| Kod | Znaczenie i bezpieczny następny krok |
| --- | --- |
| `LR_WORKER_TEMP_UNAVAILABLE`, `LR_WORKER_TEMP_PATH_WRITE_FAILED` | Folder tymczasowy jest niedostępny lub nie udało się zapisać tam zlecenia. Sprawdź uprawnienia i wolne miejsce w TEMP. W nowszym raporcie kod szczegółowy może wskazać konkretną operację. |
| `LR_WORKER_TEMP_IS_SOURCE` | Folder źródłowy jest folderem tymczasowym Lightrooma. Wybierz oryginały z osobnego folderu. |
| `LR_WORKER_TEMP_COLLISION`, `LR_WORKER_TEMP_FILE_COLLISION` | Ścieżka potrzebna nowej próbie jest już zajęta. Zachowaj istniejący plik i ponów polecenie. |
| `LR_WORKER_JOB_OPEN_FAILED`, `LR_WORKER_TEMP_FILE_OPEN_FAILED`, `LR_WORKER_TEMP_FILE_OPEN_EXCEPTION` | Nie udało się otworzyć pliku tymczasowego. Szczegół odróżnia zwrócony błąd od wyjątku Lua. Sprawdź dostęp do TEMP. |
| `LR_WORKER_JOB_WRITE_FAILED`, `LR_WORKER_TEMP_FILE_WRITE_FAILED`, `LR_WORKER_TEMP_FILE_WRITE_EXCEPTION`, `LR_WORKER_TEMP_FILE_FLUSH_FAILED`, `LR_WORKER_TEMP_FILE_FLUSH_EXCEPTION` | Nie udało się zapisać danych lub opróżnić bufora zapisu. Sprawdź dostęp i wolne miejsce w TEMP. Szczegół rozróżnia zapis, opróżnienie bufora i wyjątek. |
| `LR_WORKER_JOB_CLOSE_FAILED`, `LR_WORKER_TEMP_FILE_CLOSE_FAILED`, `LR_WORKER_TEMP_FILE_CLOSE_EXCEPTION` | Nie udało się poprawnie zamknąć pliku. Sprawdź dostęp do TEMP i powtórz operację. |
| `LR_WORKER_JOB_READBACK_FAILED`, `LR_WORKER_TEMP_FILE_READBACK_FAILED`, `LR_WORKER_TEMP_FILE_READBACK_EXCEPTION`, `LR_WORKER_TEMP_FILE_READBACK_MISMATCH` | Nie udało się odczytać zapisu kontrolnego lub jego treść różniła się od wysłanych danych. Sprawdź TEMP i zachowaj raport, jeśli błąd się powtórzy. |
| `LR_JOB_FORMAT` | Generator odrzucił format lub parametry zlecenia. Sprawdź zgodność wersji silnika z wtyczką i ponów eksport w Lightroomie. |
| `LR_JOB_READ_FAILED` | Generator nie mógł odebrać pliku zlecenia. W `communication_details` sprawdź czynność – otwarcie, kontrolę pliku, odczyt lub usunięcie po odczycie. Sprawdź dostęp do TEMP. |
| `LR_RESULT_RESERVE_FAILED`, `LR_RESULT_WRITE_FAILED` | Generator nie mógł zarezerwować pliku odpowiedzi lub zapisać odpowiedzi w TEMP. Lightroom może wyświetlić własny kod braku wyniku. Sprawdź szczegół transportu dla tego samego ID oraz dostęp do TEMP. |
| `LR_JOB_FAILED_LIST_WRITE_FAILED` | Nie udało się utworzyć lub zapisać pomocniczej listy zdjęć bez podglądu. Sprawdź wynik generowania i dostęp do TEMP. W raporcie sprawdź, czy zawiodło tworzenie, czy zapis listy. |
| `LR_WORKER_INVALID_ID`, `LR_WORKER_CLI_ARGUMENTS_INVALID` | Brak prawidłowego ID lub parametrów uruchomienia. Ponów polecenie. Przy powtórce uruchom ponownie Lightrooma i sprawdź wersję w Menedżerze wtyczek. |
| `LR_WORKER_WINDOWS_REQUIRED`, `LR_WORKER_MISSING`, `LR_WORKER_UNSAFE_PATH` | Wtyczka wymaga Windows, brakuje EXE lub nie można bezpiecznie przekazać ścieżki programu. Sprawdź pełną instalację i ścieżkę wtyczki w Menedżerze. |
| `LR_WORKER_ALREADY_RUNNING` | Wtyczka już wykonuje zadanie w tym kanale. Zaczekaj na zakończenie i spróbuj ponownie. |
| `LR_WORKER_PROCESS_SCHEDULE_FAILED`, `LR_WORKER_PROCESS_CALL_FAILED`, `LR_WORKER_PROCESS_FAILED` | Nie udało się zaplanować wywołania, wywołać procesu lub proces zakończył pracę niepowodzeniem. W raporcie sprawdź, czy proces wystartował i jaki zwrócił kod wyjścia. Sprawdź kompletność wtyczki. |
| `LR_WORKER_CLI_START_FAILED`, `LR_WORKER_CLI_TRANSPORT_FAILED`, `LR_WORKER_CLI_ERROR_WITHOUT_RESULT`, `LR_WORKER_CLI_EXIT_FAILED` | Polecenie modułu aktualizacji nie wystartowało lub zakończyło się bez użytecznej odpowiedzi. Przy nieudanym starcie sprawdź kompletność wtyczki. Przy braku odpowiedzi sprawdź dostęp do TEMP i czy oba procesy używają tego samego folderu. |
| `LR_WORKER_RESULT_MISSING`, `LR_WORKER_RESULT_UNREADABLE`, `LR_WORKER_RESULT_INVALID` | Brak odpowiedzi generatora, nie można jej odczytać lub ma nieprawidłowy format. Sprawdź TEMP, kompletność i zgodność wersji Lua oraz EXE. |
| `LR_WORKER_PANIC`, `LR_WORKER_UNEXPECTED`, `LR_EXPORT_UNEXPECTED`, `LR_ENGINE_FAILED` | Operacja zakończyła się błędem bez węższej przyczyny w głównym kodzie. Odszukaj w raporcie wcześniejsze zdarzenia z tym samym ID. Jeśli próba po przywróceniu dostępu do plików też się nie uda, dołącz raport do zgłoszenia. |
| `LR_WORKER_CANCEL_CHECK_FAILED`, `LR_WORKER_CANCEL_SIGNAL_FAILED`, `LR_CANCEL_MONITOR_START`, `LR_CANCEL_MONITOR_READ` | Nie udało się odczytać zamiaru zatrzymania, przekazać sygnału, uruchomić jego obsługi albo odczytać sygnału w generatorze. Poczekaj na potwierdzenie końca bieżącej pracy i sprawdź TEMP przed ponowieniem. |
| `LR_WORKER_CANCEL_CLEANUP_FAILED`, `LR_PROGRESS_CLEANUP_FAILED` | Nie udało się posprzątać własnego śladu anulowania lub postępu. Wynik generowania ustalisz z ostatniego stanu z tym samym ID. |
| `LR_EXPORT_PROGRESS_UNAVAILABLE`, `LR_WORKER_PROGRESS_UNAVAILABLE` | Lightroom nie uruchomił paska postępu. Otwórz ponownie okno i powtórz polecenie. |
| `LR_PROGRESS_WRITE_FAILED`, `LR_WORKER_PROGRESS_READ_FAILED`, `LR_WORKER_PROGRESS_DISPLAY_FAILED`, `LR_WORKER_PROGRESS_CLOSE_FAILED` | Kłopot z zapisem, odczytem, wyświetleniem albo zamknięciem postępu. Wynik może pojawić się osobno. Sprawdź ostatni stan zadania przed ponownym uruchomieniem. |
| `LR_FOLDER_PATH_INVALID`, `LR_FOLDER_UNAVAILABLE`, `LR_FOLDER_OPEN_FAILED`, `LR_FOLDER_OPEN_TIMEOUT`, `LR_FOLDER_OPEN_SCHEDULE_FAILED`, `LR_WORKER_OPEN_FAILED` | Nie udało się bezpiecznie przekazać ścieżki, otworzyć lub odnaleźć folderu albo Eksplorator nie odpowiedział na czas. Sprawdź połączenie z dyskiem. Jeśli wynik pokazuje ścieżkę, skopiuj ją do paska adresu Eksploratora. |
| `LR_DIAGNOSTICS_OPEN_FAILED`, `LR_DIAGNOSTICS_REPORT_OPEN_FAILED` | Nie udało się otworzyć folderu diagnostyki lub pokazać zapisanego raportu. Użyj podanej ścieżki w Eksploratorze. |
| `LR_DIAGNOSTICS_REPORT_START_FAILED`, `LR_DIAGNOSTICS_REPORT_TEMP_UNSAFE` | Nie uruchomiono zapisu raportu albo ścieżka TEMP uniemożliwia bezpieczne uruchomienie. Otwórz folder diagnostyki i sprawdź istniejące logi. |
| `LR_LOG_JOB_SERIALIZE_FAILED` | Nie udało się przygotować nawet skróconego wpisu silnika. Zachowaj kod i ID z komunikatu. |
| `LR_LOG_JOB_LOCK_FAILED` | Silnik nie mógł zarezerwować dostępu do dziennika. Sprawdź dostęp do folderu Logs po zakończeniu bieżących zapisów. |
| `LR_LOG_JOB_CREATE_FAILED` | Nie udało się utworzyć pliku raportu zadania. Istniejący plik pozostaje bez zmian. Zachowaj główny kod eksportu, ID i kod Windows. |
| `LR_LOG_JOB_WRITE_FAILED` | Nie powiódł się zapis raportu zadania. Sprawdź miejsce i dostęp do profilu Windows, zapisz także główny kod eksportu. |
| `LR_DIAGNOSTICS_LOG_DIRECTORY_FAILED` | Nie można otworzyć folderu dzienników. Sprawdź dostęp do PreviewGenerator w profilu Windows. |
| `LR_DIAGNOSTICS_REPORT_DIRECTORY_FAILED` | Nie można przygotować folderu raportów. Sprawdź dostęp do folderu Reports w profilu Windows. |
| `LR_DIAGNOSTICS_REPORT_LOCK_FAILED` | Nie udało się zarezerwować zapisu raportu. Poczekaj na zakończenie innych zapisów i ponów próbę. |
| `LR_DIAGNOSTICS_REPORT_BUILD_FAILED` | Nie udało się zebrać danych do raportu. Otwórz folder diagnostyki i zachowaj dzienniki. |
| `LR_DIAGNOSTICS_REPORT_CREATE_FAILED` | Nie udało się utworzyć pliku raportu. Sprawdź dostęp do folderu Reports i ponów próbę. |
| `LR_DIAGNOSTICS_REPORT_FLUSH_FAILED` | Windows nie potwierdził zapisu raportu na dysku. Sprawdź dostępność i wolne miejsce na dysku. |
| `LR_DIAGNOSTICS_REPORT_WRITE_FAILED`, `LR_DIAGNOSTICS_WRITE_FAILED`, `KADR_REPORT_WRITE`, `KADR_REPORT_LIMIT` | Nie udało się zapisać raportu lub wpisu diagnostycznego albo raport przekroczył limit rozmiaru. Zachowaj kod i ID, sprawdź dostęp oraz miejsce w profilu Windows, a przy przekroczeniu limitu zachowaj dostępne logi. |
| `LR_LOG_SNAPSHOT_START`, `LR_LOG_SNAPSHOT_THREAD`, `LR_LOG_SNAPSHOT_WRITE` | Nie uruchomiono zapisu migawki stanu, wątek migawki zakończył się błędem albo nie udało się zapisać danych. Zbierz dostępny raport i sprawdź miejsce w folderze diagnostyki. |
| `LR_DIAGNOSTICS_UNKNOWN_CODE` | Raport zastąpił nieznany lub niepoprawny kod bezpieczną etykietą. Do zgłoszenia dołącz główny komunikat z ID i wersję wtyczki. |

## Odczyt zdjęć i konwersja

Szczegóły `CODEC_…` mogą dotyczyć pojedynczego zdjęcia. Jeżeli podglądy części zdjęć powstały, po rozwiązaniu problemu ponów generowanie w tym samym folderze. Niektóre błędy odczytu osadzonego podglądu RAW mogą prowadzić do próby pełnego dekodowania. Sprawdź wynik zdjęcia przed szukaniem usterki.

| Kod | Znaczenie i bezpieczny następny krok |
| --- | --- |
| `KADR_FOLDER_UNAVAILABLE`, `KADR_FOLDER_SCAN`, `KADR_SOURCE_UNAVAILABLE`, `CODEC_SOURCE_READ`, `CODEC_SOURCE_LOCAL` | Folder lub plik jest niedostępny, odczyt pliku lub listy się nie powiódł albo plik nie spełnia wymagań odczytu zwykłego pliku. Sprawdź, czy oryginał jest w pełni dostępny i można go otworzyć w Lightroomie. |
| `KADR_SOURCE_CHANGED`, `CODEC_SOURCE_CHANGED` | Oryginał zmienił się pomiędzy kontrolą a zapisem albo zmienił rozmiar podczas odczytu. Poczekaj na zakończenie kopiowania lub edycji i ponów. |
| `CODEC_SOURCE_EMPTY`, `CODEC_SOURCE_SIZE`, `CODEC_IMAGE_LIMIT`, `CODEC_SOURCE_UNSUPPORTED` | Pusty plik, przekroczony limit rozmiaru lub wymiarów albo nieobsługiwany format. Sprawdź oryginał, w razie potrzeby użyj pełnej kopii lub osobnego eksportu JPEG. |
| `CODEC_SOURCE_MEMORY`, `CODEC_RAW_MEMORY` | Nie udało się przydzielić pamięci na odczyt lub uruchomienie dekodera. Zamknij zbędne programy i ponów. |
| `KADR_SOURCE_DECODE`, `CODEC_JPEG_INVALID`, `CODEC_RAW_HEADER`, `CODEC_RAW_UNPACK`, `CODEC_RAW_RENDER`, `CODEC_RAW_BITMAP` | Zdjęcie nie przeszło odczytu lub dekodowania. Szczegóły wskazują JPEG, nagłówek RAW, rozpakowanie, renderowanie lub niekompletny obraz. Otwórz oryginał w Lightroomie, sprawdź pełną kopię pliku lub wyeksportuj osobny JPEG. |
| `CODEC_RAW_PREVIEW`, `CODEC_RAW_PREVIEW_FRAME`, `CODEC_RAW_PREVIEW_ORIENTATION`, `CODEC_RAW_PREVIEW_TYPE` | Osadzonego podglądu RAW nie dało się odczytać lub jego kadr, orientacja albo typ nie pasują do wymaganego podglądu. Jeśli zdjęcie pozostaje bez WebP, sprawdź oryginał w Lightroomie lub użyj osobnego JPEG. |
| `CODEC_X3F_CONTAINER`, `CODEC_X3F_PREVIEW` | Odczyt struktury Sigma X3F nie powiódł się lub plik nie zawiera dostępnego podglądu JPEG albo RGB. Sprawdź pełną kopię lub wyeksportuj JPEG w Sigma Photo Pro. |
| `CODEC_RAW_LIBRARY`, `CODEC_RAW_ABI`, `CODEC_RAW_PLATFORM` | Dekoder RAW jest niedostępny, niezgodny z programem albo brak obsługi systemu. Na Windows użyj kompletnego pakietu wtyczki z dostarczonym dekoderem. |
| `KADR_QUALITY_RANGE`, `LR_EXPORT_QUALITY_INVALID`, `CODEC_WEBP_QUALITY` | Niepoprawna wartość jakości. W oknie eksportu ustaw jakość od 1 do 100. |
| `CODEC_WEBP_CONFIG`, `CODEC_WEBP_ENCODE`, `CODEC_WEBP_OUTPUT` | Nie udało się skonfigurować kodera, zakodować obrazu lub potwierdzić zwróconego WebP. Ponów po sprawdzeniu zdjęcia i kompletności pakietu. |
| `KADR_WORKER_UNAVAILABLE` | Silnik nie mógł uruchomić lub dokończyć pracy wątku przetwarzania. Spróbuj ponownie i zachowaj raport przy powtórce. |
| `KADR_SAMPLE_EMPTY`, `KADR_SAMPLE_FORMAT` | Próbka silnika jest pusta lub nie ma obsługiwanego formatu. Jeżeli kod pochodzi z narzędzia próbnego, wybierz obsługiwany RAW lub JPEG. |

## Aktualizacja, instalacja i odinstalowanie

Domyślna ścieżka to **Biblioteka → Dodatki do wtyczki → Preview Generator – Sprawdź aktualizacje**. Jeśli instalator prosi o zamknięcie Lightrooma, zapisz pracę, zaczekaj na zakończenie generowania i zamknij program. Przy błędzie podpisu lub zgodności pakietu użyj wyłącznie oficjalnego kanału albo [wydań GitHuba](https://github.com/olywas/lightroom-preview-generator/releases).

| Kod | Znaczenie i bezpieczny następny krok |
| --- | --- |
| `LR_UPDATE_NETWORK`, `LR_UPDATE_HTTP`, `LR_UPDATE_GITHUB_RELEASE` | Nie udało się połączyć, serwer zwrócił nieoczekiwany status HTTP lub nie można pobrać wydania przez GitHub. Sprawdź połączenie z internetem i ponów sprawdzanie później. |
| `LR_UPDATE_GITHUB_CLI` | W trybie wymagającym GitHub CLI program jest niedostępny lub nie przeszedł sprawdzenia. W publicznej wersji wtyczki sprawdź konfigurację pakietu z wydawcą. |
| `LR_UPDATE_FEED_FORMAT`, `LR_UPDATE_FEED_NAME` | Manifest wydania zawiera nieprawidłowe dane albo niespodziewaną nazwę instalatora. Zgłoś kod wydawcy. |
| `LR_UPDATE_FEED_SIGNATURE`, `LR_UPDATE_BUNDLE_SIGNATURE`, `LR_UPDATE_PACKAGE_SIGNATURE` | Nie potwierdzono podpisu manifestu, paczki wtyczki lub instalatora. Ponów pobranie z oficjalnego kanału. Przy powtórce zgłoś błąd wydawcy. |
| `LR_UPDATE_FEED_EXPIRED` | Manifest jest poza okresem ważności. Sprawdź datę i godzinę Windows, potem spróbuj ponownie. |
| `LR_UPDATE_DOWNLOAD_SIZE`, `LR_UPDATE_PACKAGE_HASH`, `LR_UPDATE_PACKAGE_PE`, `LR_UPDATE_PACKAGE_VERSION` | Pobrany plik ma nieoczekiwany rozmiar, sumę kontrolną, format programu Windows lub wersję. Przerwij używanie tego pliku i zgłoś problem wydawcy, jeśli ponowne pobranie daje ten sam błąd. |
| `LR_UPDATE_BUNDLE_FORMAT`, `LR_UPDATE_BUNDLE_MISMATCH` | Paczka wtyczki ma nieprawidłową strukturę lub nie pasuje do zatwierdzonego wydania. Sprawdź aktualizacje ponownie. Jeśli błąd wróci, zgłoś go wydawcy. |
| `LR_UPDATE_DOWNLOAD_MARK` | Nie można oznaczyć pobranego pliku jako pochodzącego z Internetu. Ponów próbę z zapisem na dysku obsługującym takie oznaczenie, np. na lokalnym NTFS. |
| `LR_UPDATE_DELIVERY_MODE`, `LR_UPDATE_CONFIG` | Konfiguracja kanału jest nieprawidłowa lub podany sposób dostawy różni się od ustawienia wtyczki. Pobierz kompletny oficjalny instalator albo zgłoś kod wydawcy. |
| `LR_UPDATE_PLATFORM` | Aktualizator wymaga 64-bitowego Windows. Sprawdź platformę i używany pakiet. |
| `LR_UPDATE_VERSION_MISMATCH` | Pliki lub moduły wtyczki pochodzą z różnych wersji. Uruchom ponownie Lightrooma, sprawdź ścieżkę wtyczki i przy powtórce zainstaluj pełny pakiet w dotychczasowym folderze. |
| `LR_UPDATE_DOWNGRADE`, `LR_UPDATE_SETUP_DOWNGRADE` | Kanał zwrócił starszą wersję lub w folderze docelowym jest już nowsza. Zachowaj nowszą wersję i sprawdź bieżące wydanie u wydawcy. |
| `LR_UPDATE_RELEASE_CHANGED`, `LR_UPDATE_RELEASE`, `LR_UPDATE_APPROVAL_REQUIRED` | Zatwierdzone wydanie zmieniło się, jego identyfikator nie przeszedł weryfikacji albo brakuje potwierdzenia. Uruchom sprawdzanie ponownie z menu wtyczki. |
| `LR_UPDATE_COMPONENT_MISSING`, `LR_UPDATE_CLIENT`, `LR_UPDATE_ARGUMENTS` | Brak modułu aktualizacji albo wystąpił błąd klienta lub jego parametrów. Ponownie wybierz polecenie z menu. Przy powtórce sprawdź kompletność pakietu i wcześniejsze wpisy w raporcie. |
| `LR_UPDATE_START`, `LR_UPDATE_LAUNCH`, `LR_UPDATE_WINDOW_START`, `LR_UPDATE_WINDOW_REQUIRED` | Nie uruchomiono modułu, kreatora lub okna aktualizacji albo czynność wymaga interaktywnego okna. Ponów z menu i sprawdź dostęp do profilu Windows oraz kompletność pakietu. |
| `LR_UPDATE_EXIT`, `LR_UPDATE_RESPONSE`, `LR_UPDATE_TIMEOUT`, `LR_UPDATE_RESULT_TIMEOUT` | Moduł zakończył się nieprawidłowo, odpowiedź jest niepoprawna lub nie nadeszła na czas. Sprawdź, czy aktualizacja nadal trwa, a potem ponów sprawdzenie wersji. |
| `LR_UPDATE_STORAGE`, `LR_UPDATE_SETUP_STORAGE`, `LR_UPDATE_APPLY_STORAGE`, `LR_UPDATE_TEMP_UNSAFE` | Nie udało się użyć lokalnych plików lub folderu tymczasowego do aktualizacji. Sprawdź dostęp i miejsce w profilu Windows, TEMP oraz folderze instalacji. Przy problematycznej ścieżce TEMP użyj oficjalnego instalatora. |
| `LR_UPDATE_BUSY`, `LR_UPDATE_APPLY_BUSY`, `LR_SETUP_CONCURRENT` | Inna instalacja, aktualizacja lub deinstalacja korzysta z tych plików. Zakończ ją przed ponowieniem. |
| `LR_UPDATE_INTERNAL`, `LR_UPDATE_APPLY_FAILED` | Moduł nie dokończył operacji. Sam kod nie rozstrzyga przyczyny. Sprawdź stan wtyczki w Menedżerze i zachowaj raport. |
| `LR_UPDATE_APPLY_START`, `LR_UPDATE_APPLY_PROCESS`, `LR_UPDATE_APPLY_TIMEOUT`, `LR_UPDATE_RECOVERY_CLOSE`, `LR_SETUP_BUSY`, `LR_SETUP_WORKER_BUSY`, `LR_SETUP_PROCESS_CHECK` | Nie uruchomiono etapu instalacji, nie można potwierdzić stanu procesów, mija limit czekania albo Lightroom lub generator nadal działa. Dokończ generowanie, zamknij Lightrooma i ponów z kreatora. |
| `LR_UPDATE_APPLY_HASH`, `LR_UPDATE_SETUP_HASH` | Suma kontrolna plików po pobraniu lub przygotowaniu nie zgadza się z oczekiwanym pakietem. Pobierz ponownie oficjalne wydanie. |
| `LR_UPDATE_INSTALL_LOCATION`, `LR_UPDATE_APPLY_PATH`, `LR_UPDATE_APPLY_OWNER`, `LR_UPDATE_SETUP_PATH`, `LR_SETUP_LOCATION` | Lokalizacji lub właściciela plików nie można bezpiecznie potwierdzić. Sprawdź folder aktywnej wtyczki w Menedżerze. Przy nowej instalacji wybierz dozwolony folder. |
| `LR_UPDATE_APPLY_VERSION`, `LR_UPDATE_SETUP_CHANGED` | Nie można potwierdzić wersji docelowej wtyczki lub jej folder zmienił się po wyborze. Sprawdź aktywną ścieżkę i wersję przed ponowieniem. |
| `LR_UPDATE_APPLY_INTERRUPTED`, `LR_UPDATE_APPLY_SWAP`, `LR_UPDATE_APPLY_ROLLBACK`, `LR_SETUP_RESTORE`, `LR_UNINSTALL_RESTORE` | Przerwano podmianę, nie udało się przenieść plików lub dokończyć przywracania. Zachowaj poprzedni folder wtyczki i jej kopię. Zamknij Lightrooma i uruchom odzyskiwanie albo ten sam instalator wskazując tę samą lokalizację. |
| `LR_UPDATE_APPLY_REGISTRY`, `LR_SETUP_REGISTRY_WRITE`, `LR_SETUP_REGISTRY_LOCATION` | Nie zapisano wpisu Windows lub wpis wskazuje inny folder. Sprawdź istniejącą instalację w ustawieniach Windows i użyj zapisanej lokalizacji. Przy błędzie zapisu sprawdź dostęp do rejestru bieżącego użytkownika. |
| `LR_UPDATE_SETUP_RESOURCES`, `LR_UPDATE_SETUP_ARCHIVE`, `LR_UPDATE_SETUP_ENGINE`, `LR_UPDATE_SETUP_VALIDATION`, `LR_SETUP_WRITE` | Brak zasobu, wadliwa struktura pakietu, błąd instalatora, nieudana kontrola zainstalowanych plików lub błąd zapisu. Sprawdź dostęp i miejsce, zachowaj kopię wcześniejszej wtyczki i ponów z pełnym instalatorem. |
| `LR_UPDATE_SETUP_LEGACY_CONFLICT`, `LR_UPDATE_SETUP_LEGACY_MISSING` | Instalacja archiwalnej wersji HayFoto ma konflikt folderów lub jej nie znaleziono. W Menedżerze wtyczek sprawdź, której instalacji używa Lightroom. |
| `LR_UPDATE_SETUP_PRESET` | Instalator wycofał nowe pliki po nieudanym zapisie presetu. Sprawdź dostęp do folderu presetów eksportu i ponów. |
| `LR_UPDATE_FOLDER_DIALOG`, `LR_UPDATE_BACKUP_OPEN`, `LR_UPDATE_STATE_OPEN` | Nie udało się otworzyć wyboru folderu, kopii zapasowej lub katalogu stanu. Sprawdź dostęp w Eksploratorze. Jeśli kreator pokazuje ścieżkę, skopiuj ją stamtąd. |
| `LR_UNINSTALL_LOCATION`, `LR_UNINSTALL_WRITE`, `LR_UNINSTALL_PRESET_WRITE` | Nie potwierdzono aktywnej instalacji albo nie można było usunąć części plików, wpisu Windows lub presetu. Zamknij aplikacje korzystające z tych plików i uruchom odinstalowanie z listy aplikacji w Windows. |

## Stany, potwierdzenia i ostrzeżenia

Stan `OK`, `UPDATE`, `REVIEW` lub `CANCELLED` określa wynik danego etapu. `ERROR` sygnalizuje błąd. Wpisy poniżej opisują przebieg pracy i częściowe wyniki. Przed ponowieniem sprawdź ostatni wpis dla tego samego ID.

| Kod | Znaczenie |
| --- | --- |
| `LR_EXPORT_STARTED`, `LR_EXPORT_STATS_DONE`, `LR_EXPORT_PLAN_READY` | Rozpoczęto eksport, ukończono odczyt liczników w oknie lub przygotowano plan eksportu. |
| `LR_EXPORT_SOURCE_RECOVERED`, `LR_EXPORT_SOURCE_REVERIFIED` | Odzyskano zakres dla pustej sesji na podstawie potwierdzenia lub ponownie zweryfikowano źródło z listy zdjęć bieżącej sesji. |
| `LR_SOURCE_REVIEW`, `LR_SOURCE_REVIEW_APPROVED` | Generator prosi o decyzję po wykryciu zmian w zestawie albo zapisano potwierdzenie. Kliknij **Aktualizuj podglądy** tylko po sprawdzeniu zmian. |
| `LR_JOB_DONE`, `LR_FOLDER_OPENED`, `LR_DIAGNOSTICS_REPORT_READY` | Zakończono zadanie, otwarto folder albo zapisano raport. |
| `LR_JOB_INCOMPLETE` | Część podglądów nie powstała. Sprawdź listę zdjęć i szczegóły w raporcie. Gotowe podglądy możesz wykorzystać przy ponowieniu. |
| `LR_EXPORT_CANCELED`, `LR_JOB_CANCELLED`, `LR_WORKER_PREFLIGHT_CANCELLED`, `KADR_SAMPLE_CANCELLED`, `LR_UPDATE_APPLY_CANCELLED` | Przerwano odpowiednio eksport, zlecenie, przygotowanie zlecenia, próbkę silnika lub aktualizację. Sprawdź tę próbę i jej końcowy stan przed ponowieniem. |
| `LR_WORKER_CANCEL_REQUESTED`, `LR_WORKER_CANCEL_SIGNAL_SENT`, `LR_CANCEL_PENDING` | Kliknięto anulowanie, przekazano sygnał lub nadal trwa oczekiwanie na zatrzymanie. Zaczekaj na końcowy komunikat. |
| `LR_WORKER_TEMP_READY`, `LR_WORKER_JOB_WRITE_STARTED`, `LR_WORKER_JOB_READY` | Potwierdzono dostępność TEMP, rozpoczęto zapis zlecenia lub zlecenie zostało zapisane. |
| `LR_WORKER_TEMP_PATH_KEY_STARTED`, `LR_WORKER_TEMP_PATH_KEY_DONE`, `LR_WORKER_SOURCE_RECHECK_STARTED`, `LR_WORKER_SOURCE_RECHECK_DONE` | Początek lub koniec porównania ścieżek źródła i TEMP oraz ponownej kontroli źródła tuż przed zapisem zlecenia. Wpis końca podaje czas kontroli. Jej wynik może pojawić się w osobnym wpisie. |
| `LR_WORKER_TEMP_INHERITED` | Generator dziedziczy ustawienia TEMP procesu zamiast otrzymać osobne wskazanie folderu. Przy braku odpowiedzi sprawdź zgodność TEMP między Lightroomem i generatorem. |
| `LR_WORKER_STARTED`, `LR_WORKER_PROCESS_CALL_STARTED`, `LR_WORKER_PROCESS_EXITED`, `LR_WORKER_RESULT_READ` | Podjęto start generatora, wywołano proces, proces zakończył się lub odczytano jego wynik. O powodzeniu decyduje końcowa odpowiedź. |
| `LR_WORKER_HEARTBEAT`, `LR_WORKER_NO_PROGRESS`, `LR_WORKER_PROGRESS_RESUMED` | Lightroom nadal czeka na proces. Drugi kod oznacza przerwę w licznikach, trzeci ich ponowny wzrost. Jeśli chcesz przerwać, użyj **Anuluj** i poczekaj na potwierdzenie. |
| `LR_UPDATE_CURRENT`, `LR_UPDATE_LOCAL_NEWER`, `LR_UPDATE_AVAILABLE`, `LR_UPDATE_AUTO_AVAILABLE`, `LR_UPDATE_UNCONFIGURED` | Bieżące wydanie jest aktualne, lokalna wersja jest nowsza, dostępna jest aktualizacja zwykła lub automatyczna, albo pakiet działa bez kanału aktualizacji. |
| `LR_UPDATE_NEXT`, `LR_UPDATE_NEXT_AUTO`, `LR_UPDATE_NEXT_DOWNLOAD` | Klucze wskazówek aktualizatora. Po potwierdzeniu okno otworzy kreator, poprowadzi aktualizację automatyczną lub umożliwi pobranie instalatora. |
| `LR_UPDATE_WINDOW_OPEN`, `LR_UPDATE_INSTALLER_STARTED`, `LR_UPDATE_DOWNLOADED`, `LR_UPDATE_QUEUED` | Otwarto okno lub instalator, zapisano zweryfikowane pobranie lub ustawiono instalację w kolejce. Zamknij Lightrooma, gdy kreator o to poprosi. |
| `LR_UPDATE_APPLY_STARTING`, `LR_UPDATE_APPLY_WAITING`, `LR_UPDATE_APPLY_IN_PROGRESS` | Przygotowanie, oczekiwanie na zamknięcie Lightrooma lub podmiana plików. Poczekaj na wynik instalacji. |
| `LR_UPDATE_APPLY_INSTALLED`, `LR_UPDATE_INSTALLED` | Instalacja została potwierdzona. Sprawdź wersję po ponownym uruchomieniu Lightrooma. |
| `LR_SETUP_PRESET_CONFLICT`, `LR_SETUP_PRESET_WRITE`, `LR_UPDATE_SETUP_PRESET_RETAINED`, `LR_UPDATE_SETUP_FINISH` | Istniejący preset zachowano albo instalacja plików wtyczki się udała, ale dodanie presetu lub rejestracja nie zakończyły się poprawnie. Przy błędzie sprawdź dostęp i użyj **Napraw**. Preset można też dodać z folderu `ExportPresets` wtyczki. |

## Kontrole przygotowania

Kody poniżej powstają z nazwy sprawdzanego elementu i wyniku kontroli. **STARTED** oznacza początek. **SLOW** oznacza, że wywołanie zajęło co najmniej sekundę. **FAILED** rejestruje wyjątek podczas sprawdzania. Dostępność elementu ocenia osobny krok. Jeżeli po **STARTED** nie ma kolejnego wpisu, ostatnia kontrola mogła jeszcze trwać. Przy powtarzalnym zatrzymaniu dołącz kod i ID.

| Kod | Sprawdzany element |
| --- | --- |
| `LR_WORKER_PROBE_EXE_STARTED`, `LR_WORKER_PROBE_EXE_SLOW`, `LR_WORKER_PROBE_EXE_FAILED` | Plik wykonywalny generatora. |
| `LR_WORKER_PROBE_TEMP_PATH_STARTED`, `LR_WORKER_PROBE_TEMP_PATH_SLOW`, `LR_WORKER_PROBE_TEMP_PATH_FAILED` | Odczyt ścieżki TEMP Lightrooma. |
| `LR_WORKER_PROBE_TEMP_FOLDER_STARTED`, `LR_WORKER_PROBE_TEMP_FOLDER_SLOW`, `LR_WORKER_PROBE_TEMP_FOLDER_FAILED` | Dostępność folderu TEMP. |
| `LR_WORKER_PROBE_JSON_STARTED`, `LR_WORKER_PROBE_JSON_SLOW`, `LR_WORKER_PROBE_JSON_FAILED` | Ścieżka pliku zlecenia. |
| `LR_WORKER_PROBE_RESULT_STARTED`, `LR_WORKER_PROBE_RESULT_SLOW`, `LR_WORKER_PROBE_RESULT_FAILED` | Ścieżka odpowiedzi generatora. |
| `LR_WORKER_PROBE_PROGRESS_STARTED`, `LR_WORKER_PROBE_PROGRESS_SLOW`, `LR_WORKER_PROBE_PROGRESS_FAILED` | Ścieżka postępu. |
| `LR_WORKER_PROBE_FAILED_STARTED`, `LR_WORKER_PROBE_FAILED_SLOW`, `LR_WORKER_PROBE_FAILED_FAILED` | Ścieżka listy zdjęć bez podglądu. Słowo `FAILED` w środku kodu nazywa listę. |
| `LR_WORKER_PROBE_CANCEL_STARTED`, `LR_WORKER_PROBE_CANCEL_SLOW`, `LR_WORKER_PROBE_CANCEL_FAILED` | Ścieżka polecenia zatrzymania. |

## Utrzymanie wykazu

Po zmianie źródeł uruchom z katalogu repozytorium `node tests/check-diagnostic-codes.cjs`. Kontrola porównuje kody z pierwszej kolumny tabel z kodami w źródłach wtyczki, silnika, instalatora, aktualizatora i publikatora. Rozwija też nazwy kontroli przygotowania z Lua. Przy dodaniu kodu składanego w inny sposób rozszerz odczyt i uzupełnij test `node --test tests/diagnostic-codes.test.cjs`.
