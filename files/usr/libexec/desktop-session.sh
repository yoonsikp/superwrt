#!/bin/sh
# tty1 session, started (and restarted) by procd from /etc/inittab:
#   tty1::respawn:/usr/libexec/desktop-session.sh
# procd runs "respawn" entries before the boot scripts, so the console is
# locked from the start of boot. No shell and no menu on the local console:
# black screen, no kernel messages, VT switching locked and console keyboard
# off (vtguard), for as long as the system runs.
# The desktop container is started by /etc/init.d/desktop (S99).
# Admin access is over SSH, or by editing the GRUB command line.

dmesg -n 1                            # kernel messages off this console
printf '\033[2J\033[H\033[?25l'       # clear screen, hide cursor
echo 0 > /sys/class/graphics/fbcon/cursor_blink 2>/dev/null

command -v vtguard >/dev/null || {
	logger -t desktop-session "vtguard not installed: console NOT locked"
	exec sleep 2147483647             # don't respawn in a loop
}
exec vtguard sh -c 'while :; do sleep 3600; done' </dev/null >/dev/null 2>&1
