#!/bin/sh
# A Brave LXC image: Debian amd64 with systemd and Debian's defaults (ifupdown with DHCP, D-Bus user session),
# Brave as user brave in a small nested sway on desktop0 (only for the volume keys), nothing unique. Built rootless with mmdebstrap (uidmap, ranges in /etc/subuid,
# /etc/subgid; not x86_64: qemu-user-static). Writes NAME.rootfs.tar.xz and NAME.meta.tar.xz (default NAME
# brave-trixie). On the box: README.md (lxc-create, then the desktop's map and slot)
set -eu   # also when run as sh SCRIPT (the #! line is ignored then)
umask 022   # the files below: root's 644/755 in the image
RELEASE=${RELEASE:-trixie}
NAME=${1:-brave-$RELEASE}
BRAVE=https://brave-browser-apt-release.s3.brave.com
KEYRING=/usr/share/keyrings/brave-browser-archive-keyring.gpg   # in the image; the build uses the downloaded copy
HERE=$(cd "$(dirname "$0")" && pwd)   # desktop.conf
META=$(mktemp -d)
chmod 755 "$META"   # the hooks run as mmdebstrap's root, not as this user; apt checks the key as _apt
trap 'rm -r "$META"' EXIT

# Files for the rootfs (copied in owned by root; folders already in the image keep their owner and mode)
FILES=$META/files
HOMECFG=$FILES/home/brave/.config   # brave's own: its session's environment and Brave's service
mkdir -p "$FILES/etc/network" "$FILES/etc/sysctl.d" "$FILES/etc/sway" "$FILES/usr/local/bin" "$HOMECFG/environment.d" "$HOMECFG/systemd/user/default.target.wants"
printf 'auto lo\niface lo inet loopback\n\nauto eth0\niface eth0 inet dhcp\niface eth0 inet6 auto\n' \
	> "$FILES/etc/network/interfaces"
# brave's session environment (sway, and anything D-Bus starts): the slot's display and sound
cat > "$HOMECFG/environment.d/50-slot.conf" <<'EOF'
WAYLAND_DISPLAY=/mnt/slot/wayland/wayland-0
XDG_SESSION_TYPE=wayland
XDG_CURRENT_DESKTOP=sway
PULSE_SERVER=unix:/mnt/slot/pulse/native
# UTF-8 (built into glibc, no locales package): otherwise the C locale, ASCII only, e.g. for file names
LANG=C.UTF-8
EOF
# Volume keys: Brave ignores them, and desktop0 gives a desktop no global shortcuts, so a nested sway
# (a Wayland client of desktop0, through the slot) gets the keys first and runs this. Changes the one
# shared output volume (sec_pulse passes output volume and mute), at most 100 %, unmuting on a step
cat > "$FILES/usr/local/bin/volume" <<'EOF'
#!/bin/sh
# volume up|down|mute: the default output's volume in steps of 5 %, 0-100 %
S=@DEFAULT_SINK@
case ${1:-} in
up|down)
	v=$(pactl get-sink-volume $S | grep -o '[0-9]*%' | head -n 1 | tr -d %)
	[ "$1" = up ] && v=$((${v:-0} + 5)) || v=$((${v:-0} - 5))
	[ $v -gt 100 ] && v=100; [ $v -lt 0 ] && v=0
	pactl set-sink-mute $S 0 && pactl set-sink-volume $S $v% ;;
mute) pactl set-sink-mute $S toggle ;;
*) echo "usage: volume up|down|mute" >&2; exit 2 ;;
esac
EOF
chmod 755 "$FILES/usr/local/bin/volume"
# The nested sway: one fullscreen window (Brave), no bar, no other keys; Brave is started last. When
# Brave quits, sway exits too, and the service starts both again
cat > "$FILES/etc/sway/brave.conf" <<'EOF'
# Brave's sway (browser-session.service): nested on desktop0, only for the volume keys
xwayland disable
default_border none
focus_follows_mouse no

# Volume keys (held: repeated)
bindsym XF86AudioRaiseVolume exec /usr/local/bin/volume up
bindsym XF86AudioLowerVolume exec /usr/local/bin/volume down
bindsym XF86AudioMute        exec /usr/local/bin/volume mute

