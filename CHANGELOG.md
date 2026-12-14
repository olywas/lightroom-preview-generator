# Historia zmian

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
