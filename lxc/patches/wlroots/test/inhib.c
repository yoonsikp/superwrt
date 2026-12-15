// inhib: a 64x64 window that holds an idle inhibitor (idle-inhibit-unstable-v1), for the
// idle-inhibit-forward test. SIGUSR1 drops the inhibitor, SIGUSR2 takes it again.
// Build: wayland-scanner {client-header,private-code} for xdg-shell and idle-inhibit, then
//   cc inhib.c xdg-shell.c idle-inhibit.c -lwayland-client -o inhib
#define _GNU_SOURCE
#include <signal.h>
#include <stdio.h>
#include <string.h>
#include <sys/mman.h>
#include <unistd.h>
#include <wayland-client.h>
#include "xdg-shell-client-protocol.h"
#include "idle-inhibit-unstable-v1-client-protocol.h"

static struct wl_compositor *compositor;
static struct wl_shm *shm;
static struct xdg_wm_base *wm_base;
static struct zwp_idle_inhibit_manager_v1 *inhibit_manager;
static volatile sig_atomic_t want = 1;   // set by the signals; applied in the loop

static void global(void *data, struct wl_registry *reg, uint32_t name, const char *iface, uint32_t ver) {
	if (!strcmp(iface, wl_compositor_interface.name))
		compositor = wl_registry_bind(reg, name, &wl_compositor_interface, 4);
	else if (!strcmp(iface, wl_shm_interface.name))
		shm = wl_registry_bind(reg, name, &wl_shm_interface, 1);
	else if (!strcmp(iface, xdg_wm_base_interface.name))
		wm_base = wl_registry_bind(reg, name, &xdg_wm_base_interface, 1);
	else if (!strcmp(iface, zwp_idle_inhibit_manager_v1_interface.name))
		inhibit_manager = wl_registry_bind(reg, name, &zwp_idle_inhibit_manager_v1_interface, 1);
}
static void global_remove(void *data, struct wl_registry *reg, uint32_t name) {}
static const struct wl_registry_listener registry_listener = { global, global_remove };

static void ping(void *data, struct xdg_wm_base *b, uint32_t serial) { xdg_wm_base_pong(b, serial); }
static const struct xdg_wm_base_listener wm_base_listener = { ping };

static int configured;
static void surface_configure(void *data, struct xdg_surface *s, uint32_t serial) {
	xdg_surface_ack_configure(s, serial);
	configured = 1;
}
static const struct xdg_surface_listener surface_listener = { surface_configure };

static void on_usr1(int s) { want = 0; }
static void on_usr2(int s) { want = 1; }

int main(void) {
	struct wl_display *dpy = wl_display_connect(NULL);
	if (!dpy) { perror("connect"); return 1; }
	struct wl_registry *reg = wl_display_get_registry(dpy);
	wl_registry_add_listener(reg, &registry_listener, NULL);
	wl_display_roundtrip(dpy);
	if (!compositor || !shm || !wm_base || !inhibit_manager) { fprintf(stderr, "missing globals\n"); return 1; }
	xdg_wm_base_add_listener(wm_base, &wm_base_listener, NULL);

	struct wl_surface *surface = wl_compositor_create_surface(compositor);
	struct xdg_surface *xs = xdg_wm_base_get_xdg_surface(wm_base, surface);
	xdg_surface_add_listener(xs, &surface_listener, NULL);
	struct xdg_toplevel *top = xdg_surface_get_toplevel(xs);
	xdg_toplevel_set_title(top, "inhib");
	wl_surface_commit(surface);
	while (!configured && wl_display_dispatch(dpy) != -1);

	int w = 64, h = 64, stride = w * 4, size = stride * h;   // one grey buffer, to map the window
	int fd = memfd_create("inhib", 0);
	ftruncate(fd, size);
	memset(mmap(NULL, size, PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0), 0x80, size);
	struct wl_shm_pool *pool = wl_shm_create_pool(shm, fd, size);
	struct wl_buffer *buf = wl_shm_pool_create_buffer(pool, 0, w, h, stride, WL_SHM_FORMAT_XRGB8888);
	wl_surface_attach(surface, buf, 0, 0);
	wl_surface_commit(surface);

	signal(SIGUSR1, on_usr1);
	signal(SIGUSR2, on_usr2);
	struct zwp_idle_inhibitor_v1 *inhibitor = NULL;
	for (;;) {
		if (want && !inhibitor) {
			inhibitor = zwp_idle_inhibit_manager_v1_create_inhibitor(inhibit_manager, surface);
			fprintf(stderr, "inhib: inhibitor on\n");
		} else if (!want && inhibitor) {
			zwp_idle_inhibitor_v1_destroy(inhibitor);
			inhibitor = NULL;
			fprintf(stderr, "inhib: inhibitor off\n");
		}
		wl_display_flush(dpy);
		wl_display_roundtrip(dpy);
		usleep(100000);
	}
}
