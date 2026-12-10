# For /etc/init.d/d0-service and /usr/bin/d0, which set SLOTS, DESKTOPS and RUNLXC and load the config.

# running_in FOLDER NAME: asked of the kernel, not of LXC (whose tools load the container's config).
# A running container's monitor listens on the socket "@FOLDER/NAME/command"; where that is too
# long (106 bytes and more), on "@lxc/HASH/command", HASH being FNV-1a (64 bit) of FOLDER/NAME
# (LXC 7.0: lxc_make_abstract_socket_name).
running_in() {
	local line sock="$1/$2/command"
	[ "$(printf %s "$sock" | wc -c)" -lt 106 ] || sock=lxc/$(/usr/libexec/d0-fnv1a "$1/$2")/command
	while read -r line; do
		case $line in *" @$sock") return 0 ;; esac   # a line ending in the socket's name
	done < /proc/net/unix
	return 1
}

# home NAME -> LXC's folder NAME runs from: sanitized, or the desktops' own (d0 start NAME --unsafe,
# or lxc-start by hand); fails if it runs from neither
home() {
	if running_in "$RUNLXC" "$1"; then echo "$RUNLXC"
	elif running_in "$DESKTOPS" "$1"; then echo "$DESKTOPS"
	else return 1
	fi
}

slot_of() {  # slot_of NAME -> its slot's number; fails if no enabled slot names it
	local n name off
	for n in $SLOTS; do
		config_get name "$n" container_name
		config_get_bool off "$n" disabled 0
		[ "$name" = "$1" ] && [ "$off" = 0 ] && { echo "$n"; return 0; }
	done
	return 1
}

# a desktop: a real folder with a config and a rootfs, no link on the way out of $DESKTOPS
exists() { [ -f "$DESKTOPS/$1/config" ] && [ -d "$DESKTOPS/$1/rootfs" ] && [ ! -L "$DESKTOPS/$1" ] && [ ! -L "$DESKTOPS/$1/rootfs" ]; }

# /proc/mounts has a folder's real path, and /run is a link (to /tmp/run)
is_mount() { grep -q " $(readlink -f "$1") " /proc/mounts; }
mounted() { is_mount "/run/d0-lxc/$1/$2"; }   # mounted N slot|dev
