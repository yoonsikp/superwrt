#!/bin/sh -eu
# A Brave-only LXC image: Debian amd64 with Brave in cage, no init system, nothing unique. Built rootless with
# mmdebstrap (uidmap, ranges in /etc/subuid, /etc/subgid; not x86_64: qemu-user-static). Writes NAME.rootfs.tar.xz
# and NAME.meta.tar.xz (default NAME brave-trixie). On the box, the ID map given at create (it decides how the
# files are unpacked; lxc-create fills in the name), e.g. desktop3.conf:
#   lxc.idmap = u 0 3000000 65536
#   lxc.idmap = g 0 3000000 65536
#   lxc-create -n desktopN -f desktopN.conf -t local -- --metadata NAME.meta.tar.xz --fstree NAME.rootfs.tar.xz
# then the slot mount and render node in its config, as in lxc/desktop/desktop1.lxc.template
RELEASE=${RELEASE:-trixie}
NAME=${1:-brave-$RELEASE}
BRAVE=https://brave-browser-apt-release.s3.brave.com
KEYRING=/usr/share/keyrings/brave-browser-archive-keyring.gpg   # in the image; the build uses the downloaded copy
META=$(mktemp -d)
chmod 755 "$META"   # apt checks signatures as its _apt user
trap 'rm -r "$META"' EXIT

# The rootfs: Brave from its repository, cage, tini; user brave (1000) with a private runtime folder.
# dbus-x11: Brave's session bus without systemd (the default, dbus-user-session, pulls it in)
# Video decoding (VA-API): intel-media-va-driver (Intel, Broadwell on), mesa-va-drivers (AMD); emoji; tzdata
curl -fsS -o "$META/brave.gpg" $BRAVE/brave-browser-archive-keyring.gpg
mmdebstrap --mode=unshare --variant=apt --arch=amd64 --include=brave-browser,cage,tini,ca-certificates,passwd,dbus-x11,intel-media-va-driver,mesa-va-drivers,fonts-noto-color-emoji,tzdata \
	--customize-hook="upload $META/brave.gpg $KEYRING" --customize-hook="sed -i 's#$META/brave.gpg#$KEYRING#' \"\$1/etc/apt/sources.list\"" \
	--customize-hook='chroot "$1" useradd -m -u 1000 -U brave' \
	--customize-hook='chroot "$1" install -d -m 700 -o brave -g brave /home/brave/.run' \
	--customize-hook='echo LXC_NAME > "$1/etc/hostname"' \
	--customize-hook='printf "127.0.0.1\tlocalhost\n127.0.1.1\tLXC_NAME\n::1\tlocalhost ip6-localhost ip6-loopback\n" > "$1/etc/hosts"' \
	"$RELEASE" "$NAME.rootfs.tar.xz" "deb http://deb.debian.org/debian $RELEASE main" "deb [signed-by=$META/brave.gpg] $BRAVE/ stable main"

# The metadata: the files lxc-create fills in, and the container config (config-user: unprivileged)
printf 'etc/hostname\netc/hosts\n' > "$META/templates"
cat > "$META/config" <<'EOF'
lxc.include = LXC_TEMPLATE_CONFIG/common.conf
lxc.arch = x86_64
lxc.init.cmd = /usr/bin/tini -- /usr/bin/setpriv --reuid=brave --regid=brave --init-groups cage -- brave-browser --ozone-platform=wayland
lxc.environment = HOME=/home/brave
lxc.environment = XDG_RUNTIME_DIR=/home/brave/.run
lxc.environment = XDG_SESSION_TYPE=wayland
lxc.environment = WAYLAND_DISPLAY=/mnt/slot/wayland/wayland-0
lxc.environment = PULSE_SERVER=unix:/mnt/slot/pulse/native
lxc.mount.entry = tmpfs dev/shm tmpfs rw,nosuid,nodev,mode=1777,create=dir 0 0
# no systemd to apply sysctl.d; systemd's 0-2147483647 would be refused anyway (wider than the ID map)
lxc.sysctl.net.ipv4.ping_group_range = 0 65535
EOF
{ cat "$META/config"; echo 'lxc.include = LXC_TEMPLATE_CONFIG/userns.conf'; } > "$META/config-user"
tar -cJf "$NAME.meta.tar.xz" -C "$META" config config-user templates
