#!/bin/sh
# Debian amd64 container rootfs with Brave and nothing unique (machine-id, keys, logs) -> OUT.tar.gz, IDs only.
# Run as a normal user: a user namespace (uidmap, a range in /etc/subuid, /etc/subgid); not x86_64: qemu-user-static.
# Import (desktop N at N000000; OpenWrt's BusyBox tar keeps IDs and setuid bits, drops capabilities, none here):
#   lxc-usernsexec -m b:0:N000000:65536 -- tar -xzf OUT.tar.gz -C /srv/lxc/desktopN/rootfs  (dir owned N000000)
# Env: REL=trixie, EXTRA_CA=FILE (build only). ping_group_range: systemd's is wider than a container's map.
set -eu
REL=${REL:-trixie} S=https://images.linuxcontainers.org OUT=$(realpath "${1:-brave-debian-${REL:-trixie}-amd64.tar.gz}")
[ -n "${IN_NS:-}" ] || IN_NS=1 EXTRA_CA=${EXTRA_CA:+$(realpath "$EXTRA_CA")} \
	exec unshare --map-root-user --map-auto --mount --pid --fork --kill-child -- "$0" "$OUT"
W=$(mktemp -d) && R=$W/r && trap 'umount -l "$R/dev" "$R/proc" 2>/dev/null || :; grep -q " $W/" /proc/self/mounts || rm -rf --one-file-system "$W"' EXIT
p=$(curl -fsS $S/meta/1.0/index-system | awk -F';' -v r="debian;$REL;amd64;default" 'index($0, r ";") == 1 { p = $6 } END { print p }')
curl -fsS -o "$W/r.tar.xz" "$S${p}rootfs.tar.xz"
curl -fsS "$S${p}SHA256SUMS" | sed -n "s|  rootfs.tar.xz$|  $W/r.tar.xz|p" | sha256sum -c --quiet
mkdir "$R" && tar -xJpf "$W/r.tar.xz" --numeric-owner --xattrs --xattrs-include='*' -C "$R"
mount -t proc proc "$R/proc" && mount --rbind /dev "$R/dev" && mount --make-rslave "$R/dev"
mv "$R/etc/resolv.conf" "$W/" && cp /etc/resolv.conf "$R/etc/" && mkdir -p "$R/usr/local/share/ca-certificates"
[ -z "${EXTRA_CA:-}" ] || cp "$EXTRA_CA" "$R/usr/local/share/ca-certificates/build.crt"
printf '#!/bin/sh\nexit 101\n' > "$R/usr/sbin/policy-rc.d" && chmod 755 "$R/usr/sbin/policy-rc.d"
chroot "$R" env -i PATH=/usr/sbin:/usr/bin DEBIAN_FRONTEND=noninteractive ${https_proxy:+https_proxy=$https_proxy} sh -euc '
	K=/usr/share/keyrings/brave-browser-archive-keyring.gpg U=https://brave-browser-apt-release.s3.brave.com
	apt-get -qq update && apt-get -qq install -y --no-install-recommends ca-certificates curl >/dev/null
	curl -fsSLo $K $U/brave-browser-archive-keyring.gpg && echo "deb [signed-by=$K] $U/ stable main" > /etc/apt/sources.list.d/brave.list
	apt-get -qq update && apt-get -qq install -y brave-browser >/dev/null && apt-get clean
	rm -f /usr/local/share/ca-certificates/build.crt && update-ca-certificates --fresh >/dev/null 2>&1'
umount -l "$R/dev" "$R/proc" && rm -f "$R/usr/sbin/policy-rc.d" "$R/etc/resolv.conf" && mv "$W/resolv.conf" "$R/etc/"
echo uninitialized > "$R/etc/machine-id" && mkdir -p "$R/etc/sysctl.d" && echo 'net.ipv4.ping_group_range = 0 65535' > "$R/etc/sysctl.d/60-ping.conf"
rm -rf "$R/var/lib/dbus/machine-id" "$R/var/lib/systemd/random-seed" "$R"/etc/ssh/ssh_host_* "$R/root/.bash_history" \
	"$R"/var/lib/apt/lists/* "$R"/var/cache/apt/*.bin "$R"/var/cache/debconf/*-old "$R"/tmp/* "$R"/var/tmp/*
find "$R/var/log" -type f -exec truncate -s 0 {} + && tar -czpf "$OUT" --numeric-owner --xattrs --xattrs-include='*' -C "$R" . && echo "$OUT"
