#!/bin/sh
# A Brave LXC image: Debian amd64 with systemd and Debian's defaults (ifupdown with DHCP, D-Bus user session),
# Brave as user brave, nothing unique. Built rootless with mmdebstrap (uidmap, ranges in /etc/subuid,
# /etc/subgid; not x86_64: qemu-user-static). Writes NAME.rootfs.tar.xz and NAME.meta.tar.xz (default NAME
# brave-sid). On the box: README.md (lxc-create, then the desktop's map and slot)
set -eu   # also when run as sh SCRIPT (the #! line is ignored then)
umask 022   # the files below: root's 644/755 in the image
# sid: its sway uses wlroots 0.20, which ../patches/wlroots fits (sharp at d0's fractional scale)
RELEASE=${RELEASE:-sid}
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
mkdir -p "$FILES/etc/network" "$FILES/etc/sysctl.d" "$FILES/etc/sway/config.d" "$FILES/usr/local/bin" "$HOMECFG/environment.d" "$HOMECFG/systemd/user/default.target.wants"
printf 'auto lo\niface lo inet loopback\n\nauto eth0\niface eth0 inet dhcp\niface eth0 inet6 auto\n' \
	> "$FILES/etc/network/interfaces"
# brave's session environment (Brave, and anything D-Bus starts for it): the slot's display and sound
cat > "$HOMECFG/environment.d/50-slot.conf" <<'EOF'
WAYLAND_DISPLAY=/mnt/slot/wayland/wayland-0
XDG_SESSION_TYPE=wayland
XDG_CURRENT_DESKTOP=sway
PULSE_SERVER=unix:/mnt/slot/pulse/native
# UTF-8 (built into glibc, no locales package): otherwise the C locale, ASCII only, e.g. for file names
LANG=C.UTF-8
EOF
cat > "$FILES/etc/sway/config.d/90-brave.conf" <<'EOF'
# No title bars or borders: d0's window already frames the session
default_border none
# Debian's bar (bar-0): the date and time, and the battery when there is one
bar bar-0 status_command while b=$(cat /sys/class/power_supply/BAT*/capacity 2>/dev/null | head -n1); date +"${b:+[BAT:$b%]}[%Y-%m-%d %X]"; do sleep 1; done
exec brave-origin
EOF
# brave-origin: Brave with its flags (sway, wmenu, foot): /usr/local/bin comes before /usr/bin in PATH.
# brave-origin-stable: Brave as shipped, without them.
# zero-copy: decoded video frames go to d0 without copies (4K without dropped frames); a 4 MB audio buffer limit (the video one stays at its default); QUIC off; V8's optimizing
# compilers off (Maglev, TurboFan: where most of V8's exploited bugs are; slower heavy JavaScript)
cat > "$FILES/usr/local/bin/brave-origin" <<'EOF'
#!/bin/sh
exec /usr/bin/brave-origin-stable --ozone-platform=wayland --enable-zero-copy --mse-audio-buffer-size-limit-mb=4 \
	--disable-quic --js-flags=--no-opt "$@"
EOF
chmod 755 "$FILES/usr/local/bin/brave-origin"
cat > "$HOMECFG/systemd/user/browser-session.service" <<'EOF'
[Unit]
Description=Brave on d0 (slot /mnt/slot)

[Service]
# The slot's display and sound for sway itself: sid's systemd (263) didn't give it environment.d's
EnvironmentFile=%h/.config/environment.d/50-slot.conf
ExecStart=/usr/bin/sway
# Waits for d0 at boot, reconnects when d0 restarts
Restart=always
RestartSec=2

[Install]
WantedBy=default.target
EOF
ln -s ../browser-session.service "$HOMECFG/systemd/user/default.target.wants/browser-session.service"   # enabled
# ping for users: systemd's own 0-2147483647 is refused in a container (wider than its ID map)
echo 'net.ipv4.ping_group_range = 0 65535' > "$FILES/etc/sysctl.d/60-ping.conf"

# The rootfs: Brave Origin (brave-origin, Brave's stripped-down browser; free on Linux) from Brave's
# repository; systemd, ifupdown with dhcpcd; user brave (1000), whose
# session (lingering: no login) runs browser-session.service. Video decoding (VA-API): intel-media-va-driver
# (Intel, Broadwell on), mesa-va-drivers (AMD); vainfo lists what the driver decodes. libegl1 (with libegl-mesa0): Brave's ANGLE draws through
# the system's libEGL.so.1; brave-origin only depends on libgbm1, so without it the GPU process finds no
# GL and falls back to software (brave://gpu: "Software only, hardware acceleration unavailable").
# DejaVu (without it, fontconfig picks Liberation Mono for everything: the
# sans and serif preferences name none of the other fonts); librsvg2-common: GTK's SVG icons (file
# dialogs), only a Recommends, which mmdebstrap skips; emoji; Chinese, Japanese, Korean (Noto CJK); tzdata.
# libpulse0: Brave plays through PulseAudio (PULSE_SERVER) only if it finds the library, otherwise ALSA,
# which has no card here. foot and wmenu: the terminal ($mod+Return) and launcher ($mod+d) that Debian's
# sway config names, only Recommends (Brave starts with the session; closed, it is started from there).
# mount: systemd runs it for tmp.mount (/tmp in RAM); without it /tmp stays on disk
curl -fsS -o "$META/brave.gpg" $BRAVE/brave-browser-archive-keyring.gpg

