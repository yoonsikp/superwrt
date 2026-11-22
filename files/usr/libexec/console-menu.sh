#!/bin/sh
# Console menu on tty1, run by /etc/inittab instead of login.sh:
#   1) root shell  - asks for the root password (set one with passwd!)
#   2) desktop     - starts sway in the LXC container, no password
#
# While the desktop runs, vtguard locks VT switching and turns this
# console's keyboard off. sway in the container never takes the VT itself,
# so without this every key typed in sway would also be typed into the
# console, and Ctrl+C / Ctrl+Alt+Fn / Ctrl+Alt+Del would act on it.

CONTAINER=${CONTAINER:-jellyfin}
DESKTOP=${DESKTOP:-/root/sway.sh}     # inside the container
export TERM=${TERM:-linux}

trap '' INT QUIT TSTP                 # console Ctrl+C/Ctrl+Z can't kill the menu

desktop() {
	lxc-ls --running | grep -qw "$CONTAINER" || lxc-start -n "$CONTAINER" || {
		echo "container $CONTAINER did not start"; sleep 3; return
	}
	vtguard lxc-attach -n "$CONTAINER" -- "$DESKTOP" </dev/null >/dev/null 2>&1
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
