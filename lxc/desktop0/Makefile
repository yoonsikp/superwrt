# Build secctx and sec_pulse in the display container (Alpine 3.23+):
#   apk add build-base wayland-dev wayland-protocols
#   make && make install
PROTO   = $(shell pkg-config --variable=pkgdatadir wayland-protocols)/staging/security-context/security-context-v1.xml
CFLAGS ?= -O2
CFLAGS += -Wall -Wextra $(shell pkg-config --cflags wayland-client)
LDLIBS  = $(shell pkg-config --libs wayland-client)
PREFIX ?= /usr/local

all: secctx sec_pulse

secctx: sec_ctx_wl.o security-context-v1-protocol.o
	$(CC) $(LDFLAGS) -o $@ $^ $(LDLIBS)

sec_ctx_wl.o: sec_ctx_wl.c security-context-v1-client-protocol.h

security-context-v1-client-protocol.h:
	wayland-scanner client-header $(PROTO) $@

security-context-v1-protocol.c:
	wayland-scanner private-code $(PROTO) $@

sec_pulse: sec_pulse.c
	$(CC) $(CFLAGS) $(LDFLAGS) -o $@ $<

install: secctx sec_pulse
	install -Dm755 secctx $(DESTDIR)$(PREFIX)/bin/secctx
	install -Dm755 sec_pulse $(DESTDIR)$(PREFIX)/bin/sec_pulse

clean:
	rm -f secctx sec_pulse *.o security-context-v1-client-protocol.h security-context-v1-protocol.c

.PHONY: all install clean
