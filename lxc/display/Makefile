# Build secctx in the display container (Alpine 3.23+):
#   apk add build-base wayland-dev wayland-protocols
#   make && make install
PROTO   = $(shell pkg-config --variable=pkgdatadir wayland-protocols)/staging/security-context/security-context-v1.xml
CFLAGS ?= -O2
CFLAGS += -Wall -Wextra $(shell pkg-config --cflags wayland-client)
LDLIBS  = $(shell pkg-config --libs wayland-client)
PREFIX ?= /usr/local

secctx: secctx.o security-context-v1-protocol.o
	$(CC) $(LDFLAGS) -o $@ $^ $(LDLIBS)

secctx.o: secctx.c security-context-v1-client-protocol.h

security-context-v1-client-protocol.h:
	wayland-scanner client-header $(PROTO) $@

security-context-v1-protocol.c:
	wayland-scanner private-code $(PROTO) $@

install: secctx
	install -Dm755 secctx $(DESTDIR)$(PREFIX)/bin/secctx

clean:
	rm -f secctx *.o security-context-v1-client-protocol.h security-context-v1-protocol.c

.PHONY: install clean
