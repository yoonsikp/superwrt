#!/bin/sh
# Debian amd64 container rootfs with Brave, nothing unique (machine-id, apt lists) -> OUT.tar.gz, numeric IDs
# Run as a normal user: a user namespace (uidmap, ranges in /etc/subuid, /etc/subgid); not x86_64: qemu-user-static
# Import as desktop N, rootfs dir owned N000000 (OpenWrt's BusyBox tar keeps the IDs and setuid bits):
#   lxc-usernsexec -m b:0:N000000:65536 -- tar -xzf OUT.tar.gz -C /srv/lxc/desktopN/rootfs
# ping_group_range: systemd's 0-2147483647 is refused in a container (wider than its ID map). Env: REL=trixie
set -eu; REL=${REL:-trixie} S=https://images.linuxcontainers.org OUT=$(realpath "${1:-brave-debian-$REL-amd64.tar.gz}")
[ -n "${IN_NS:-}" ] || IN_NS=1 exec unshare --map-root-user --map-auto -m -p -f --kill-child -- "$0" "$OUT"
W=$(mktemp -d) R=$W/r; trap 'umount -l "$R/dev" "$R/proc" 2>/dev/null || :; grep -q " $W/" /proc/self/mounts || rm -rf --one-file-system "$W"' EXIT
p=$(curl -fsS $S/meta/1.0/index-system | awk -F';' -v r="debian;$REL;amd64;default;" 'index($0, r) == 1 { p = $6 } END { print p }')
curl -fsS -o "$W/r.tar.xz" "$S${p}rootfs.tar.xz"; curl -fsS "$S${p}SHA256SUMS" | sed -n "s|  rootfs.tar.xz$|  $W/r.tar.xz|p" | sha256sum -c --quiet
mkdir "$R"; tar -xJpf "$W/r.tar.xz" --numeric-owner --xattrs --xattrs-include='*' -C "$R"; mv "$R/etc/resolv.conf" "$W/"; cp /etc/resolv.conf "$R/etc/"
mount -t proc proc "$R/proc"; mount --rbind /dev "$R/dev"; mount --make-rslave "$R/dev"; printf '#!/bin/sh\nexit 101\n' > "$R/usr/sbin/policy-rc.d"; chmod 755 "$R/usr/sbin/policy-rc.d"
curl -fsS -o "$R/tmp/brave-install.sh" https://dl.brave.com/install.sh; chroot "$R" env -i PATH=/usr/sbin:/usr/bin sh -eu /tmp/brave-install.sh; chroot "$R" apt-get clean
umount -l "$R/dev" "$R/proc"; rm -rf "$R/usr/sbin/policy-rc.d" "$R/etc/resolv.conf" "$R/var/lib/dbus/machine-id" "$R"/var/lib/apt/lists/* "$R"/var/cache/apt/*.bin "$R"/var/cache/debconf/*-old "$R"/tmp/* "$R"/var/tmp/*
mv "$W/resolv.conf" "$R/etc/"; echo uninitialized > "$R/etc/machine-id"; mkdir -p "$R/etc/sysctl.d"; echo 'net.ipv4.ping_group_range = 0 65535' > "$R/etc/sysctl.d/60-ping.conf"
tar -czpf "$OUT" --numeric-owner --xattrs --xattrs-include='*' -C "$R" .; echo "$OUT"
