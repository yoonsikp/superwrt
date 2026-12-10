# Shared by /etc/init.d/d0-service and /usr/bin/d0 (after /lib/functions.sh): the settings and the slots' folders.

SLOTS="1 2 3 4 5 6"
config_load d0-service
config_get DESKTOPS 0 desktops /srv/desktops
RUNLXC=/run/d0-lxc/lxc      # LXC's folder for the running desktops: NAME/config, sanitized
UNSAFE=/run/d0-lxc/unsafe   # NAME there: started with its own config (d0 start NAME --unsafe)

# running_in FOLDER NAME. --filter: lxc-ls loads the config of every container it lists
running_in() {
	lxc-ls -P "$1" --running -1 --filter "^$(printf %s "$2" | sed 's/[][\\.*^$+?(){}|]/\\&/g')\$" 2>/dev/null |
		grep -qxF -- "$2"
}
# a desktop: a real folder with a config and a rootfs, no link on the way out of $DESKTOPS
exists() { [ -f "$DESKTOPS/$1/config" ] && [ -d "$DESKTOPS/$1/rootfs" ] && [ ! -L "$DESKTOPS/$1" ] && [ ! -L "$DESKTOPS/$1/rootfs" ]; }
# LXC's folder for desktop NAME: the desktops' own if it was started --unsafe
home() { [ -e "$UNSAFE/$1" ] && echo "$DESKTOPS" || echo "$RUNLXC"; }
running() { running_in "$(home "$1")" "$1"; }   # running NAME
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
