#!/bin/sh
# Console menu on tty1, run by /etc/inittab instead of login.sh:
#   1) root shell  - asks for the root password (set one with passwd!)
#   2) desktop     - starts sway in the LXC container, no password
#
# While the desktop runs, the console is switched to an unused VT, so keys
# typed in sway go there (nothing reads it) instead of to this menu/shell.
# sway in the container never takes the VT itself, so without this every
# key would also be typed into the console, and Ctrl+C would signal it.

CONTAINER=${CONTAINER:-jellyfin}
DESKTOP=${DESKTOP:-/root/sway.sh}     # inside the container
MENU_VT=1 DESKTOP_VT=7
export TERM=${TERM:-linux}

trap '' INT QUIT TSTP                 # console Ctrl+C/Ctrl+Z can't kill the menu

# Throw away keys queued on this console (e.g. after Ctrl+Alt+F1 in sway)
drain() { while read -r -s -n 64 -t 0.2 _; do :; done; }

desktop() {
	lxc-ls --running | grep -qw "$CONTAINER" || lxc-start -n "$CONTAINER" || {
		echo "container $CONTAINER did not start"; sleep 3; return
	}
	chvt $DESKTOP_VT
	# Background job: a non-interactive shell makes it ignore SIGINT/SIGQUIT
	lxc-attach -n "$CONTAINER" -- "$DESKTOP" </dev/null >/dev/null 2>&1 &
	wait $!
	chvt $MENU_VT
	drain
}

while :; do
	clear
	echo "$(cat /proc/sys/kernel/hostname)"
	echo
	echo "  1) root shell"
	echo "  2) desktop"
	echo
	printf '> '
	read -r choice || exit 0
	case $choice in
		1) ( trap - INT QUIT TSTP; exec /bin/login root ) ;;
		2) desktop ;;
	esac
done
