#!/bin/sh
# A Debian amd64 container rootfs with Brave, nothing unique in it (machine-id, SSH host keys, logs, apt lists)
#   lxc/misc/build-brave-rootfs.sh [OUT.tar.gz]    (default brave-debian-trixie-amd64.tar.gz)
# Like lxc/desktop0/build-rootfs.sh: as a normal user it runs in a user namespace (needs uidmap and a range in
# /etc/subuid, /etc/subgid); not x86_64 (e.g. arm64): qemu-user-static. Owners are stored as the container
# sees them (root 0, users 1000). Env: REL=trixie, EXTRA_CA=FILE (trusted during the build only)
# Import on the box, desktop N unprivileged at N000000. The archive holds IDs only, no names, so BusyBox tar
# restores them as stored, setuid bits too (tested with OpenWrt 25.12's); it drops file capabilities (none here):
#   mkdir -p /srv/lxc/desktopN/rootfs && chown N000000:N000000 /srv/lxc/desktopN/rootfs
#   lxc-usernsexec -m b:0:N000000:65536 -- tar -xzf OUT.tar.gz -C /srv/lxc/desktopN/rootfs
# then its config as in lxc/desktop/desktop1.lxc.template (lxc.rootfs.path = dir:/srv/lxc/desktopN/rootfs)
set -eu

REL=${REL:-trixie} ARCH=amd64 SRV=https://images.linuxcontainers.org EXTRA_CA=${EXTRA_CA:-}
die() { echo "error: $*" >&2; exit 1; }
log() { echo "==> $*"; }
OUT=$(cd "$(dirname "${1:-.}")" && pwd)/$(basename "${1:-brave-debian-$REL-$ARCH.tar.gz}")

# Not root: again, in a user namespace with its own mounts and processes (gone when it ends)
if [ "$(id -u)" != 0 ]; then
	u=$(id -un)
	command -v newuidmap >/dev/null || die "newuidmap not found (apt install uidmap)"
	grep -q "^$u:" /etc/subuid && grep -q "^$u:" /etc/subgid || die "no range for $u in /etc/subuid, /etc/subgid"
	EXTRA_CA=${EXTRA_CA:+$(realpath "$EXTRA_CA")} exec unshare --map-root-user --map-auto --mount --pid --fork --kill-child -- "$0" "$OUT"
fi
[ "$(uname -m)" = x86_64 ] || [ -e /proc/sys/fs/binfmt_misc/qemu-x86_64 ] || die "not x86_64 and no qemu-x86_64 binfmt"

WORK=$(mktemp -d) R=$(mktemp -d)/rootfs
unmount() {
	for m in tmp dev proc; do   # user namespace: /dev's submounts are locked to it, umount -l takes the tree
		if mountpoint -q "$R/$m" 2>/dev/null; then umount -R "$R/$m" 2>/dev/null || umount -l "$R/$m"; fi
	done
}
cleanup() {
	unmount
	# never delete through a mount still there (the host's /dev)
	if grep -q " ${R%/rootfs}/" /proc/self/mounts; then echo "still mounted: ${R%/rootfs} left in place" >&2
	else rm -rf --one-file-system "$WORK" "${R%/rootfs}"; fi
}
trap cleanup EXIT INT TERM

# 1. The newest Debian image from the LXC image server, checked against its SHA256SUMS
path=$(curl -fsS "$SRV/meta/1.0/index-system" |
	awk -F';' -v r="$REL" -v a=$ARCH '$1 == "debian" && $2 == r && $3 == a && $4 == "default" { p = $6 } END { print p }')
