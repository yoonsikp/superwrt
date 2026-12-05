#!/bin/sh -eu
# A sway LXC image: Debian amd64 with systemd and Debian's defaults (ifupdown with DHCP, D-Bus user session);
# sway starts at boot as user user, nested on desktop0, with Alacritty as its terminal. Nothing unique. Built
# rootless with mmdebstrap (uidmap, ranges in /etc/subuid, /etc/subgid; not x86_64: qemu-user-static). Writes
# NAME.rootfs.tar.xz and NAME.meta.tar.xz (default NAME sway-trixie). On the box, the ID map given at create,
# e.g. desktop5.conf:
#   lxc.idmap = u 0 5000000 65536
#   lxc.idmap = g 0 5000000 65536
#   lxc-create -n desktopN -f desktopN.conf -t local -- --metadata NAME.meta.tar.xz --fstree NAME.rootfs.tar.xz
# then the network, slot mount and render node in its config, as in lxc/desktop/desktop1.lxc.template
RELEASE=${RELEASE:-trixie}
NAME=${1:-sway-$RELEASE}
META=$(mktemp -d)
trap 'rm -r "$META"' EXIT

# Files for the rootfs (copied in as root)
FILES=$META/files
HOMECFG=$FILES/home/user/.config   # user's own: sway's service
mkdir -p "$FILES/etc/network" "$FILES/etc/sysctl.d" "$FILES/etc/sway/config-vars.d" "$HOMECFG/systemd/user/default.target.wants"
printf 'auto lo\niface lo inet loopback\n\nauto eth0\niface eth0 inet dhcp\niface eth0 inet6 auto\n' \
	> "$FILES/etc/network/interfaces"
# Alacritty for sway's terminal (Mod+Return): config-vars.d comes before the default config uses $term
echo 'set $term alacritty' > "$FILES/etc/sway/config-vars.d/50-term.conf"
# sway on the slot's display. In the unit, not environment.d: sway puts its own display (wayland-1 in the
# runtime dir) into the user manager's environment (config.d/50-systemd-user.conf), which a restart would inherit
cat > "$HOMECFG/systemd/user/desktop-session.service" <<'EOF'
[Unit]
Description=sway on desktop0 (slot /mnt/slot)

[Service]
Environment=WAYLAND_DISPLAY=/mnt/slot/wayland/wayland-0 XDG_SESSION_TYPE=wayland
ExecStart=/usr/bin/sway
# Waits for desktop0 at boot, comes back after an exit or when desktop0 restarts
Restart=always
RestartSec=2

[Install]
WantedBy=default.target
EOF
ln -s ../desktop-session.service "$HOMECFG/systemd/user/default.target.wants/desktop-session.service"   # enabled
# ping for users: systemd's own 0-2147483647 is refused in a container (wider than its ID map)
echo 'net.ipv4.ping_group_range = 0 65535' > "$FILES/etc/sysctl.d/60-ping.conf"
chmod -R a+rX "$FILES"

# The rootfs, without recommends (sway's: foot, wmenu, polkitd): systemd, ifupdown with dhcpcd; sway, Alacritty.
# User user (1000), whose session (lingering: no login) runs sway
mmdebstrap --mode=unshare --variant=apt --arch=amd64 --skip=output/dev --aptopt='APT::Install-Recommends "false"' \
	--include=init,ifupdown,dhcpcd-base,dbus-user-session,ca-certificates,passwd,sway,alacritty \
	--customize-hook='chroot "$1" useradd -m -u 1000 -U -s /bin/bash user' \
	--customize-hook="sync-in $FILES /" \
	--customize-hook='cd "$1" && chown -R 0:0 etc/network/interfaces etc/sysctl.d/60-ping.conf etc/sway/config-vars.d && chown -hR 1000:1000 home/user && chmod 700 home/user && chmod -R go-w etc/network/interfaces etc/sysctl.d/60-ping.conf etc/sway/config-vars.d home/user/.config' \
	--customize-hook='mkdir -p "$1/var/lib/systemd/linger" && touch "$1/var/lib/systemd/linger/user"' \
	--customize-hook='rm -f "$1/etc/apt/apt.conf.d/99mmdebstrap"' \
	--customize-hook='echo LXC_NAME > "$1/etc/hostname"' \
	--customize-hook='printf "127.0.0.1\tlocalhost\n127.0.1.1\tLXC_NAME\n::1\tlocalhost ip6-localhost ip6-loopback\n" > "$1/etc/hosts"' \
	"$RELEASE" "$NAME.rootfs.tar.xz" "deb http://deb.debian.org/debian $RELEASE main"

# The metadata: the files lxc-create fills in, what it leaves out (unprivileged: no device nodes, LXC
# makes /dev at each start), and the container config (config-user: unprivileged)
printf 'etc/hostname\netc/hosts\n' > "$META/templates"
echo './dev/*' > "$META/excludes-user"
printf 'lxc.include = LXC_TEMPLATE_CONFIG/common.conf\nlxc.arch = x86_64\n' > "$META/config"
{ cat "$META/config"; echo 'lxc.include = LXC_TEMPLATE_CONFIG/userns.conf'; } > "$META/config-user"
tar -cJf "$NAME.meta.tar.xz" -C "$META" config config-user templates excludes-user
