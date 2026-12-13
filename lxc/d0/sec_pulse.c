// sec_pulse: a PulseAudio native-protocol proxy that blocks recording.
//   sec_pulse [-a] LISTEN_SOCKET UPSTREAM_SOCKET
// -a: full access, every command passed on (recording included) but loading
// and unloading modules, for a desktop with audio_full=1 in the host's
// /etc/config/d0
// Clients connect to LISTEN_SOCKET (at most MAX_CLIENTS at a time); each
// connection is relayed to UPSTREAM_SOCKET packet by packet. Client
// commands are checked against an allowlist, statelessly (by command
// number only): playback, volume and mute, listing devices pass; lists of
// other programs (modules, clients, streams, recordings, samples) are
// answered empty, so a desktop doesn't see the others' apps or titles;
// anything else (recording from the mic or an output's monitor, loading
// modules, killing or moving others' streams, changing the default device,
// suspending devices, card profiles and ports, ...) gets "access denied"
// and never reaches the server. Needs the server started with --disable-shm (no
// shared memory or passed file descriptors: all audio goes through the
// socket). In d0, display-init runs one per slot as user "audio".
#define _GNU_SOURCE
#include <arpa/inet.h>
#include <errno.h>
#include <poll.h>
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/un.h>
#include <sys/wait.h>
#include <unistd.h>

#define DESC_LEN 20                    // 5 x uint32: length, channel, offset hi/lo, flags
#define FRAME_MAX (16u * 1024 * 1024)  // as PulseAudio's FRAME_SIZE_MAX_ALLOW
#define CONTROL 0xffffffffu            // channel of command packets
#define TAG_U32 'L'
#define CMD_ERROR 0
#define CMD_REPLY 2
#define CMD_LOAD_MODULE 51
#define CMD_UNLOAD_MODULE 52
#define ERR_ACCESS 1
#define ERR_NOENTITY 5
#define MAX_CLIENTS 32                 // connections per socket (one process each)

static int full_access;                 // -a: every command passed on but modules

// Client commands passed on (PulseAudio 17 native-common.h numbers). Not
// here, among others: 19 remove sample, 44/45 default sink/source, 67 move
// sink input, 70/71 suspend, 90 card profile, 96/97 ports, 100 latency
// offset: they change things for every desktop and the host; 37/69 stream
// volume and mute (by index: another desktop's stream too; apps whose
// volume slider uses them get "access denied"), 38/40 input (mic) volume
// and mute. Output volume and mute (36, 39) stay: shared by all desktops,
// so a desktop can turn it down for the others (an annoyance, no leak)
static const unsigned char allowed[] = {
	3, 4,                // create/delete playback stream
	8, 9, 10, 11,        // auth, set client name, lookup sink/source
	12, 13, 14,          // drain, stat, playback latency
	15, 16, 17, 18,      // sample cache: upload, play
	20, 21, 22, 23, 24,  // server, sink and source info (and lists)
	35,                  // subscribe
	36, 39,              // sink (output) volume and mute
	41, 42, 43,          // cork, flush, trigger playback stream
	46,                  // playback stream name
	60,                  // prebuf playback stream
	72, 74,              // playback buffer attr/rate
	81, 82, 84, 85,      // playback stream/client proplist update/remove
	88, 89,              // card info (and list)
};
// Lists of other programs, answered empty; their single-entry forms (one
// less) with "no such entity", as for an entry that is gone
static const unsigned char emptied[] = {
	26, 28, 30, 32, 34,  // module, client, sink input, source output, sample lists
};
static int is_emptied(uint32_t cmd)
{
	for (size_t i = 0; i < sizeof(emptied); i++)
		if (emptied[i] == cmd || emptied[i] - 1u == cmd)
			return 1;
	return 0;
}

static int is_allowed(uint32_t cmd)
{
	for (size_t i = 0; i < sizeof(allowed); i++)
		if (allowed[i] == cmd)
			return 1;
	return 0;
}

static int is_refused(uint32_t cmd)
{
	// full access: all but loading or unloading a module, which would run in
	// the host's PulseAudio (as user pulse, outside d0)
	if (full_access)
		return cmd == CMD_LOAD_MODULE || cmd == CMD_UNLOAD_MODULE;
	return !is_allowed(cmd);
}

static int read_full(int fd, void *buf, size_t n)
{
	for (size_t got = 0; got < n;) {
		ssize_t r = read(fd, (char *)buf + got, n - got);
		if (r < 0 && errno == EINTR)
			continue;
		if (r <= 0)
			return -1;
		got += r;
	}
	return 0;
}

static int write_full(int fd, const void *buf, size_t n)
{
	for (size_t done = 0; done < n;) {
		ssize_t w = write(fd, (const char *)buf + done, n - done);
		if (w < 0 && errno == EINTR)
			continue;
		if (w <= 0)
			return -1;
		done += w;
	}
	return 0;
}

// One packet (descriptor + payload) into *buf; returns its payload length or -1
static long read_packet(int fd, unsigned char **buf)
{
	uint32_t desc[5], len;

	if (read_full(fd, desc, DESC_LEN))
		return -1;
	len = ntohl(desc[0]);
	if (len > FRAME_MAX)
		return -1;
	*buf = malloc(DESC_LEN + len);
	if (!*buf)
		return -1;
	memcpy(*buf, desc, DESC_LEN);
	if (read_full(fd, *buf + DESC_LEN, len)) {
		free(*buf);
		return -1;
	}
	return len;
}

static uint32_t get_u32(const unsigned char *p)
{
	return (uint32_t)p[0] << 24 | p[1] << 16 | p[2] << 8 | p[3];
}

