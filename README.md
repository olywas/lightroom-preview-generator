<p align="center">
  <img src="docs/icon.png" width="100" height="100" alt="">
</p>
<h1 align="center">Preview Generator</h1>
<p align="center"><strong>Podglądy WebP do wyboru zdjęć w Lightroom Classic</strong><br>
Windows x64 &nbsp;·&nbsp; Lightroom Classic 15 &nbsp;·&nbsp; Polski / English</p>

<p align="center">
  <a href="integrations/lightroom/README.md">Instalacja i obsługa</a> &nbsp;·&nbsp;
  <a href="integrations/lightroom/README.en.md">English guide</a> &nbsp;·&nbsp;
  <a href="CHANGELOG.md">Co nowego</a> &nbsp;·&nbsp;
  <a href="https://github.com/olywas/lightroom-preview-generator/releases">Pobierz wydanie dla Windows</a>
</p>

---

Zaznacz najlepsze kadry w Lightroomie. Wtyczka odczyta folder sesji i przygotuje lekkie podglądy wszystkich obsługiwanych zdjęć, także tych, których nie ma w katalogu. Zaznaczenie i gwiazdki zapisze osobno. Oryginały RAW, JPEG i pliki XMP pozostają bez zmian.

## Pierwsze uruchomienie

1. W Lightroom Classic wybierz **File → Plug-in Manager → Add** i wskaż kompletny folder `PreviewGenerator.lrplugin` z wydania dla Windows. Możesz też użyć instalatora EXE.
2. W Bibliotece zaznacz oryginały z jednego folderu. Po selekcji AI zaznacz wszystkie zaakceptowane kadry.
3. Uruchom **Library → Plug-in Extras → Preview Generator – Generate previews**. Sprawdź liczbę zdjęć i kliknij **Wykonaj**.

> **Wersja próbna 0.1.1** · Zacznij od kopii kilku zdjęć. Weryfikacja w aplikacji Lightroom Classic pozostaje otwarta. Archiwum źródeł GitHuba nie zawiera skompilowanego generatora.

## Jedna sesja, trzy czynności

| Chcę… | Polecenie wtyczki | Co się zmieni |
| --- | --- | --- |
| Przygotować zdjęcia albo dokończyć pracę | Generuj podglądy WebP | Powstaną brakujące podglądy. Prawidłowe pliki zostaną wykorzystane ponownie. |
| Poprawić oceny po obejrzeniu zdjęć | Odśwież gwiazdki z Lightrooma | Wtyczka odczyta oceny bez ponownego kodowania obrazów. |
| Zmienić listę wybranych kadrów | Zastąp zapisaną selekcję | Po potwierdzeniu bieżące zaznaczenie zastąpi poprzednie. |

## Gdzie trafiają zdjęcia

Nowe zestawy powstają w ukrytym podfolderze `.previews-local`. Możesz wskazać inny dysk lub osobny katalog docelowy. Dla każdej sesji zachowaj oddzielny folder.

- **WebP** · dłuższy bok do 1600 px, jakość 80 w nowych zestawach.
- **lightroom-selection.json** · oryginalna nazwa pliku, informacja o zaznaczeniu i ocena. Brak danych o ocenie jest odróżniony od zera gwiazdek.
- **Manifest** · przypisuje oryginały do podglądów i pozwala sprawdzić, które pliki można wykorzystać ponownie.

Generowanie działa lokalnie i nie wymaga logowania. Wtyczka nie publikuje galerii ani zdjęć. W wydaniu 0.1.1 polecenie **Sprawdź aktualizacje** po potwierdzeniu pobiera instalator. Wtyczka sprawdza podpis manifestu i skrót pliku. Zamknij Lightroom i uruchom EXE samodzielnie. Instalator testowy nie ma podpisu Authenticode.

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
