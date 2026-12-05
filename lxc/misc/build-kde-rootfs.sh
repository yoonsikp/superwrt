#!/bin/sh
# A KDE Plasma LXC image: Debian sid amd64 (Plasma nested in desktop0 needs KWin 6.4+, lxc/misc/compositor.md) with
# systemd and Debian's defaults (ifupdown with DHCP, D-Bus user session); Plasma starts at boot as user user,
# nested on desktop0 (no login screen). Nothing unique. Built rootless with mmdebstrap (uidmap,
# ranges in /etc/subuid, /etc/subgid; not x86_64: qemu-user-static). Writes NAME.rootfs.tar.xz and
# NAME.meta.tar.xz (default NAME kde-sid). On the box: README.md (lxc-create, then the desktop's map and slot).
# user has an empty password: the lock screen unlocks with none (root stays locked; set one: passwd user)
set -eu   # also when run as sh SCRIPT (the #! line is ignored then)
umask 022   # the files below: root's 644/755 in the image
NAME=${1:-kde-sid}
HERE=$(cd "$(dirname "$0")" && pwd)   # desktop.conf
META=$(mktemp -d)
chmod 755 "$META"   # the hooks run as mmdebstrap's root, not as this user
trap 'rm -r "$META"' EXIT

# Files for the rootfs (copied in owned by root; folders already in the image keep their owner and mode)
FILES=$META/files
HOMECFG=$FILES/home/user/.config   # user's own: Plasma's service
mkdir -p "$FILES/etc/network" "$FILES/etc/sysctl.d" "$HOMECFG/systemd/user/default.target.wants"
printf 'auto lo\niface lo inet loopback\n\nauto eth0\niface eth0 inet dhcp\niface eth0 inet6 auto\n' \
	> "$FILES/etc/network/interfaces"
# Plasma on the slot's display and sound. In the unit, not environment.d: Plasma puts its own display
# (wayland-0 in the runtime dir) into the user manager's environment, which a restart would otherwise inherit
cat > "$HOMECFG/systemd/user/desktop-session.service" <<'EOF'
[Unit]
Description=Plasma on desktop0 (slot /mnt/slot)

[Service]
Environment=WAYLAND_DISPLAY=/mnt/slot/wayland/wayland-0 XDG_SESSION_TYPE=wayland XDG_CURRENT_DESKTOP=KDE
Environment=PULSE_SERVER=unix:/mnt/slot/pulse/native
ExecStart=/usr/bin/startplasma-wayland
# Waits for desktop0 at boot, comes back after a logout or when desktop0 restarts
Restart=always
RestartSec=2

[Install]
WantedBy=default.target
EOF
ln -s ../desktop-session.service "$HOMECFG/systemd/user/default.target.wants/desktop-session.service"   # enabled
# ping for users: systemd's own 0-2147483647 is refused in a container (wider than its ID map)
echo 'net.ipv4.ping_group_range = 0 65535' > "$FILES/etc/sysctl.d/60-ping.conf"

# The rootfs, without recommends (Plasma's pull in much more): systemd, ifupdown with dhcpcd; Plasma, Konsole,
# Alacritty, System Settings, the sound applet (plasma-pa: the host's PulseAudio through PULSE_SERVER), battery
# and power (upower, powerdevil), file dialogs for other apps (xdg-desktop-portal-kde; FUSE: desktop1.lxc.template),
# video decoding (VA-API: Intel, AMD). User user (1000), whose session (lingering: no login) runs Plasma
mmdebstrap --mode=unshare --variant=apt --arch=amd64 --skip=output/dev --aptopt='APT::Install-Recommends "false"' \
	--include=init,ifupdown,dhcpcd-base,dbus-user-session,ca-certificates,passwd,plasma-desktop,plasma-workspace,kwin-wayland,konsole,alacritty,systemsettings,plasma-pa,upower,powerdevil,xdg-desktop-portal-kde,intel-media-va-driver,mesa-va-drivers \
	--customize-hook='chroot "$1" useradd -m -u 1000 -U -s /bin/bash user' --customize-hook='chroot "$1" passwd -d user' \
	--customize-hook="tar -C $FILES --owner=0 --group=0 -c . | tar -C \"\$1\" -x --no-overwrite-dir" \
	--customize-hook='cd "$1" && chown -hR 1000:1000 home/user && chmod 700 home/user' \
	--customize-hook='mkdir -p "$1/var/lib/systemd/linger" && touch "$1/var/lib/systemd/linger/user"' \
	--customize-hook='rm -f "$1/etc/apt/apt.conf.d/99mmdebstrap"' \
	--customize-hook='echo LXC_NAME > "$1/etc/hostname"' \
	--customize-hook='printf "127.0.0.1\tlocalhost\n127.0.1.1\tLXC_NAME\n::1\tlocalhost ip6-localhost ip6-loopback\n" > "$1/etc/hosts"' \
	sid "$NAME.rootfs.tar.xz" "deb http://deb.debian.org/debian sid main"

# The metadata: the files lxc-create fills in, what it leaves out (unprivileged: no device nodes, LXC
# makes /dev at each start), and the container config (desktop.conf, every desktop's). config:
# lxc-create as root without a map (README.md): the files keep their owners (root 0, user 1000),
# unprivileged once the map and the rest are added. config-user: lxc-create with a map (-f):
# unpacked shifted, unprivileged from the start
printf 'etc/hostname\netc/hosts\n' > "$META/templates"
echo './dev/*' > "$META/excludes-user"
cp "$HERE/desktop.conf" "$META/config"
{ cat "$HERE/desktop.conf"; echo 'lxc.include = LXC_TEMPLATE_CONFIG/userns.conf'; } > "$META/config-user"
tar -cJf "$NAME.meta.tar.xz" -C "$META" config config-user templates excludes-user
