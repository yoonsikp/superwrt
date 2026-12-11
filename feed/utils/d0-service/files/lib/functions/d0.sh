# For /etc/init.d/d0 and /usr/bin/d0-ls, d0-start, d0-stop, d0-attach, which load the config first
# (config_load d0).

SLOTS="1 2 3 4 5 6"
config_get DESKTOPS_PATH 0 desktops /srv/desktops   # the desktops' folder: NAME/config, NAME/rootfs
LXCPATH=$(sed -n 's/^[[:space:]]*lxc\.lxcpath[[:space:]]*=[[:space:]]*//p' \
	/etc/lxc/lxc.conf 2>/dev/null)
LXCPATH=${LXCPATH:-/srv/lxc}   # LXC's own folder: not ours, but a desktop's name may run from there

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

# home NAME -> LXC's folder NAME runs from: the caller's $RUNLXC (sanitized), the desktops' own
# (d0-start NAME --unsafe), or LXC's own (lxc-start by hand); fails if it runs from none
home() {
	if running_in "$RUNLXC" "$1"; then echo "$RUNLXC"
	elif running_in "$DESKTOPS_PATH" "$1"; then echo "$DESKTOPS_PATH"
	elif running_in "$LXCPATH" "$1"; then echo "$LXCPATH"
	else return 1
	fi
}

# is_name NAME: a desktop's name, which is a folder's name and must not read as an option
is_name() {
	case $1 in ''|-*|*/*|.|..) return 1 ;; esac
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

# a desktop: a real folder with a config and a rootfs, no link on the way out of $DESKTOPS_PATH
exists() { [ -f "$DESKTOPS_PATH/$1/config" ] && [ -d "$DESKTOPS_PATH/$1/rootfs" ] && [ ! -L "$DESKTOPS_PATH/$1" ] && [ ! -L "$DESKTOPS_PATH/$1/rootfs" ]; }

# /proc/mounts has a folder's real path, and /run is a link (to /tmp/run)
is_mount() { grep -q " $(readlink -f "$1") " /proc/mounts; }
mounted() { is_mount "/run/d0-lxc/$1/$2"; }   # mounted N slot|dev

# Every slot gets a private entry point: /run/d0-lxc/N, owned by its desktop's root
# (host uid N * 1000000, as d0-sanitize writes its ID range), 0700, with its slot
# folder bind-mounted at .../slot: LXC sets up a desktop's mounts as that user,
# which can't get through the root-only /run/d0. Beside it, .../dev: device files
# the host gives this desktop (its own tmpfs: /run is nodev). d0-sanitize writes
# the mount lines for both. Non-root host users get through neither folder.
# .../share is empty for now: d0-sanitize mounts it at /mnt/share, and LXC logs
# an error for a mount whose source is missing, even an optional one.
# /run/d0-lxc/guard (empty) is for a container with its own config (lxc/misc/README.md,
# "By hand"): mounted with idmap=container, it can't start without an ID map.
entry_point_up() {  # entry_point_up N: /run/d0-lxc/N, with the slot /run/d0/N at slot, and dev
	mkdir -p "/run/d0-lxc/$1/slot" "/run/d0-lxc/$1/dev" "/run/d0-lxc/$1/share"
	chmod 711 /run/d0-lxc
	chmod 700 "/run/d0-lxc/$1"
	chown "$(($1 * 1000000)):$(($1 * 1000000))" "/run/d0-lxc/$1"
	mounted "$1" slot || mount --bind "/run/d0/$1" "/run/d0-lxc/$1/slot"
	mounted "$1" dev || mount -t tmpfs -o nosuid,noexec,mode=755,size=64k tmpfs "/run/d0-lxc/$1/dev"
}
entry_point_down() {
	[ -d "/run/d0-lxc/$1" ] || return 0
	mounted "$1" slot && umount "/run/d0-lxc/$1/slot"
	mounted "$1" dev && umount "/run/d0-lxc/$1/dev"
	rmdir "/run/d0-lxc/$1/slot" "/run/d0-lxc/$1/dev" "/run/d0-lxc/$1/share" "/run/d0-lxc/$1" 2>/dev/null
	return 0
}