static void put_u32(unsigned char *p, uint32_t v)
{
	p[0] = v >> 24; p[1] = v >> 16; p[2] = v >> 8; p[3] = v;
}

// Answer the command with sequence number tag ourselves: an error (err),
// or with err 0 an empty reply (an empty list)
static int answer(int client, uint32_t tag, uint32_t err)
{
	unsigned char pkt[DESC_LEN + 15] = { 0 };
	unsigned char *t = pkt + DESC_LEN;
	uint32_t len = err ? 15 : 10;

	put_u32(pkt, len);
	put_u32(pkt + 4, CONTROL);
	t[0] = TAG_U32; put_u32(t + 1, err ? CMD_ERROR : CMD_REPLY);
	t[5] = TAG_U32; put_u32(t + 6, tag);
	t[10] = TAG_U32; put_u32(t + 11, err);
	return write_full(client, pkt, DESC_LEN + len);
}

static void relay(int client, const char *upstream_path)
{
	struct sockaddr_un sa = { .sun_family = AF_UNIX };
	struct pollfd p[2];
	int server = socket(AF_UNIX, SOCK_STREAM | SOCK_CLOEXEC, 0);

	strncpy(sa.sun_path, upstream_path, sizeof(sa.sun_path) - 1);
	if (server < 0 || connect(server, (struct sockaddr *)&sa, sizeof(sa)) < 0) {
		perror("sec_pulse: upstream");
		return;
	}
	p[0] = (struct pollfd){ .fd = client, .events = POLLIN };
	p[1] = (struct pollfd){ .fd = server, .events = POLLIN };
	for (;;) {
		unsigned char *pkt;
		long len;

		if (poll(p, 2, -1) < 0) {
			if (errno == EINTR)
				continue;
			return;
		}
		if (p[1].revents) {             // server -> client: as is
			if ((len = read_packet(server, &pkt)) < 0)
				return;
			if (write_full(client, pkt, DESC_LEN + len)) {
				free(pkt);
				return;
			}
			free(pkt);
		}
		if (p[0].revents) {             // client -> server: commands checked
			uint32_t channel, cmd, tag;

			if ((len = read_packet(client, &pkt)) < 0)
				return;
			channel = get_u32(pkt + 4);
			if (channel == CONTROL) {
				const unsigned char *t = pkt + DESC_LEN;

				// a command starts with two u32: command, tag
				if (len < 10 || t[0] != TAG_U32 || t[5] != TAG_U32) {
					free(pkt);
					return;
				}
				cmd = get_u32(t + 1);
				tag = get_u32(t + 6);
				if (!full_access && is_emptied(cmd)) {
					free(pkt);
					if (answer(client, tag, cmd % 2 ? ERR_NOENTITY : 0))
						return;
					continue;
				}
				if (is_refused(cmd)) {
					fprintf(stderr, "sec_pulse: refused command %u\n", cmd);
					free(pkt);
					if (answer(client, tag, ERR_ACCESS))
						return;
					continue;
				}
			}
			if (write_full(server, pkt, DESC_LEN + len)) {
				free(pkt);
				return;
			}
			free(pkt);
		}
	}
}

// Connections being relayed (child processes), counted down as they exit
static volatile sig_atomic_t clients;

static void on_child(int sig)
{
	int saved = errno;

	(void)sig;
	while (waitpid(-1, NULL, WNOHANG) > 0)
		clients--;
	errno = saved;
}

int main(int argc, char **argv)
{
	struct sockaddr_un sa = { .sun_family = AF_UNIX };
	struct sigaction sc = { .sa_handler = on_child, .sa_flags = SA_RESTART | SA_NOCLDSTOP };
	sigset_t chld;
	int lfd;

	if (argc == 4 && strcmp(argv[1], "-a") == 0) {
		full_access = 1;
		argv++;
		argc--;
	}
	if (argc != 3 || strlen(argv[1]) >= sizeof(sa.sun_path)) {
		fprintf(stderr, "usage: sec_pulse [-a] LISTEN_SOCKET UPSTREAM_SOCKET\n");
		return 2;
	}
	sigaction(SIGCHLD, &sc, NULL);
	signal(SIGPIPE, SIG_IGN);
	sigemptyset(&chld);
	sigaddset(&chld, SIGCHLD);
	strcpy(sa.sun_path, argv[1]);
	unlink(argv[1]);
	lfd = socket(AF_UNIX, SOCK_STREAM | SOCK_CLOEXEC, 0);
	if (lfd < 0 || bind(lfd, (struct sockaddr *)&sa, sizeof(sa)) < 0 || listen(lfd, 16) < 0) {
		perror("sec_pulse: listen");
		return 1;
	}
	chmod(argv[1], 0777);               // access is decided by the folder
	for (;;) {
		int c = accept4(lfd, NULL, NULL, SOCK_CLOEXEC);
		pid_t pid;

		if (c < 0) {
			if (errno != EINTR)
				sleep(1);           // e.g. out of file descriptors: don't spin
			continue;
		}
		if (clients >= MAX_CLIENTS) {
			fprintf(stderr, "sec_pulse: %d connections, refusing another\n", MAX_CLIENTS);
			close(c);
			continue;
		}
		sigprocmask(SIG_BLOCK, &chld, NULL);    // count it before it can exit
		pid = fork();
		if (pid == 0) {
			signal(SIGCHLD, SIG_DFL);
			sigprocmask(SIG_UNBLOCK, &chld, NULL);
			close(lfd);
			relay(c, argv[2]);
			_exit(0);
		}
		if (pid > 0)
			clients++;
		sigprocmask(SIG_UNBLOCK, &chld, NULL);
		close(c);
	}
}
