#!/bin/sh
# An amd64 Debian rootfs with Brave, built on any Debian box (arm64 too: apt
# runs under qemu-user), exported with nothing unique in it (machine-id, SSH
# host keys, logs, apt lists): every container made from it gets its own.
#   apt install qemu-user-static binfmt-support curl xz-utils   # arm only: qemu
#   sudo sh build-brave-rootfs.sh [out.tar.xz]
# Import on the box: lxc/misc/README.md "Unprivileged desktop", with
# 'tar -xpf' of this file in place of lxc-create's download.
set -eu
REL=${REL:-trixie}
OUT=${1:-brave-debian-$REL-amd64.tar.xz}
SRV=https://images.linuxcontainers.org
WORK=$(mktemp -d)
R=$WORK/rootfs

cleanup() {
	for m in dev/pts dev sys proc; do umount -R "$R/$m" 2>/dev/null || :; done
	# never delete through a mount still there (it would be the host's /dev or /sys)
	if grep -q " $R/" /proc/mounts; then echo "still mounted under $R: left in place" >&2
	else rm -rf --one-file-system "$WORK"; fi
}
trap cleanup EXIT

# amd64 programs must run here: native, or qemu through binfmt_misc (its F flag
# lets the chroot use the host's qemu)
[ "$(uname -m)" = x86_64 ] || grep -qs '^flags:.*F' /proc/sys/fs/binfmt_misc/qemu-x86_64 ||
	{ echo "no qemu-x86_64 binfmt: apt install qemu-user-static binfmt-support" >&2; exit 1; }

# Latest build from the LXC image server, checked against its SHA256SUMS
path=$(curl -fsS "$SRV/meta/1.0/index-system" | awk -F';' -v r="$REL" \
	'$1=="debian" && $2==r && $3=="amd64" && $4=="default" {print $6}' | tail -n1)
[ -n "$path" ] || { echo "no debian/$REL/amd64 image on $SRV" >&2; exit 1; }
curl -fsS -o "$WORK/rootfs.tar.xz" "$SRV$path/rootfs.tar.xz"
sum=$(curl -fsS "$SRV$path/SHA256SUMS" | awk '$2=="rootfs.tar.xz" {print $1}')
echo "$sum  $WORK/rootfs.tar.xz" | sha256sum -c --quiet
mkdir "$R"
tar -xpf "$WORK/rootfs.tar.xz" --numeric-owner --xattrs --xattrs-include='*' -C "$R"

# Chroot: kernel filesystems, the host's DNS, no services started by packages
mount -t proc proc "$R/proc"
mount --rbind /sys "$R/sys"; mount --make-rslave "$R/sys"
mount --bind /dev "$R/dev"; mount --bind /dev/pts "$R/dev/pts"
cp -P "$R/etc/resolv.conf" "$WORK/resolv.conf" 2>/dev/null || :
rm -f "$R/etc/resolv.conf"; cp /etc/resolv.conf "$R/etc/resolv.conf"
printf '#!/bin/sh\nexit 101\n' > "$R/usr/sbin/policy-rc.d"; chmod 755 "$R/usr/sbin/policy-rc.d"

# Brave, from its own repository (brave.com/linux)
chroot "$R" /usr/bin/env -i PATH=/usr/sbin:/usr/bin:/sbin:/bin DEBIAN_FRONTEND=noninteractive sh -eu <<'EOF'
apt-get update
apt-get install -y --no-install-recommends ca-certificates curl
curl -fsSLo /usr/share/keyrings/brave-browser-archive-keyring.gpg \
	https://brave-browser-apt-release.s3.brave.com/brave-browser-archive-keyring.gpg
echo 'deb [signed-by=/usr/share/keyrings/brave-browser-archive-keyring.gpg] https://brave-browser-apt-release.s3.brave.com/ stable main' \
	> /etc/apt/sources.list.d/brave-browser-release.list
apt-get update
apt-get install -y brave-browser
apt-get clean
EOF

# Nothing unique or left over from the build
rm -f "$R/usr/sbin/policy-rc.d" "$R/etc/resolv.conf"
cp -P "$WORK/resolv.conf" "$R/etc/resolv.conf" 2>/dev/null || :
echo uninitialized > "$R/etc/machine-id"          # systemd makes a new one on first boot
rm -f "$R/var/lib/dbus/machine-id" "$R/var/lib/systemd/random-seed" \
	"$R"/etc/ssh/ssh_host_* "$R/root/.bash_history"
rm -rf "$R"/var/lib/apt/lists/* "$R"/var/cache/apt/*.bin "$R"/tmp/* "$R"/var/tmp/*
find "$R/var/log" -type f -exec truncate -s 0 {} +
for m in dev/pts dev sys proc; do umount -R "$R/$m"; done

# Owners as stored (root 0, users 1000), file capabilities kept
tar -cJpf "$OUT" --numeric-owner --xattrs --xattrs-include='*' -C "$R" .
echo "$OUT: $(du -h "$OUT" | cut -f1)"
