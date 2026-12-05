#!/bin/sh -eu
# Debian amd64 container rootfs with Brave, nothing unique (machine-id, apt lists) -> OUTPUT.tar.gz, numeric IDs
# Run as a normal user: a user namespace (uidmap, ranges in /etc/subuid, /etc/subgid); not x86_64: qemu-user-static
# Import as desktop N, rootfs dir owned N000000 (OpenWrt's BusyBox tar keeps the IDs and setuid bits):
#   lxc-usernsexec -m b:0:N000000:65536 -- tar -xzf OUTPUT.tar.gz -C /srv/lxc/desktopN/rootfs
# ping_group_range: systemd's 0-2147483647 is refused in a container (wider than its ID map). Env: RELEASE=trixie
RELEASE=${RELEASE:-trixie}
SERVER=https://images.linuxcontainers.org
OUTPUT=$(realpath "${1:-brave-debian-$RELEASE-amd64.tar.gz}")

[ -n "${IN_USERNS:-}" ] || IN_USERNS=1 exec unshare --map-root-user --map-auto -m -p -f --kill-child -- "$0" "$OUTPUT"
WORK=$(mktemp -d) ROOTFS=$(mktemp -d)   # the namespace's mounts are private: none reach the host
trap 'umount -l "$ROOTFS/dev" "$ROOTFS/proc" 2>/dev/null || :; grep -q " $ROOTFS/" /proc/self/mounts || rm -rf --one-file-system "$WORK" "$ROOTFS"' EXIT

IMAGE_PATH=$(curl -fsS $SERVER/meta/1.0/index-system | grep "^debian;$RELEASE;amd64;default;" | tail -n1 | cut -d';' -f6)
curl -fsS -o "$WORK/image.tar.xz" "$SERVER${IMAGE_PATH}rootfs.tar.xz"
curl -fsS "$SERVER${IMAGE_PATH}SHA256SUMS" | sed -n "s|  rootfs.tar.xz$|  $WORK/image.tar.xz|p" | sha256sum -c --quiet
tar -xJpf "$WORK/image.tar.xz" --numeric-owner --xattrs --xattrs-include='*' -C "$ROOTFS"

mv "$ROOTFS/etc/resolv.conf" "$WORK/"
cp /etc/resolv.conf "$ROOTFS/etc/"
mount -t proc proc "$ROOTFS/proc"
mount --rbind /dev "$ROOTFS/dev"

printf '#!/bin/sh\nexit 101\n' | install -m 755 /dev/stdin "$ROOTFS/usr/sbin/policy-rc.d"   # no services started
curl -fsS -o "$ROOTFS/tmp/brave-install.sh" https://dl.brave.com/install.sh
chroot "$ROOTFS" env -i PATH=/usr/sbin:/usr/bin sh -eu /tmp/brave-install.sh
mv "$WORK/resolv.conf" "$ROOTFS/etc/"
# Enable Ping in Container
echo 'net.ipv4.ping_group_range = 0 65535' | install -Dm 644 /dev/stdin "$ROOTFS/etc/sysctl.d/60-ping.conf"
# Packed without /dev, /proc (other filesystems) and the build's leftovers
tar -czpf "$OUTPUT" --one-file-system --numeric-owner --xattrs --xattrs-include='*' --anchored \
	--exclude=./usr/sbin/policy-rc.d --exclude=./var/lib/dbus/machine-id --exclude='./var/lib/apt/lists/*' \
	--exclude='./var/cache/apt/*.bin' --exclude='./var/cache/apt/archives/*.deb' --exclude='./var/cache/debconf/*-old' \
	--exclude='./tmp/*' --exclude='./var/tmp/*' -C "$ROOTFS" .
