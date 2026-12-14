<p align="center">
  <img src="docs/icon.png" width="100" height="100" alt="">
</p>
<h1 align="center">Preview Generator</h1>
<p align="center"><strong>Podglądy WebP do wyboru zdjęć w Lightroom Classic</strong><br>
Windows x64 &nbsp;·&nbsp; Lightroom Classic 15 &nbsp;·&nbsp; Polski / English</p>

<p align="center">
  <a href="https://github.com/olywas/lightroom-preview-generator/releases/download/v1.5.0/PreviewGenerator-Setup-1.5.0-x64.exe"><strong>Pobierz 1.5.0 dla Windows</strong></a> &nbsp;·&nbsp;
  <a href="integrations/lightroom/README.md">Instalacja i obsługa</a> &nbsp;·&nbsp;
  <a href="integrations/lightroom/README.en.md">English guide</a> &nbsp;·&nbsp;
  <a href="CHANGELOG.md">Co nowego</a> &nbsp;·&nbsp;
  <a href="https://github.com/olywas/lightroom-preview-generator/releases">Wszystkie wydania</a>
</p>

---

Zaznacz zdjęcia i otwórz **Plik → Eksportuj… → Eksportuj do → Preview Generator**. Lightroom kopiuje zaznaczone oryginały. Domyślnie podglądy powstają dla wszystkich obsługiwanych RAW i JPEG z jednego folderu źródłowego.

> **Przed udostępnieniem sprawdź zakres.** „Cały folder” obejmuje też odrzucone i niezaimportowane zdjęcia. Jeżeli chcesz przekazać wyłącznie zaznaczone kadry, wybierz „Tylko zaznaczone”.

## Pierwsze uruchomienie

