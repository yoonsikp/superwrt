# desktop0 setup, shared by /etc/init.d/desktop and preinit (80_mount_root: the overlay
# passphrase on the screen). Needs SYSPATH (desktop0's LXC directory) and SLOTS.

# desktop0 is unprivileged (host uid/gid D0_ID, 100000: its config): LXC sets up its
# mounts as that user, which can't pass the root-only /run/desktop. Its entry
# point /run/desktop-lxc/0 (D0_ID, 0700) holds a bind mount of each folder it
# needs. Device nodes: card* and input event* group D0_ID (its root: seatd),
# renderD* 0666 (rendering only: sway and the desktops render through it);
# later ones by /etc/hotplug.d/{drm,input}/50-desktop0.
D0=/run/desktop-lxc/0
D0_ID=$(sed -n 's/^lxc.idmap = u 0 \([0-9][0-9]*\) .*/\1/p' "$SYSPATH/desktop0/config")   # what lxc-start uses

desktop0_up() {
	local n f
	[ -n "$D0_ID" ] || { logger -t desktop "desktop0: no uid line in its config"; return 1; }
	# With newuidmap installed (lxc-unprivileged), lxc-start maps IDs through
	# it even as root, and newuidmap only allows ranges root holds in
	# /etc/subuid, /etc/subgid: without "root:D0_ID:65536" there, desktop0
	# fails with 'newuidmap: uid range [0-65536) -> [100000-165536) not allowed'
	for f in /etc/subuid /etc/subgid; do
		grep -qx "root:$D0_ID:65536" "$f" 2>/dev/null || echo "root:$D0_ID:65536" >> "$f"
	done
	mkdir -p "$D0"
	chmod 711 /run/desktop-lxc
	chmod 700 "$D0"
	chown "$D0_ID:$D0_ID" "$D0"
	for n in $SLOTS; do
		mkdir -p "$D0/$n-wayland" "$D0/$n-pulse"
		grep -q " $D0/$n-wayland " /proc/mounts || mount --bind "/run/desktop/$n/wayland" "$D0/$n-wayland"
		grep -q " $D0/$n-pulse " /proc/mounts || mount --bind "/run/desktop/$n/pulse" "$D0/$n-pulse"
	done
	if [ -d /run/desktop/login ]; then
		mkdir -p "$D0/login"
		grep -q " $D0/login " /proc/mounts || mount --bind /run/desktop/login "$D0/login"
	fi
	if [ -d /run/pulse-share ]; then
		mkdir -p "$D0/pulse-share"
		grep -q " $D0/pulse-share " /proc/mounts || mount --bind /run/pulse-share "$D0/pulse-share"
	fi
	for f in /dev/dri/card* /dev/input/event*; do [ -c "$f" ] && chgrp "$D0_ID" "$f" && chmod 660 "$f"; done
	for f in /dev/dri/renderD*; do [ -c "$f" ] && chmod 666 "$f"; done
}

desktop0_down() {
	local n
	# the bind mounts desktop0_up made (the folders they show stay)
	for n in $SLOTS; do
		umount "$D0/$n-wayland" "$D0/$n-pulse" 2>/dev/null
	done
	umount "$D0/login" "$D0/pulse-share" 2>/dev/null

	# then the empty mount points and the entry point; rmdir only removes empty
	# folders, so one whose umount failed is left alone
	rmdir "$D0"/* 2>/dev/null
	rmdir "$D0" 2>/dev/null
	return 0
}
