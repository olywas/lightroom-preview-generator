# Składniki zewnętrzne

Repozytorium zawiera publicznie dostępny kod Preview Generator. Składniki zewnętrzne zachowują własne warunki licencji. Wykaz poniżej dotyczy tych składników.

- [LibRaw 0.22.3](https://www.libraw.org/download) · kodek RAW. Źródła i informacje o licencji znajdują się w katalogu `bin/codec` dystrybucji.
- [WebP](https://chromium.googlesource.com/webm/libwebp/) · kodowanie podglądów. Wersje bibliotek Rust są przypięte w [Cargo.lock](integrations/lightroom/worker/Cargo.lock).
- [NSIS](https://nsis.sourceforge.io/) · instalator Windows z dodatkami StdUtils i NsProcess.
- [wasmoon-lua5.1](https://www.npmjs.com/package/wasmoon-lua5.1) · testy adaptera Lua, bez dystrybucji z wtyczką.

Lista zależności i dołączone informacje o licencjach są dostępne w pliku `LICENSES.txt` gotowego pakietu. Lightroom Classic jest produktem Adobe. Projekt jest niezależny od Adobe.
