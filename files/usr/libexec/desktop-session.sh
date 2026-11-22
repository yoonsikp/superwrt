#!/bin/sh
# tty1 session, started (and restarted) by procd from /etc/inittab:
#   tty1::respawn:/usr/libexec/desktop-session.sh
# No shell and no menu on the local console: the screen stays black and the
# console keyboard stays off (vtguard) until the desktop is up, and while it
# runs. If sway exits or crashes, procd runs this again: a fresh desktop.
# Admin access is over SSH, or by editing the GRUB command line.

CONTAINER=${CONTAINER:-jellyfin}
DESKTOP=${DESKTOP:-/root/sway.sh}     # inside the container

dmesg -n 1                            # kernel messages off this console
printf '\033[2J\033[H\033[?25l'       # clear screen, hide cursor
echo 0 > /sys/class/graphics/fbcon/cursor_blink 2>/dev/null

# Whole session under vtguard: VT switching locked, console keyboard off
exec vtguard sh -c '
	exec >/dev/null 2>&1 </dev/null
	until lxc-ls --running | grep -qw "$0" || lxc-start -n "$0"; do
		sleep 5
	done
	lxc-attach -n "$0" -- "$1"
	sleep 2                           # no tight restart loop if it fails fast
' "$CONTAINER" "$DESKTOP"