# Debian's: passes this sway's WAYLAND_DISPLAY (and SWAYSOCK, ...) on to user services (portals)
include /etc/sway/config.d/*

# Last: Brave, on this sway's own socket (sway sets WAYLAND_DISPLAY for it)
exec sh -c '/usr/bin/brave-browser --ozone-platform=wayland; swaymsg exit'
EOF
cat > "$HOMECFG/systemd/user/browser-session.service" <<'EOF'
[Unit]
Description=Brave in a nested sway on desktop0 (slot /mnt/slot)

[Service]
ExecStart=/usr/bin/sway -c /etc/sway/brave.conf
# Waits for desktop0 at boot, reconnects when desktop0 restarts
Restart=always
RestartSec=2

[Install]
WantedBy=default.target
EOF
ln -s ../browser-session.service "$HOMECFG/systemd/user/default.target.wants/browser-session.service"   # enabled
# ping for users: systemd's own 0-2147483647 is refused in a container (wider than its ID map)
echo 'net.ipv4.ping_group_range = 0 65535' > "$FILES/etc/sysctl.d/60-ping.conf"

# The rootfs: Brave from its repository; systemd, ifupdown with dhcpcd; user brave (1000), whose
# session (lingering: no login) runs browser-session.service. Video decoding (VA-API): intel-media-va-driver
# (Intel, Broadwell on), mesa-va-drivers (AMD). libegl1 (with libegl-mesa0): Brave's ANGLE draws through
# the system's libEGL.so.1; brave-browser only depends on libgbm1, so without it the GPU process finds no
# GL and falls back to software (brave://gpu: "Software only, hardware acceleration unavailable").
# DejaVu (without it, fontconfig picks Liberation Mono for everything: the
# sans and serif preferences name none of the other fonts); librsvg2-common: GTK's SVG icons (file
# dialogs), only a Recommends, which mmdebstrap skips; emoji; Chinese, Japanese, Korean (Noto CJK); tzdata.
# libpulse0: Brave plays through PulseAudio (PULSE_SERVER) only if it finds the library, otherwise ALSA,
# which has no card here. sway (without its Recommends: foot, wmenu, swaybg), pulseaudio-utils: pactl
# for the volume keys
curl -fsS -o "$META/brave.gpg" $BRAVE/brave-browser-archive-keyring.gpg
mmdebstrap --mode=unshare --variant=apt --arch=amd64 --skip=output/dev \
	--include=init,ifupdown,dhcpcd-base,dbus-user-session,ca-certificates,passwd,brave-browser,libpulse0,sway,pulseaudio-utils,libegl1,librsvg2-common,intel-media-va-driver,mesa-va-drivers,fonts-dejavu-core,fonts-noto-color-emoji,fonts-noto-cjk,tzdata \
	--customize-hook="upload $META/brave.gpg $KEYRING" --customize-hook="sed -i 's#$META/brave.gpg#$KEYRING#' \"\$1/etc/apt/sources.list\"" \
	--customize-hook='chroot "$1" useradd -m -u 1000 -U -s /bin/bash brave' \
	--customize-hook="tar -C $FILES --owner=0 --group=0 -c . | tar -C \"\$1\" -x --no-overwrite-dir" \
	--customize-hook='cd "$1" && chown -hR 1000:1000 home/brave && chmod 700 home/brave' \
	--customize-hook='mkdir -p "$1/var/lib/systemd/linger" && touch "$1/var/lib/systemd/linger/brave"' \
	--customize-hook='rm -f "$1/etc/apt/apt.conf.d/99mmdebstrap"' \
	--customize-hook='echo LXC_NAME > "$1/etc/hostname"' \
	--customize-hook='printf "127.0.0.1\tlocalhost\n127.0.1.1\tLXC_NAME\n::1\tlocalhost ip6-localhost ip6-loopback\n" > "$1/etc/hosts"' \
	"$RELEASE" "$NAME.rootfs.tar.xz" "deb http://deb.debian.org/debian $RELEASE main" "deb [signed-by=$META/brave.gpg] $BRAVE/ stable main"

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
