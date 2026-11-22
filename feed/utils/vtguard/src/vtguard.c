/*
 * vtguard: keep the Linux console out of the way while a program runs.
 *
 *   vtguard CMD [ARGS...]
 *
 * Run from a virtual console (e.g. tty1). While CMD runs:
 *   - VT switching is locked (VT_LOCKSWITCH): Ctrl+Alt+Fn does nothing;
 *   - this VT's keyboard is off (KDSKBMODE K_OFF): keys don't reach the
 *     console, so nothing is typed into it and Ctrl+C / Ctrl+Alt+Del do
 *     nothing.
 * A graphical session reading evdev directly (sway via libinput) still gets
 * every key; only the console's own keyboard handling is off.
 * Afterwards the keyboard mode is restored, switching unlocked and any
 * queued console input discarded. Exit status is CMD's.
 */
#include <errno.h>
#include <fcntl.h>
#include <linux/kd.h>
#include <linux/vt.h>
#include <signal.h>
#include <stdio.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/wait.h>
#include <termios.h>
#include <unistd.h>

static pid_t child;

static void forward(int sig)
{
	if (child > 0)
		kill(child, sig);
}

int main(int argc, char **argv)
{
	int tty, oldmode, status = 0;

	if (argc < 2) {
		fprintf(stderr, "usage: vtguard CMD [ARGS...]\n");
		return 2;
	}

	tty = open("/dev/tty", O_RDWR | O_NOCTTY);
	if (tty < 0 || ioctl(tty, KDGKBMODE, &oldmode) < 0) {
		fprintf(stderr, "vtguard: not on a virtual console: %s\n", strerror(errno));
		return 2;
	}

	if (ioctl(tty, VT_LOCKSWITCH, 0) < 0 || ioctl(tty, KDSKBMODE, K_OFF) < 0) {
		fprintf(stderr, "vtguard: %s (needs root)\n", strerror(errno));
		ioctl(tty, VT_UNLOCKSWITCH, 0);
		return 2;
	}

	/* Keep running until CMD ends, so the console is always restored */
	signal(SIGINT, SIG_IGN);
	signal(SIGQUIT, SIG_IGN);
	signal(SIGTSTP, SIG_IGN);
	signal(SIGHUP, forward);
	signal(SIGTERM, forward);

	child = fork();
	if (child == 0) {
		signal(SIGINT, SIG_DFL);
		signal(SIGQUIT, SIG_DFL);
		signal(SIGTSTP, SIG_DFL);
		close(tty);
		execvp(argv[1], argv + 1);
		fprintf(stderr, "vtguard: %s: %s\n", argv[1], strerror(errno));
		_exit(127);
	}
	if (child > 0) {
		while (waitpid(child, &status, 0) < 0 && errno == EINTR)
			;
	}

	ioctl(tty, KDSKBMODE, oldmode);
	ioctl(tty, VT_UNLOCKSWITCH, 0);
	tcflush(tty, TCIFLUSH);

	if (child < 0)
		return 127;
	return WIFEXITED(status) ? WEXITSTATUS(status) : 128 + WTERMSIG(status);
}
