#!/bin/sh -eu
# Debian amd64 container rootfs with Brave, nothing unique (machine-id, apt lists) -> OUTPUT.tar.gz, numeric IDs.
# Run as a normal user (uidmap, /etc/subuid and /etc/subgid ranges); not x86_64: qemu-user-static. Env: RELEASE
# Import as desktop N (rootfs dir owned N000000; OpenWrt's BusyBox tar keeps the IDs and setuid bits):
#   lxc-usernsexec -m b:0:N000000:65536 -- tar -xzf OUTPUT.tar.gz -C /srv/lxc/desktopN/rootfs
#   sed -i s/LXC_NAME/desktopN/ /srv/lxc/desktopN/rootfs/etc/hostname /srv/lxc/desktopN/rootfs/etc/hosts  (as lxc-create)
RELEASE=${RELEASE:-trixie}
SERVER=https://images.linuxcontainers.org
OUTPUT=$(realpath "${1:-brave-debian-$RELEASE-amd64.tar.gz}")
[ -n "${IN_USERNS:-}" ] || IN_USERNS=1 exec unshare --map-root-user --map-auto -m -- "$0" "$OUTPUT"
WORK=$(mktemp -d) ROOTFS=$WORK/rootfs   # the namespace's mounts are private: none reach the host
trap 'umount -l "$ROOTFS/dev" "$ROOTFS/proc" 2>/dev/null || :; grep -q " $WORK/" /proc/self/mounts || rm -rf --one-file-system "$WORK"' EXIT
trap 'exit 1' INT TERM   # dash runs the EXIT trap only on a normal exit

IMAGE_PATH=$(curl -fsS $SERVER/meta/1.0/index-system | grep "^debian;$RELEASE;amd64;default;" | tail -n1 | cut -d';' -f6)
curl -fsS -o "$WORK/image.tar.xz" "$SERVER${IMAGE_PATH}rootfs.tar.xz"
curl -fsS "$SERVER${IMAGE_PATH}SHA256SUMS" | sed -n "s|  rootfs.tar.xz$|  $WORK/image.tar.xz|p" | sha256sum -c --quiet
mkdir "$ROOTFS"
tar -xJpf "$WORK/image.tar.xz" --numeric-owner -C "$ROOTFS"

install -D /etc/resolv.conf "$ROOTFS/run/systemd/resolve/stub-resolv.conf"   # where the image's resolv.conf points
mount --rbind /proc "$ROOTFS/proc"
mount --rbind /dev "$ROOTFS/dev"
curl -fsS -o "$ROOTFS/tmp/brave-install.sh" https://dl.brave.com/install.sh
chroot "$ROOTFS" env -i PATH=/usr/sbin:/usr/bin sh -eu /tmp/brave-install.sh
# ping for users: systemd's 0-2147483647 is refused in a container (wider than its ID map)
echo 'net.ipv4.ping_group_range = 0 65535' | install -Dm 644 /dev/stdin "$ROOTFS/etc/sysctl.d/60-ping.conf"
tar -czpf "$OUTPUT" --one-file-system --numeric-owner --anchored --exclude=./var/lib/dbus/machine-id \
	--exclude='./var/lib/apt/lists/*' --exclude='./var/cache/apt/*' --exclude='./tmp/*' --exclude='./run/*' -C "$ROOTFS" .
