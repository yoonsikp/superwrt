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
 *
 * Errors, the lock and CMD's end are also logged to syslog ("vtguard"), so a
 * session that keeps failing and being restarted shows up in logread.
 */
#include <errno.h>
#include <fcntl.h>
#include <linux/kd.h>
#include <linux/vt.h>
#include <signal.h>
#include <stdarg.h>
#include <stdio.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/wait.h>
#include <syslog.h>
#include <termios.h>
#include <unistd.h>

static pid_t child;

/* Report to stderr and syslog */
static void report(int prio, const char *fmt, ...)
{
	va_list ap;

	va_start(ap, fmt);
	fputs("vtguard: ", stderr);
	vfprintf(stderr, fmt, ap);
	fputc('\n', stderr);
	va_end(ap);

	va_start(ap, fmt);
	vsyslog(prio, fmt, ap);
	va_end(ap);
}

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

	openlog("vtguard", LOG_PID, LOG_DAEMON);

	tty = open("/dev/tty", O_RDWR | O_NOCTTY);
	if (tty < 0 || ioctl(tty, KDGKBMODE, &oldmode) < 0) {
		report(LOG_ERR, "not on a virtual console (no controlling VT): %s",
		       strerror(errno));
		return 2;
	}

	if (ioctl(tty, VT_LOCKSWITCH, 0) < 0 || ioctl(tty, KDSKBMODE, K_OFF) < 0) {
		report(LOG_ERR, "cannot lock the console: %s (needs root)", strerror(errno));
		ioctl(tty, VT_UNLOCKSWITCH, 0);
		return 2;
	}
	syslog(LOG_NOTICE, "console locked, running %s", argv[1]);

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
		report(LOG_ERR, "%s: %s", argv[1], strerror(errno));
		_exit(127);
	}
	if (child > 0) {
		while (waitpid(child, &status, 0) < 0 && errno == EINTR)
			;
	} else {
		report(LOG_ERR, "fork: %s", strerror(errno));
	}

	ioctl(tty, KDSKBMODE, oldmode);
	ioctl(tty, VT_UNLOCKSWITCH, 0);
	tcflush(tty, TCIFLUSH);

	if (child < 0)
		return 127;
	if (WIFEXITED(status))
		syslog(LOG_NOTICE, "%s exited with %d, console restored",
		       argv[1], WEXITSTATUS(status));
	else
		syslog(LOG_NOTICE, "%s killed by signal %d, console restored",
		       argv[1], WTERMSIG(status));
	return WIFEXITED(status) ? WEXITSTATUS(status) : 128 + WTERMSIG(status);
}
