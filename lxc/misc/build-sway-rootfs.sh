#!/bin/sh -eu
# A sway LXC image: Debian amd64 with systemd and Debian's defaults (ifupdown with DHCP, D-Bus user session),
# a login screen (greetd, gtkgreet) and sway as the session, nested on desktop0, with Alacritty as its terminal.
# Nothing unique. Built rootless with mmdebstrap (uidmap, ranges in /etc/subuid, /etc/subgid; not x86_64:
# qemu-user-static). Writes NAME.rootfs.tar.xz and NAME.meta.tar.xz (default NAME sway-trixie). On the box,
# the ID map given at create, e.g. desktop5.conf:
#   lxc.idmap = u 0 5000000 65536
#   lxc.idmap = g 0 5000000 65536
#   lxc-create -n desktopN -f desktopN.conf -t local -- --metadata NAME.meta.tar.xz --fstree NAME.rootfs.tar.xz
# then the network, slot mount and render node in its config, as in lxc/desktop/desktop1.lxc.template.
# The login screen takes user without a password (root stays locked; set one: lxc-attach -n desktopN -- passwd user)
RELEASE=${RELEASE:-trixie}
NAME=${1:-sway-$RELEASE}
SLOT=/mnt/slot
META=$(mktemp -d)
trap 'rm -r "$META"' EXIT

# Files for the rootfs (copied in as root)
FILES=$META/files
mkdir -p "$FILES/etc/network" "$FILES/etc/sysctl.d" "$FILES/etc/greetd" "$FILES/etc/sway/config-vars.d" "$FILES/usr/local/bin"
printf 'auto lo\niface lo inet loopback\n\nauto eth0\niface eth0 inet dhcp\niface eth0 inet6 auto\n' \
	> "$FILES/etc/network/interfaces"
# Login screen: greetd (no VT in a container) runs gtkgreet straight on desktop0 (its window: fullscreen on the
# desktop's workspace; sway draws decorations, so GTK draws no title bar), in Breeze Dark. The one session,
# sway (below), preselected; -x: a fixed list, no command typed in
cat > "$FILES/etc/greetd/config.toml" <<EOF
[terminal]
vt = "none"

[default_session]
command = "env WAYLAND_DISPLAY=$SLOT/wayland/wayland-0 GTK_THEME=Breeze-Dark gtkgreet -x -c sway"
user = "_greetd"
EOF
echo sway > "$FILES/etc/greetd/environments"
# The session: sway, nested on desktop0 through the slot
cat > "$FILES/usr/local/bin/sway-session" <<EOF
#!/bin/sh
export WAYLAND_DISPLAY=$SLOT/wayland/wayland-0 XDG_SESSION_TYPE=wayland
exec /usr/bin/sway
EOF
chmod 755 "$FILES/usr/local/bin/sway-session"
ln -s sway-session "$FILES/usr/local/bin/sway"   # the name the login screen shows (ahead of /usr/bin in PATH)
# Alacritty for sway's terminal (Mod+Return): config-vars.d comes before the default config uses $term
echo 'set $term alacritty' > "$FILES/etc/sway/config-vars.d/50-term.conf"
# ping for users: systemd's own 0-2147483647 is refused in a container (wider than its ID map)
echo 'net.ipv4.ping_group_range = 0 65535' > "$FILES/etc/sysctl.d/60-ping.conf"
chmod -R a+rX "$FILES"

# The rootfs, without recommends (sway's: foot, wmenu, polkitd): systemd, ifupdown with dhcpcd; sway, Alacritty;
# greetd, gtkgreet with the Breeze GTK theme. User user (1000) with an empty password: logs in with none (PAM's nullok)
mmdebstrap --mode=unshare --variant=apt --arch=amd64 --skip=output/dev --aptopt='APT::Install-Recommends "false"' \
	--include=init,ifupdown,dhcpcd-base,dbus-user-session,ca-certificates,passwd,sway,alacritty,greetd,gtkgreet,breeze-gtk-theme \
	--customize-hook='chroot "$1" useradd -m -u 1000 -U -s /bin/bash user' --customize-hook='chroot "$1" passwd -d user' \
	--customize-hook="sync-in $FILES /" \
	--customize-hook='cd "$1" && chown -R 0:0 etc/network/interfaces etc/sysctl.d/60-ping.conf etc/greetd/config.toml etc/greetd/environments etc/sway/config-vars.d usr/local/bin/sway-session && chown -h 0:0 usr/local/bin/sway && chmod -R go-w etc/network/interfaces etc/sysctl.d/60-ping.conf etc/greetd/config.toml etc/greetd/environments etc/sway/config-vars.d usr/local/bin/sway-session' \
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