# Patched wlroots and sway (../patches/wlroots, ../patches/sway): the nested sway sharp at d0's scale, its
# cursor, a playing video keeping d0's screen on (idle inhibition passed on), and a locked pointer's motion
# (Blender's drags) as d0 sends it. Debian's source packages
# with the patches, built in a throwaway chroot of the same release (nothing kept but the two .debs):
# wlroots first, installed there, then sway against it, depending on that exact version
WLR=$HERE/../patches/wlroots
cat > "$META/desktop-build.sh" <<'EOF'
set -e
export DEBEMAIL=superwrt@localhost DEB_BUILD_OPTIONS=nocheck
cd /root && apt-get source wlroots && cd wlroots-*/ && apt-get build-dep -y .
for p in mr5395-nested-hidpi mr5395-cursor idle-inhibit-forward; do patch -p1 < ../$p.patch; done
# no -Werror: a newer libinput has a switch type wlroots doesn't handle
sed -i 's/dh_auto_configure -- -Dbackends=drm,libinput,x11$/& -Dwerror=false/' debian/rules
grep -q werror=false debian/rules
dch -l +superwrt "MR !5395 (nested HiDPI), its cursor fix, idle inhibition passed on to the parent"
dpkg-buildpackage -b -uc -us
cd /root && cp $(ls libwlroots-*.deb | grep -E '^libwlroots-[0-9.]+_') libwlroots.deb   # the library only
apt-get install -y ./libwlroots.deb ./libwlroots-*-dev_*.deb
lib=$(dpkg-deb -f libwlroots.deb Package) v=$(dpkg-deb -f libwlroots.deb Version)
apt-get source sway && cd sway-*/ && apt-get build-dep -y .
for p in idle-inhibit-forward nested-relative-motion; do patch -p1 < ../sway-$p.patch; done
# needs our wlroots (wlr_wl_output_set_idle_inhibit); no -Werror: a newer libinput warns about sway's code
sed -i "/^Package: sway\$/,/^Depends:/ s/^Depends:\$/Depends:\n $lib (>= $v),/" debian/control
sed -i 's/dh_auto_configure -- --libexecdir=lib$/& -Dwerror=false/' debian/rules
grep -q "$lib (>= $v)" debian/control && grep -q werror=false debian/rules
dch -l +superwrt "idle inhibition passed on to the parent compositor (needs $lib $v), its position no relative motion"
dpkg-buildpackage -b -uc -us
cd /root && cp sway_*_amd64.deb sway.deb
EOF
mmdebstrap --mode=unshare --variant=buildd --arch=amd64 --include=devscripts \
	--customize-hook="copy-in $WLR/mr5395-nested-hidpi.patch $WLR/mr5395-cursor.patch $WLR/idle-inhibit-forward.patch $META/desktop-build.sh /root" \
	--customize-hook="upload $HERE/../patches/sway/idle-inhibit-forward.patch /root/sway-idle-inhibit-forward.patch" \
	--customize-hook="upload $HERE/../patches/sway/nested-relative-motion.patch /root/sway-nested-relative-motion.patch" \
	--customize-hook='chroot "$1" sh /root/desktop-build.sh' \
	--customize-hook="download /root/libwlroots.deb $META/libwlroots.deb" \
	--customize-hook="download /root/sway.deb $META/sway.deb" \
	"$RELEASE" /dev/null "deb http://deb.debian.org/debian $RELEASE main" "deb-src http://deb.debian.org/debian $RELEASE main"

mmdebstrap --mode=unshare --variant=apt --arch=amd64 --skip=output/dev \
	--include=init,mount,ifupdown,dhcpcd-base,dbus-user-session,ca-certificates,passwd,brave-origin,libpulse0,sway,foot,wmenu,pulseaudio-utils,libegl1,librsvg2-common,intel-media-va-driver,mesa-va-drivers,vainfo,fonts-dejavu-core,fonts-noto-color-emoji,fonts-noto-cjk,tzdata \
	--customize-hook="upload $META/brave.gpg $KEYRING" --customize-hook="sed -i 's#$META/brave.gpg#$KEYRING#' \"\$1/etc/apt/sources.list\"" \
	--customize-hook="upload $META/libwlroots.deb /tmp/libwlroots.deb" --customize-hook="upload $META/sway.deb /tmp/sway.deb" \
	--customize-hook='chroot "$1" sh -c "apt-get install -y /tmp/libwlroots.deb /tmp/sway.deb && apt-mark hold \$(dpkg-deb -f /tmp/libwlroots.deb Package) sway" && rm "$1"/tmp/*.deb' \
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
