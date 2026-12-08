/*
 * sec_ctx_wl: create a tagged Wayland socket (security-context-v1) for one
 * container and keep it alive.
 *
 *   sec_ctx_wl -e ENGINE -a APP_ID -i INSTANCE_ID SOCKET_PATH
 *
 * Connects to the compositor from WAYLAND_DISPLAY (the trusted, untagged
 * socket), creates a listening socket at SOCKET_PATH and hands it to the
 * compositor with the given tags. Every client that connects to SOCKET_PATH
 * is tagged by the compositor and denied privileged protocols.
 *
 * Unlike way-secure 0.2.0, this waits for the compositor to process the
 * commit (a roundtrip) before going idle: wlroots destroys an uncommitted
 * security context if its creator disconnects first, which made way-secure
 * fail most of the time with sway 1.11.
 *
 * It then stays connected and running:
 *   - while it runs, the compositor accepts new clients on SOCKET_PATH;
 *   - on SIGTERM/SIGINT, or when the compositor goes away, it exits, removes
 *     SOCKET_PATH, and the compositor stops accepting new clients there
 *     (clients already connected keep working).
 * A stale socket left at SOCKET_PATH (e.g. after a crash) is replaced.
 * Prints "ready" on stdout once SOCKET_PATH accepts connections.
 */
#define _GNU_SOURCE   // pipe2(): glibc declares it only with this (musl always)
#include <errno.h>
#include <fcntl.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/un.h>
#include <unistd.h>
#include <poll.h>
#include <wayland-client.h>
#include "security-context-v1-client-protocol.h"

static struct wp_security_context_manager_v1 *manager;
static volatile sig_atomic_t quit;

static void on_signal(int sig)
{
	(void)sig;
	quit = 1;
}

static void registry_global(void *data, struct wl_registry *registry,
		uint32_t name, const char *interface, uint32_t version)
{
	(void)data; (void)version;
	if (strcmp(interface, wp_security_context_manager_v1_interface.name) == 0)
		manager = wl_registry_bind(registry, name,
			&wp_security_context_manager_v1_interface, 1);
}

static void registry_global_remove(void *data, struct wl_registry *registry,
		uint32_t name)
{
	(void)data; (void)registry; (void)name;
}

static const struct wl_registry_listener registry_listener = {
	.global = registry_global,
	.global_remove = registry_global_remove,
};

static void usage(void)
{
	fprintf(stderr, "usage: sec_ctx_wl -e ENGINE -a APP_ID -i INSTANCE_ID SOCKET_PATH\n");
	exit(2);
}

static void die(const char *what)
{
	fprintf(stderr, "sec_ctx_wl: %s: %s\n", what, strerror(errno));
	exit(1);
}

/* Bind and listen on path, replacing a stale socket (never other files) */
static int listen_on(const char *path)
{
	struct sockaddr_un addr = { .sun_family = AF_UNIX };
	struct stat st;
	int fd;

	if (strlen(path) >= sizeof(addr.sun_path)) {
		fprintf(stderr, "sec_ctx_wl: socket path too long: %s\n", path);
		exit(1);
	}
	strcpy(addr.sun_path, path);

	if (lstat(path, &st) == 0) {
		if (!S_ISSOCK(st.st_mode)) {
			fprintf(stderr, "sec_ctx_wl: %s exists and is not a socket\n", path);
			exit(1);
		}
		unlink(path);
	}

	fd = socket(AF_UNIX, SOCK_STREAM | SOCK_CLOEXEC, 0);
	if (fd < 0)
		die("socket");
	if (bind(fd, (struct sockaddr *)&addr, sizeof(addr)) < 0)
		die("bind");
	if (listen(fd, 128) < 0)
		die("listen");
	return fd;
}

int main(int argc, char **argv)
{
	const char *engine = NULL, *app_id = NULL, *instance_id = NULL, *path;
	struct wp_security_context_v1 *context;
	struct wl_registry *registry;
	struct wl_display *display;
	int opt, listen_fd, close_pipe[2];

	while ((opt = getopt(argc, argv, "e:a:i:h")) != -1) {
		switch (opt) {
		case 'e': engine = optarg; break;
		case 'a': app_id = optarg; break;
		case 'i': instance_id = optarg; break;
		default: usage();
		}
	}
	if (optind != argc - 1 || !engine || !app_id || !instance_id)
		usage();
	path = argv[optind];

	display = wl_display_connect(NULL);
	if (!display) {
		fprintf(stderr, "sec_ctx_wl: cannot connect to the compositor (WAYLAND_DISPLAY)\n");
		return 1;
	}
	registry = wl_display_get_registry(display);
	wl_registry_add_listener(registry, &registry_listener, NULL);
	wl_display_roundtrip(display);
	if (!manager) {
		fprintf(stderr, "sec_ctx_wl: compositor has no wp_security_context_manager_v1"
			" (is this a tagged socket already, or an old compositor?)\n");
		return 1;
	}

	listen_fd = listen_on(path);
	if (pipe2(close_pipe, O_CLOEXEC) < 0)
		die("pipe");

	/* The compositor gets the read end; it stops accepting clients on
	 * listen_fd when our write end closes (i.e. when we exit). */
	context = wp_security_context_manager_v1_create_listener(manager,
		listen_fd, close_pipe[0]);
	wp_security_context_v1_set_sandbox_engine(context, engine);
	wp_security_context_v1_set_app_id(context, app_id);
	wp_security_context_v1_set_instance_id(context, instance_id);
	wp_security_context_v1_commit(context);

	/* Wait until the compositor has processed the commit */
	if (wl_display_roundtrip(display) < 0) {
		fprintf(stderr, "sec_ctx_wl: compositor rejected the security context (error %d)\n",
			wl_display_get_error(display));
		unlink(path);
		return 1;
	}
	wp_security_context_v1_destroy(context);
	wl_display_flush(display);
	close(listen_fd);       /* the compositor holds its own copies */
	close(close_pipe[0]);

	printf("ready\n");
	fflush(stdout);

	signal(SIGTERM, on_signal);
	signal(SIGINT, on_signal);
	signal(SIGHUP, on_signal);

	/* Stay connected: exit when asked to, or when the compositor goes away */
	while (!quit) {
		struct pollfd pfd = { .fd = wl_display_get_fd(display), .events = POLLIN };

		if (poll(&pfd, 1, -1) < 0) {
			if (errno == EINTR)
				continue;
			break;
		}
		if (pfd.revents & (POLLHUP | POLLERR))
			break;
		if (wl_display_dispatch(display) < 0)
			break;
	}

	unlink(path);
	close(close_pipe[1]);   /* compositor stops accepting on path */
	wl_display_disconnect(display);
	return 0;
}