Pobierz plik **PreviewGenerator-Setup-1.5.0-x64.exe** z [wydania 1.5.0](https://github.com/olywas/lightroom-preview-generator/releases/tag/v1.5.0). Plik `latest.p7m` służy do sprawdzania aktualizacji przez wtyczkę.

1. Zamknij Lightroom Classic i uruchom **instalator EXE**. Jeśli masz już zbudowany folder `PreviewGenerator.lrplugin`, możesz go zamiast tego dodać w **Plik → Menedżer wtyczek → Dodaj**.
2. W Bibliotece zaznacz zdjęcia do przekazania. Otwórz **Plik → Eksportuj…** (Ctrl+Shift+E). Po lewej kliknij nazwę **Preview Generator → Oryginały RAW + WebP**. U góry w polu **Eksportuj do** sprawdź, czy wybrano **Preview Generator**. Możesz go też wybrać bez presetu.
3. Wybierz zakres i jakość WebP. Kliknij **Eksportuj** i wskaż pusty folder. Na końcu porównaj liczbę zapisanych oryginałów i sprawdzonych podglądów.

Przy 1000 zdjęć w źródle i 700 zaznaczonych w Lightroomie oba tryby kopiują 700 oryginałów. **Cały folder** przygotuje 1000 WebP, a **Tylko zaznaczone** przygotuje 700. Oceny gwiazdkowe nie zwiększają liczby podglądów. Wybór źródła AI opisuje zdjęcia w trybie całego folderu i nie zmienia zaznaczenia. Przycisk **Szczegóły** pokazuje także pliki XMP i inne formaty.

**Diagnostyka** · Użyj **Otwórz logi** w eksporcie lub **Pokaż folder diagnostyki** w Menedżerze wtyczek. Raporty z czasami operacji i kodami błędów zostają na komputerze. Możesz ręcznie udostępnić wybrany raport.

**Masz już komplet oryginałów w jednym folderze?** Wybierz **Biblioteka → Dodatki do wtyczki → Preview Generator – Generuj podglądy**. To polecenie skanuje wszystkie obsługiwane oryginały w tym folderze, także spoza katalogu Lightrooma. Zaznaczenie i gwiazdki zapisuje we wspólnym indeksie JSON.

> **Wersja próbna 1.5.0** · Zacznij od kopii kilku zdjęć. Weryfikacja w aplikacji Lightroom Classic pozostaje otwarta. Archiwum źródeł GitHuba nie zawiera skompilowanego generatora.

### Jak sprawdzić wersję i pobrać aktualizację?

Wybierz **Biblioteka → Dodatki do wtyczki → Preview Generator – Sprawdź aktualizacje (1.5.0)**. Numer w menu wskazuje wczytaną wersję. Komunikat porównuje ją z podpisanym wydaniem z GitHuba. Jeśli połączenie się nie uda, skopiuj kod i identyfikator z okna błędu.

Jeżeli stara wersja zgłasza `LR_WORKER_JOB_MOVE_FAILED`, `LR_UPDATE_CLIENT` albo `LR_WORKER_WRITE_FAILED`, pobierz powyższy instalator. Zamknij Lightroom Classic. Jeśli poprzednią wtyczkę dodano ręcznie, wybierz jej istniejący folder `PreviewGenerator.lrplugin`. Po zamknięciu programu kliknij **Ponów**, jeśli instalator o to poprosi. Od wersji 0.1.2 publiczna wtyczka sprawdza aktualizacje bez PowerShella. Instalacja przez EXE dodaje wpis **Preview Generator** na liście zainstalowanych aplikacji Windows.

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

Lightroom może dołączyć własny XMP do kopii RAW. Wtyczka go zachowuje. Jeśli zapis oryginałów zakończył się pomyślnie, a podglądy się nie udały, użyj **Ponów tylko WebP** w oknie błędu. [Instrukcja krok po kroku](integrations/lightroom/README.md#eksport-wybranych-oryginałów-z-webp)

Generowanie działa lokalnie i nie wymaga logowania. Wtyczka nie publikuje galerii ani zdjęć. W wydaniu 1.5.0 polecenie **Sprawdź aktualizacje** po potwierdzeniu pobiera instalator. Wtyczka sprawdza podpis manifestu i skrót pliku. Zamknij Lightroom i uruchom EXE samodzielnie. Instalator testowy nie ma podpisu Authenticode.

## Sprawdzone w wersji 1.5.0

| Próba | Wynik |
| --- | --- |
| Generowanie podglądów z próbek RAW, w tym CR3 | Odczytano osadzony JPEG i dane matrycy. |
| Uszkodzony plik w sesji | Po naprawie powstał tylko brakujący podgląd. |
| Cały folder, próba syntetyczna | 1000 zdjęć, 700 wyeksportowanych, 25 ocen i 12 odrzuconych. Sprawdzono komplet 1000 WebP i jeden indeks. |
| Eksport z symulacją SDK i silnikiem Lua Adobe | Cztery pliki CR3 w źródle, dwie kopie w celu, cztery sprawdzone WebP. |
| Aktualizator | Sprawdzono zgodność podpisanego manifestu z kluczem poprzedniego wydania. Próba w Lightroomie pozostaje otwarta. |

## English

[Download the Windows x64 preview](https://github.com/olywas/lightroom-preview-generator/releases/download/v1.5.0/PreviewGenerator-Setup-1.5.0-x64.exe) · [Installation and usage](integrations/lightroom/README.en.md)

Select photos and open **File → Export**. Set **Export To** to **Preview Generator**. **Entire folder** creates WebP previews for all supported photos, including rejects and uncatalogued originals. Use **Selected only** to limit the previews to exported copies. Export to an empty folder. For previews of a complete folder, use **Library → Plug-in Extras → Generate previews**. Keep Lightroom selections and star ratings separate from the originals. If an older version reports LR_WORKER_JOB_MOVE_FAILED, LR_UPDATE_CLIENT or LR_WORKER_WRITE_FAILED, download the installer above and select the existing plug-in folder. The 1.5.0 preview uses a signed update manifest without running PowerShell on your PC. The installer is unsigned and testing inside Lightroom Classic is still pending.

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