case $path in /images/debian/*/) ;; *) die "no debian/$REL/$ARCH image on $SRV" ;; esac
log "debian $REL $ARCH, ${path%/}"
curl -fsS -o "$WORK/rootfs.tar.xz" "$SRV${path}rootfs.tar.xz"
sum=$(curl -fsS "$SRV${path}SHA256SUMS" | awk '$2 == "rootfs.tar.xz" { print $1 }')
echo "$sum  $WORK/rootfs.tar.xz" | sha256sum -c - >/dev/null || die "checksum mismatch: rootfs.tar.xz"
mkdir -p "$R"; tar -xJpf "$WORK/rootfs.tar.xz" --numeric-owner --xattrs --xattrs-include='*' -C "$R"

# 2. chroot: the host's DNS, no services started by packages
mount -t proc proc "$R/proc"
mount --rbind /dev "$R/dev"; mount --make-rslave "$R/dev"   # rslave: our umounts stay out of the host's /dev
mount -t tmpfs tmpfs "$R/tmp"
mv "$R/etc/resolv.conf" "$WORK/resolv.conf" 2>/dev/null || :
cp /etc/resolv.conf "$R/etc/resolv.conf"
printf '#!/bin/sh\nexit 101\n' > "$R/usr/sbin/policy-rc.d"; chmod 755 "$R/usr/sbin/policy-rc.d"
CA=usr/local/share/ca-certificates/build-extra.crt   # ca-certificates adds it to the bundle; out again in 4.
if [ -n "$EXTRA_CA" ]; then mkdir -p "$R/${CA%/*}"; cp "$EXTRA_CA" "$R/$CA"; fi
in_root() { chroot "$R" /usr/bin/env -i PATH=/usr/sbin:/usr/bin:/sbin:/bin DEBIAN_FRONTEND=noninteractive \
	${http_proxy:+http_proxy=$http_proxy} ${https_proxy:+https_proxy=$https_proxy} sh -euc "$1"; }

# 3. Brave, from its repository (brave.com/linux)
log "brave"
in_root '
	apt-get -qq update
	apt-get -qq install -y --no-install-recommends ca-certificates curl >/dev/null
	curl -fsSLo /usr/share/keyrings/brave-browser-archive-keyring.gpg \
		https://brave-browser-apt-release.s3.brave.com/brave-browser-archive-keyring.gpg
	echo "deb [signed-by=/usr/share/keyrings/brave-browser-archive-keyring.gpg] https://brave-browser-apt-release.s3.brave.com/ stable main" \
		> /etc/apt/sources.list.d/brave-browser-release.list
	apt-get -qq update
	apt-get -qq install -y brave-browser >/dev/null
	apt-get clean'

version=$(in_root "dpkg-query -W -f '\${Version}' brave-browser")

# ping for every user: Debian's ping has no capability, it needs ping_group_range, and systemd's
# "0 2147483647" is refused in a user namespace (wider than its map); this fits a 65536 map
mkdir -p "$R/etc/sysctl.d"; printf 'net.ipv4.ping_group_range = 0 65535\n' > "$R/etc/sysctl.d/60-ping-container.conf"

# 4. Nothing unique or left over: machine-id as the image has it (systemd makes one on first boot)
if [ -n "$EXTRA_CA" ]; then rm -f "$R/$CA"; in_root 'update-ca-certificates --fresh >/dev/null'; fi
unmount
rm -f "$R/usr/sbin/policy-rc.d" "$R/etc/resolv.conf"
mv "$WORK/resolv.conf" "$R/etc/resolv.conf" 2>/dev/null || :
echo uninitialized > "$R/etc/machine-id"
rm -rf "$R/var/lib/dbus/machine-id" "$R/var/lib/systemd/random-seed" "$R"/etc/ssh/ssh_host_* \
	"$R/root/.bash_history" "$R"/var/lib/apt/lists/* "$R"/var/cache/apt/*.bin "$R"/var/cache/debconf/*-old \
	"$R"/tmp/* "$R"/var/tmp/*
find "$R/var/log" -type f -exec truncate -s 0 {} +

# 5. Packed as stored: IDs without names (--numeric-owner: BusyBox can't map them to the box's users), xattrs
log "packing"
tar -czpf "$OUT" --numeric-owner --xattrs --xattrs-include='*' -C "$R" .
log "done: $OUT ($(du -h "$OUT" | cut -f1)), Brave $version"
