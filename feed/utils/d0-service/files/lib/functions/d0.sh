# Shared by /etc/init.d/d0-service and /usr/bin/d0 (after /lib/functions.sh): the settings and the slots' folders.

SLOTS="1 2 3 4 5 6"
config_load d0-service
config_get DESKTOPS 0 desktops /srv/desktops
RUNLXC=/run/d0-lxc/lxc   # LXC's folder for the running desktops: NAME/config, sanitized
LXCPATH=$(sed -n 's/^[[:space:]]*lxc\.lxcpath[[:space:]]*=[[:space:]]*//p' /etc/lxc/lxc.conf 2>/dev/null)
LXCPATH=${LXCPATH:-/srv/lxc}   # LXC's own folder: not ours, but a desktop's name may run from there

# running_in FOLDER NAME: asked of the kernel, not of LXC (whose tools load the container's config).
# A running container's monitor listens on the socket "@FOLDER/NAME/command"; where that is too
# long (106 bytes and more), on "@lxc/HASH/command", HASH being FNV-1a (64 bit) of FOLDER/NAME
# (LXC 7.0: lxc_make_abstract_socket_name).
running_in() {
	local sock="$1/$2/command"
	[ "$(printf %s "$sock" | wc -c)" -lt 106 ] || sock=lxc/$(python3 -c 'import sys
h = 0xcbf29ce484222325
for b in sys.argv[1].encode(): h = (h ^ b) * 0x100000001b3 & 0xffffffffffffffff
print("%016x" % h)' "$1/$2")/command
	awk -v s=" @$sock" 'substr($0, length($0) - length(s) + 1) == s { found = 1 } END { exit !found }' /proc/net/unix
}
# a desktop: a real folder with a config and a rootfs, no link on the way out of $DESKTOPS
exists() { [ -f "$DESKTOPS/$1/config" ] && [ -d "$DESKTOPS/$1/rootfs" ] && [ ! -L "$DESKTOPS/$1" ] && [ ! -L "$DESKTOPS/$1/rootfs" ]; }
# home NAME -> LXC's folder NAME runs from: sanitized, or the desktops' own (d0 start NAME --unsafe,
# or lxc-start by hand); fails if it runs from neither
home() {
	running_in "$RUNLXC" "$1" && { echo "$RUNLXC"; return; }
	running_in "$DESKTOPS" "$1" && echo "$DESKTOPS"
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

# Every slot gets a private entry point: /run/d0-lxc/N, owned by its desktop's root
# (host uid N * 1000000, as d0-sanitize writes its ID range), 0700, with its slot
# folder bind-mounted at .../slot: LXC sets up a desktop's mounts as that user,
# which can't get through the root-only /run/d0. Beside it, .../dev: device files
# the host gives this desktop (its own tmpfs: /run is nodev). d0-sanitize writes
# the mount lines for both. Non-root host users get through neither folder.
# /run/d0-lxc/guard (empty) is for a container with its own config (lxc/misc/README.md,
# "By hand"): mounted with idmap=container, it can't start without an ID map.
# /proc/mounts has a folder's real path, and /run is a link (to /tmp/run)
is_mount() { grep -q " $(readlink -f "$1") " /proc/mounts; }
mounted() { is_mount "/run/d0-lxc/$1/$2"; }   # mounted N slot|dev
entry_point_up() {  # entry_point_up N: /run/d0-lxc/N, with the slot /run/d0/N at slot, and dev
	mkdir -p "/run/d0-lxc/$1/slot" "/run/d0-lxc/$1/dev"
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
	rmdir "/run/d0-lxc/$1/slot" "/run/d0-lxc/$1/dev" "/run/d0-lxc/$1" 2>/dev/null
	return 0
}
