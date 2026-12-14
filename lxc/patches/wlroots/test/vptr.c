// vptr: a virtual pointer that stays (wlr-virtual-pointer), moved by lines on stdin:
//   "m X Y"  move to X,Y (absolute, in a 1920x1080 extent)
// It exits at the end of stdin. For tests of a nested compositor's cursor.
// Build: wayland-scanner client-header wlr-virtual-pointer-unstable-v1.xml \
//            wlr-virtual-pointer-unstable-v1-client-protocol.h
//        wayland-scanner private-code wlr-virtual-pointer-unstable-v1.xml protocol.c
//        gcc -o vptr vptr.c protocol.c $(pkg-config --cflags --libs wayland-client)
// (the XML from wlroots' protocol/ folder)
#include <stdio.h>
#include <string.h>
#include <time.h>
#include <wayland-client.h>
#include "wlr-virtual-pointer-unstable-v1-client-protocol.h"

static struct wl_seat *seat;
static struct zwlr_virtual_pointer_manager_v1 *manager;

static void global(void *data, struct wl_registry *registry, uint32_t name,
		const char *interface, uint32_t version) {
	if (strcmp(interface, wl_seat_interface.name) == 0) {
		seat = wl_registry_bind(registry, name, &wl_seat_interface, 1);
	} else if (strcmp(interface, zwlr_virtual_pointer_manager_v1_interface.name) == 0) {
		manager = wl_registry_bind(registry, name, &zwlr_virtual_pointer_manager_v1_interface, 1);
	}
}

static void global_remove(void *data, struct wl_registry *registry, uint32_t name) {
}

static const struct wl_registry_listener listener = { global, global_remove };

int main(void) {
	struct wl_display *display = wl_display_connect(NULL);
	if (display == NULL) {
		fprintf(stderr, "vptr: no Wayland display\n");
		return 1;
	}
	wl_registry_add_listener(wl_display_get_registry(display), &listener, NULL);
	wl_display_roundtrip(display);
	if (manager == NULL) {
		fprintf(stderr, "vptr: no zwlr_virtual_pointer_manager_v1\n");
		return 1;
	}
	struct zwlr_virtual_pointer_v1 *pointer =
		zwlr_virtual_pointer_manager_v1_create_virtual_pointer(manager, seat);
	wl_display_roundtrip(display);
	char line[64];
	unsigned x, y;
	while (fgets(line, sizeof(line), stdin)) {
		if (sscanf(line, "m %u %u", &x, &y) == 2) {
			struct timespec now;
			clock_gettime(CLOCK_MONOTONIC, &now);
			uint32_t ms = now.tv_sec * 1000 + now.tv_nsec / 1000000;
			zwlr_virtual_pointer_v1_motion_absolute(pointer, ms, x, y, 1920, 1080);
			zwlr_virtual_pointer_v1_frame(pointer);
			wl_display_roundtrip(display);
		}
	}
	zwlr_virtual_pointer_v1_destroy(pointer);
	wl_display_roundtrip(display);
	return 0;
}
