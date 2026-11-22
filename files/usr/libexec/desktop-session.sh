#!/bin/sh
# tty1 session, started (and restarted) by procd from /etc/inittab:
#   tty1::respawn:/usr/libexec/desktop-session.sh
# No shell and no menu on the local console. Starts the desktop container
# (which boots its own GUI), then keeps the console out of the way: black
# screen, no kernel messages, VT switching locked and console keyboard off
# (vtguard), for as long as the system runs.
# Admin access is over SSH, or by editing the GRUB command line.

CONTAINER=${CONTAINER:-jellyfin}

dmesg -n 1                            # kernel messages off this console
printf '\033[2J\033[H\033[?25l'       # clear screen, hide cursor
echo 0 > /sys/class/graphics/fbcon/cursor_blink 2>/dev/null

exec vtguard sh -c '
	lxc-ls --running | grep -qw "$0" || lxc-start -n "$0"
	while :; do sleep 3600; done
' "$CONTAINER" </dev/null >/dev/null 2>&1
