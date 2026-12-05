#!/bin/sh -eu
# A KDE Plasma LXC image: Debian sid amd64 (Plasma nested in desktop0 needs KWin 6.4+, lxc/misc/README.md) with
# systemd and Debian's defaults (ifupdown with DHCP, D-Bus user session), a login screen (greetd, gtkgreet) and
# Plasma as the session, nested on desktop0. Nothing unique. Built rootless with mmdebstrap (uidmap,
# ranges in /etc/subuid, /etc/subgid; not x86_64: qemu-user-static). Writes NAME.rootfs.tar.xz and
# NAME.meta.tar.xz (default NAME kde-sid). On the box, the ID map given at create, e.g. desktop4.conf:
#   lxc.idmap = u 0 4000000 65536
#   lxc.idmap = g 0 4000000 65536
#   lxc-create -n desktopN -f desktopN.conf -t local -- --metadata NAME.meta.tar.xz --fstree NAME.rootfs.tar.xz
# then the network, slot mount and render node in its config, as in lxc/desktop/desktop1.lxc.template.
# The login screen takes user without a password (root stays locked; set one: lxc-attach -n desktopN -- passwd user)
NAME=${1:-kde-sid}
SLOT=/mnt/slot
META=$(mktemp -d)
trap 'rm -r "$META"' EXIT

# Files for the rootfs (copied in as root)
FILES=$META/files
mkdir -p "$FILES/etc/network" "$FILES/etc/sysctl.d" "$FILES/etc/greetd" "$FILES/usr/local/bin"
printf 'auto lo\niface lo inet loopback\n\nauto eth0\niface eth0 inet dhcp\niface eth0 inet6 auto\n' \
	> "$FILES/etc/network/interfaces"
# Login screen: greetd (no VT in a container) runs gtkgreet straight on desktop0 (its window: fullscreen on the
# desktop's workspace; sway draws decorations, so GTK draws no title bar), in Breeze Dark. The one session,
# plasma (below), preselected; -x: a fixed list, no command typed in
cat > "$FILES/etc/greetd/config.toml" <<EOF
[terminal]
vt = "none"

[default_session]
command = "env WAYLAND_DISPLAY=$SLOT/wayland/wayland-0 GTK_THEME=Breeze-Dark gtkgreet -x -c plasma"
user = "_greetd"
EOF
echo plasma > "$FILES/etc/greetd/environments"
# The session: Plasma, nested on desktop0 through the slot; sound through the slot's PulseAudio
cat > "$FILES/usr/local/bin/plasma-session" <<EOF
#!/bin/sh
export WAYLAND_DISPLAY=$SLOT/wayland/wayland-0 XDG_SESSION_TYPE=wayland XDG_CURRENT_DESKTOP=KDE
export PULSE_SERVER=unix:$SLOT/pulse/native
exec startplasma-wayland
EOF
chmod 755 "$FILES/usr/local/bin/plasma-session"
ln -s plasma-session "$FILES/usr/local/bin/plasma"   # the name the login screen shows
# ping for users: systemd's own 0-2147483647 is refused in a container (wider than its ID map)
echo 'net.ipv4.ping_group_range = 0 65535' > "$FILES/etc/sysctl.d/60-ping.conf"
chmod -R a+rX "$FILES"

# The rootfs, without recommends (Plasma's pull in much more): systemd, ifupdown with dhcpcd; Plasma, Konsole,
# Alacritty, System Settings, the sound applet (plasma-pa: the host's PulseAudio through PULSE_SERVER), battery
# and power (upower, powerdevil); greetd, gtkgreet with the Breeze GTK theme. No sound server of its own: the user's PipeWire and
# PulseAudio units are masked. User user (1000) with an empty password: logs in with none (PAM's nullok)
mmdebstrap --mode=unshare --variant=apt --arch=amd64 --skip=output/dev --aptopt='APT::Install-Recommends "false"' \
	--include=init,ifupdown,dhcpcd-base,dbus-user-session,ca-certificates,passwd,plasma-desktop,plasma-workspace,kwin-wayland,konsole,alacritty,systemsettings,plasma-pa,upower,powerdevil,greetd,gtkgreet,breeze-gtk-theme \
	--customize-hook='chroot "$1" useradd -m -u 1000 -U -s /bin/bash user' --customize-hook='chroot "$1" passwd -d user' \
	--customize-hook="sync-in $FILES /" \
	--customize-hook='cd "$1" && chown -R 0:0 etc/network/interfaces etc/sysctl.d/60-ping.conf etc/greetd/config.toml etc/greetd/environments usr/local/bin/plasma-session && chown -h 0:0 usr/local/bin/plasma && chmod go-w etc/network/interfaces etc/sysctl.d/60-ping.conf etc/greetd/config.toml etc/greetd/environments usr/local/bin/plasma-session' \
	--customize-hook='chroot "$1" systemctl --global mask pipewire.socket pipewire.service pipewire-pulse.socket pipewire-pulse.service wireplumber.service pulseaudio.socket pulseaudio.service' \
	--customize-hook='rm -f "$1/etc/apt/apt.conf.d/99mmdebstrap"' \
	--customize-hook='echo LXC_NAME > "$1/etc/hostname"' \
	--customize-hook='printf "127.0.0.1\tlocalhost\n127.0.1.1\tLXC_NAME\n::1\tlocalhost ip6-localhost ip6-loopback\n" > "$1/etc/hosts"' \
	sid "$NAME.rootfs.tar.xz" "deb http://deb.debian.org/debian sid main"

# The metadata: the files lxc-create fills in, what it leaves out (unprivileged: no device nodes, LXC
# makes /dev at each start), and the container config (config-user: unprivileged)
printf 'etc/hostname\netc/hosts\n' > "$META/templates"
echo './dev/*' > "$META/excludes-user"
printf 'lxc.include = LXC_TEMPLATE_CONFIG/common.conf\nlxc.arch = x86_64\n' > "$META/config"
{ cat "$META/config"; echo 'lxc.include = LXC_TEMPLATE_CONFIG/userns.conf'; } > "$META/config-user"
tar -cJf "$NAME.meta.tar.xz" -C "$META" config config-user templates excludes-user
