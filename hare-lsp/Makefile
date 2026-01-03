DESTDIR?=/
PREFIX?=/usr/local

build:
	hare build -o hare-lsp ./lsp/server/

install:
	install -Dm755 hare-lsp 	-t ${DESTDIR}${PREFIX}/bin/
	install -Dm644 LICENCE 		-t ${DESTDIR}${PREFIX}/share/licenses/hare-lsp/

check: build
	hare test ./lsp/server
	hare test ./lsp/client
