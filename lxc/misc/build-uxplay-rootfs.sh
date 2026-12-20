#!/bin/sh
# A UxPlay (AirPlay mirroring) LXC image: Alpine x86_64, as small as it gets. No OpenRC or apk: BusyBox's
# init starts dhcpcd, D-Bus, Avahi (UxPlay's mDNS, on every interface: eth0, and d0-* if the desktop has any)
# and /etc/init.d/uxplay, which runs UxPlay as user uxplay (1000) on the slot's
# Wayland socket and PulseAudio. Video: VA-API on Intel (iHD, i965) and AMD (radeonsi), else FFmpeg.
# Built here, without -march=native (CPUs without AVX): UxPlay, FFmpeg (its four decoders only),
# gst-libav, Mesa's radeonsi VA driver (no LLVM), waylandsink with an idle inhibitor on its window
# (../patches/gstreamer: d0's screen stays on while mirroring). Alpine's GStreamer plugins: only those
# UxPlay uses, copied without their packages (gst-plugins-base would bring Mesa, LLVM and X11).
#   build-uxplay-rootfs.sh [NAME]   -> NAME.rootfs.tar.xz, NAME.meta.tar.xz (NAME: uxplay-alpine)
# As a normal user it runs in a user namespace (uidmap, ranges in /etc/subuid, /etc/subgid). Needs curl,
# xz, 2 GB in TMPDIR. On the box: README.md (lxc-create, the slot, allow gpu).
# Env: ALPINE=3.25, MIRROR, EXTRA_CA=FILE (trusted during the build only),
#      CCACHE_DIR (kept between builds; default ~/.cache/build-uxplay-ccache, empty: no ccache)
set -eu
umask 022

ALPINE=${ALPINE:-3.25} MIRROR=${MIRROR:-https://dl-cdn.alpinelinux.org/alpine} ARCH=x86_64
EXTRA_CA=${EXTRA_CA:-}
CCACHE_DIR=${CCACHE_DIR-${XDG_CACHE_HOME:-$HOME/.cache}/build-uxplay-ccache}
NAME=${1:-uxplay-alpine}
SLOT=/mnt/slot
# UxPlay 1.74 (no release has it yet); gst-libav: Alpine's GStreamer's version
UXPLAY_GIT=https://github.com/FDH2/UxPlay.git
UXPLAY_COMMIT=da52bcc91e79ecd4f4d015427cb0bc232425b71b
FFMPEG_VERSION=9.1
FFMPEG_URL=https://ffmpeg.org/releases/ffmpeg-$FFMPEG_VERSION.tar.xz
FFMPEG_SHA512=9f1578270ebe924fad8309d254b6adbef9a710d0d5a8a78628b94ef01ae0f8ce9286a780901d9aa37f663d26c685acffaa8f4c2d6ffce956a06b6a0928d2cf96
GST_VERSION=1.28.9
GST_LIBAV_URL=https://gstreamer.freedesktop.org/src/gst-libav/gst-libav-$GST_VERSION.tar.xz
GST_LIBAV_SHA512=8aad53044750b6c658f7eba35f9e41be5f76643ffd418849501ab934be95d90dac72e6b13decf92742efb51002af8cb0e28dabda0680295f82ef0dca98d0da5f
GST_BAD_URL=https://gstreamer.freedesktop.org/src/gst-plugins-bad/gst-plugins-bad-$GST_VERSION.tar.xz
GST_BAD_SHA512=12e4be3c29c143b0f2f0dc36a0ea6bc0998ecdb8e801346bd452066e48dc1d9f11d4d1bd4c2cf52538c348d7c5ac1e676165fb7abb706ef319c92aebf78e78a5
MESA_VERSION=26.3.1
MESA_URL=https://archive.mesa3d.org/mesa-$MESA_VERSION.tar.xz
MESA_SHA512=9d56fe98a0b3199f671363c1e3c195eaf5a7465cff6b4fddf6663ca2272537f950b666c466468f5e94318d660f6ef503c4e523feda42c0d1ef89b31392a26272
# The build root: tools, headers, and the plugins to copy (not Alpine's gst-libav: it brings Alpine's FFmpeg)
BUILD_PACKAGES="git patch build-base ccache cmake nasm meson ninja pkgconf python3 py3-mako py3-yaml \
	py3-packaging bison flex glslang libdrm-dev libva-dev zstd-dev expat-dev elfutils-dev openssl-dev \
	libplist-dev wayland-dev wayland-protocols avahi-dev avahi-compat-libdns_sd \
	gstreamer-dev gst-plugins-base-dev gst-plugins-good gst-plugins-bad"
# The image: these, and the libraries the copied files need (by soname)
PACKAGES="alpine-baselayout busybox gstreamer gstreamer-tools intel-media-driver libva-intel-driver dbus avahi \
	dhcpcd"
# Plugins (libgstNAME.so) for appsrc, h264parse, vah264dec, vapostproc, avdec_*, videoconvert, videoscale,
# waylandsink, audioconvert, audioresample, volume, level, pulsesink. playback, autodetect: unused here,
# but UxPlay checks for them at start
PLUGINS="app videoparsersbad va libav videoconvertscale waylandsink audioconvert audioresample volume level \
	pulseaudio playback autodetect"
BUNDLES="gst-plugins-base gst-plugins-good gst-plugins-bad"   # packages copied from, never installed
IMAGE=/image   # in the build root

HERE=$(cd "$(dirname "$0")" && pwd)   # desktop.conf, ../patches
die() { echo "error: $*" >&2; exit 1; }
log() { echo "==> $*"; }

# Not root: again, in a user namespace with its own mounts and processes (gone when it ends)
if [ "$(id -u)" != 0 ]; then
	u=$(id -un)
	command -v newuidmap >/dev/null || die "newuidmap not found (apt install uidmap)"
	grep -q "^$u:" /etc/subuid && grep -q "^$u:" /etc/subgid || die "no range for $u in /etc/subuid, /etc/subgid"
	exec unshare --map-root-user --map-auto --mount --pid --fork --kill-child -- "$0" "$@"
fi
command -v curl >/dev/null && command -v xz >/dev/null || die "curl or xz not found"
[ "$(uname -m)" = $ARCH ] || die "not x86_64"
OUT=$(pwd)
for f in "$NAME.rootfs.tar.xz" "$NAME.meta.tar.xz"; do [ ! -e "$f" ] || die "$f exists; remove it first"; done
fetch() { curl -fsSL ${EXTRA_CA:+--cacert "$EXTRA_CA"} -o "$2" -- "$1"; }
check() { echo "$2  $1" | ${3:-sha512}sum -c - >/dev/null || die "checksum mismatch: $1"; }

WORK=$(mktemp -d)
BUILD_ROOT=$WORK/root
cleanup() {
	# the build root and every mount in it (user namespace: /dev's submounts are locked to it, umount -l takes the tree)
	if mountpoint -q -- "$BUILD_ROOT"; then umount -R -- "$BUILD_ROOT" 2>/dev/null || umount -l -- "$BUILD_ROOT"; fi
	# never through a mount still there (the compiler cache is the user's)
	if grep -qF -e " $WORK/" /proc/self/mounts; then echo "left $WORK: still mounted inside" >&2; else rm -rf -- "$WORK"; fi
}
trap cleanup EXIT INT TERM

# 1. Alpine minirootfs (its name comes from the mirror: a plain file name only)
REL=$MIRROR/v$ALPINE/releases/$ARCH
fetch "$REL/latest-releases.yaml" "$WORK/releases.yaml"
set -- $(awk '/flavor:/ { f = $2 } f == "alpine-minirootfs" && /file:/ { n = $2 }
	f == "alpine-minirootfs" && /sha256:/ { print n, $2; exit }' "$WORK/releases.yaml")
case ${1:-} in alpine-minirootfs-[0-9]*-$ARCH.tar.gz) ;; *) die "no minirootfs in $REL" ;; esac
case $1 in */*|*..*) die "unexpected minirootfs name: $1" ;; esac
log "$1"
fetch "$REL/$1" "$WORK/$1"; check "$WORK/$1" "$2" sha256
mkdir -p -- "$BUILD_ROOT"; tar -xzf "$WORK/$1" -C "$BUILD_ROOT"
mount --bind -- "$BUILD_ROOT" "$BUILD_ROOT"   # a mount point: apk's scripts make / private in their own namespace

# 2. The build root (network and extra CAs for the build only), in a clean environment: the host's CA
#    paths aren't there. ccache's compiler names come first in PATH (cmake, configure, meson use them)
cp -- /etc/resolv.conf "$BUILD_ROOT/etc/resolv.conf"
if [ -n "$EXTRA_CA" ]; then
	cat -- "$EXTRA_CA" >> "$BUILD_ROOT/etc/ssl/certs/ca-certificates.crt"
	cat -- "$EXTRA_CA" >> "$BUILD_ROOT/etc/apk/ca.pem"
	mkdir -p -- "$BUILD_ROOT/usr/local/share/ca-certificates"   # kept when ca-certificates rebuilds the bundle
	cp -- "$EXTRA_CA" "$BUILD_ROOT/usr/local/share/ca-certificates/extra.crt"
fi
mount -t proc proc "$BUILD_ROOT/proc"
mount --rbind /dev "$BUILD_ROOT/dev"; mount --make-rslave "$BUILD_ROOT/dev"   # rslave: our umounts stay out of the host's /dev
mount -t tmpfs tmpfs "$BUILD_ROOT/tmp"
mkdir -p -- "$BUILD_ROOT/build/ccache"
ROOT_PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
if [ -n "$CCACHE_DIR" ]; then
	mkdir -p -- "$CCACHE_DIR"; mount --bind -- "$CCACHE_DIR" "$BUILD_ROOT/build/ccache"
	ROOT_PATH=/usr/lib/ccache/bin:$ROOT_PATH
fi
in_root() {
	env -i PATH="$ROOT_PATH" HOME=/root CCACHE_DIR=/build/ccache CCACHE_MAXSIZE=2G \
		${http_proxy:+"http_proxy=$http_proxy"} ${https_proxy:+"https_proxy=$https_proxy"} \
		${HTTP_PROXY:+"HTTP_PROXY=$HTTP_PROXY"} ${HTTPS_PROXY:+"HTTPS_PROXY=$HTTPS_PROXY"} \
		${no_proxy:+"no_proxy=$no_proxy"} ${NO_PROXY:+"NO_PROXY=$NO_PROXY"} \
		chroot -- "$BUILD_ROOT" "$@"
}
run() { in_root /bin/sh -c "cd /build && { $1; } >/build/log 2>&1" || { tail -n 30 -- "$BUILD_ROOT/build/log"; die "$2"; }; }
unpack() {
	fetch "$2" "$WORK/$1.tar.xz"; check "$WORK/$1.tar.xz" "$3"
	mkdir -- "$BUILD_ROOT/build/$1"; tar -xJf "$WORK/$1.tar.xz" -C "$BUILD_ROOT/build/$1" --strip-components=1
}
log "build root"
run "apk update -q && apk add -q --no-cache $BUILD_PACKAGES" "packages"
run "! apk info -e ffmpeg-libavcodec" "Alpine's FFmpeg is in the build root"
run "apk list -I gstreamer | grep -q '^gstreamer-$GST_VERSION-r'" "Alpine's GStreamer isn't $GST_VERSION (gst-libav's)"

# 3. UxPlay: no -march=native (its default: AVX where built, SIGILL elsewhere), no X11, Avahi's mDNS
#    (USE_DNS_SD: its own mDNS announces on one interface only, the default route's)
log "UxPlay $UXPLAY_COMMIT"
run "git init -q uxplay && cd uxplay && git fetch -q --depth 1 $UXPLAY_GIT $UXPLAY_COMMIT &&
	git checkout -q FETCH_HEAD && [ \$(git rev-parse HEAD) = $UXPLAY_COMMIT ] &&
	cmake -B build -DCMAKE_BUILD_TYPE=Release -DNO_MARCH_NATIVE=ON -DNO_X11_DEPS=ON -DUSE_DNS_SD=1 &&
	make -C build -j\$(nproc) && install -D -s -m 755 build/uxplay /usr/local/bin/uxplay" "UxPlay"

# 4. FFmpeg: the decoders and parsers of UxPlay's streams, nothing else (5 MB, Alpine's 30)
log "FFmpeg $FFMPEG_VERSION"
unpack ffmpeg "$FFMPEG_URL" "$FFMPEG_SHA512"
run "cd ffmpeg && ./configure --prefix=/usr --enable-shared --disable-static --disable-programs --disable-doc \
	--disable-everything --disable-autodetect --enable-pthreads --disable-network --disable-debug --enable-pic \
	--disable-avdevice --disable-swscale --disable-swresample \
	--enable-decoder=h264,hevc,aac,alac --enable-parser=h264,hevc,aac &&
	make -j\$(nproc) && make install && strip --strip-unneeded /usr/lib/libav*.so.*.*" "FFmpeg"

# 5. gst-libav on it: avdec_h264, avdec_aac, avdec_alac
log "gst-libav $GST_VERSION"
unpack gst-libav "$GST_LIBAV_URL" "$GST_LIBAV_SHA512"
run "cd gst-libav && meson setup build --prefix=/usr --buildtype=release -Db_ndebug=true -Ddoc=disabled \
	-Dtests=disabled && ninja -C build && meson install -C build --no-rebuild --strip" "gst-libav"

# 6. Mesa: radeonsi's VA driver (ACO, no LLVM), H.264 and H.265 decoding, nothing else
log "Mesa $MESA_VERSION (radeonsi VA-API)"
unpack mesa "$MESA_URL" "$MESA_SHA512"
run "cd mesa && meson setup build --prefix=/usr --buildtype=release -Db_ndebug=true -Dllvm=disabled \
	-Damd-use-llvm=false -Ddraw-use-llvm=false -Dgallium-drivers=radeonsi -Dvulkan-drivers= -Dplatforms= \
	-Dglx=disabled -Degl=disabled -Dgbm=disabled -Dopengl=false -Dgles1=disabled -Dgles2=disabled \
	-Dgallium-va=enabled -Dgallium-rusticl=false -Dvideo-codecs=h264dec,h265dec -Dshader-cache=disabled \
	-Dxmlconfig=disabled -Dzstd=enabled -Dbuild-tests=false -Dtools= &&
	ninja -C build && meson install -C build --no-rebuild --strip &&
	[ -e /usr/lib/dri/radeonsi_drv_video.so ] && ! ldd /usr/lib/dri/radeonsi_drv_video.so | grep -q LLVM" "Mesa"

# 7. waylandsink with an idle inhibitor on its window (../patches/gstreamer): GStreamer's Wayland library
#    and the plugin, over Alpine's copies
log "waylandsink $GST_VERSION, patched"
unpack gst-plugins-bad "$GST_BAD_URL" "$GST_BAD_SHA512"
cp -- "$HERE/../patches/gstreamer/waylandsink-idle-inhibit.patch" "$BUILD_ROOT/build/"
run "cd gst-plugins-bad && patch -s -p1 -i ../waylandsink-idle-inhibit.patch &&
	meson setup build --prefix=/usr --buildtype=release -Db_ndebug=true -Dauto_features=disabled \
		-Dwayland=enabled && meson compile -C build gstwayland-1.0 gstwaylandsink &&
	install -s -m 755 build/gst-libs/gst/wayland/libgstwayland-1.0.so.0.*[0-9] /usr/lib/ &&   # not its .p folder
	install -s -m 755 build/ext/wayland/libgstwaylandsink.so /usr/lib/gstreamer-1.0/" "waylandsink"

# 8. The image. Copied to /build/out: the plugins, uxplay, the VA driver, and each library they need that
#    is built here or in a bundle; the others become apk's so: names (/build/sonames)
log "image"
cat > "$BUILD_ROOT/build/resolve.sh" <<'EOF'
set -eu
todo=/build/todo done=/build/done; : > $todo; : > $done; : > /build/sonames
for file in "$@"; do echo "$file" >> $todo; done
while [ -s $todo ]; do
	file=$(head -n 1 $todo); sed -i 1d $todo
	grep -qxF -e "$file" $done && continue; echo "$file" >> $done
	mkdir -p -- "/build/out${file%/*}"; cp -a -- "$file" "/build/out$file"
	[ ! -L "$file" ] || { echo "${file%/*}/$(readlink -- "$file")" >> $todo; continue; }
	for soname in $(readelf -d -- "$file" | sed -n 's/.*Shared library: \[\(.*\)\]/\1/p'); do
		lib=$(ls -- /usr/lib/$soname /lib/$soname 2>/dev/null | head -n 1)
		[ -n "$lib" ] || { echo "so:$soname" >> /build/sonames; continue; }
		package=$(apk info -q --who-owns -- "$lib" | head -n 1 | sed 's/-[0-9].*//')
		case "$package: $BUNDLES " in
		:*|*" $package "*) echo "$lib" >> $todo ;;   # built here (no package), or a bundle's
		*) echo "so:$soname" >> /build/sonames ;;
		esac
	done
done
EOF
set --
for plugin in $PLUGINS; do set -- "$@" /usr/lib/gstreamer-1.0/libgst$plugin.so; done
run "BUNDLES='$BUNDLES' sh resolve.sh $* /usr/local/bin/uxplay /usr/lib/dri/radeonsi_drv_video.so" "plugins"
SONAME_DEPS=$(grep -v '^so:libc\.musl' "$BUILD_ROOT/build/sonames" | sort -u | tr '\n' ' ')
run "apk add -q --no-cache --root $IMAGE --initdb --keys-dir /etc/apk/keys \
	--repositories-file /etc/apk/repositories $PACKAGES $SONAME_DEPS && cp -a out/. $IMAGE/ &&
	rm -rf $IMAGE/etc/apk $IMAGE/lib/apk $IMAGE/var/cache/apk $IMAGE/usr/share/apk" "image packages"

# Libraries nothing here loads go (packages' other dependencies: libva's X11, ...). Kept: those the
# programs, plugins and VA drivers need, and what those need (the check below proves it)
cat > "$BUILD_ROOT/build/prune.sh" <<'EOF'
set -eu
root=$1 keep=/build/keep done=/build/done todo=/build/todo; : > $keep; : > $done
find $root/bin $root/sbin $root/usr/bin $root/usr/sbin $root/usr/local/bin $root/usr/libexec $root/usr/lib/gstreamer-1.0 \
	$root/usr/lib/dri -type f > $todo
while [ -s $todo ]; do
	file=$(head -n 1 $todo); sed -i 1d $todo
	grep -qxF -e "$file" $done && continue; echo "$file" >> $done; echo "$file" >> $keep
	for soname in $(readelf -d -- "$file" 2>/dev/null | sed -n 's/.*Shared library: \[\(.*\)\]/\1/p'); do
		for dir in /lib /usr/lib /usr/lib/pulseaudio; do
			[ -e "$root$dir/$soname" ] || continue
			echo "$root$dir/$soname" >> $keep; readlink -f -- "$root$dir/$soname" >> $todo; break
		done
	done
done
for lib in $root/lib/*.so* $root/usr/lib/*.so* $root/usr/lib/pulseaudio/*.so*; do
	grep -qxF -e "$lib" $keep || rm -f -- "$lib"
done
[ -e $root/usr/lib/libX11.so.6 ] || rm -rf $root/usr/share/X11
[ -e $root/usr/lib/libasound.so.2 ] || rm -rf $root/usr/share/alsa
rm -rf $root/usr/share/hwdata $root/usr/share/aclocal $root/usr/lib/pkgconfig $root/usr/include
EOF
run "sh prune.sh $IMAGE" "pruning"

# 9. The image's files. Boot without OpenRC: BusyBox's init (lxc-stop: SIGPWR) mounts /run and /tmp, brings
#    up lo, starts dhcpcd (every ethN, also those that appear later), D-Bus and Avahi, and runs UxPlay,
#    again whenever it ends
ROOT=$BUILD_ROOT$IMAGE
run "chroot $IMAGE adduser -D -u 1000 -s /sbin/nologin -g UxPlay uxplay" "adduser"
cat > "$ROOT/etc/inittab" <<'EOF'
# BusyBox init, no OpenRC. UxPlay: /etc/init.d/uxplay, started again whenever it ends (restart: pkill uxplay)
::sysinit:/bin/mount -t tmpfs -o mode=755,nosuid,nodev tmpfs /run
::sysinit:/bin/mount -t tmpfs -o mode=1777,nosuid,nodev tmpfs /tmp
::sysinit:/sbin/ip link set lo up
::sysinit:/sbin/dhcpcd -b
::sysinit:/usr/bin/dbus-uuidgen --ensure
::sysinit:/bin/mkdir -p /run/dbus
::sysinit:/usr/bin/dbus-daemon --system
::sysinit:/usr/sbin/avahi-daemon -D
::respawn:/etc/init.d/uxplay
EOF
cat > "$ROOT/etc/dhcpcd.conf" <<'EOF'
# dhcpcd (init, -b: in the background): eth0 and d0's extra interfaces, brought up when they
# appear; IPv6 router advertisements handled here, not by the kernel
hostname
allowinterfaces eth0 d0-*
option domain_name_servers, domain_name, domain_search, rapid_commit
require dhcp_server_identifier
slaac private
noipv4ll
# d0-DEVICE: an extra interface d0 gave the desktop on another network (on the host's DEVICE,
# e.g. d0-phy0-sta0): an address there, so AirPlay clients on that network find UxPlay; the
# default route and DNS stay eth0's (OpenWrt's). Its MAC address is the host's (an ipvlan), and
# other desktops' there too: a client ID from the desktop's own DUID (a MAC address and the time,
# made at its first start and kept) gets it a lease of its own; without one, dnsmasq hands it the
# host's lease, found by the MAC
interface d0-*
	nogateway
	nohook resolv.conf
	broadcast
	duid
EOF
cat > "$ROOT/usr/lib/dhcpcd/dhcpcd-hooks/05-addr-gen" <<'EOF'
# fe80 addresses not built from the MAC (an ipvlan shares the host's MAC, its fe80 would be the
# host's). Down and up again: the address is made when the link comes up (LXC may have brought it
# up already, and dhcpcd only brings up a link that was down when it started)
if [ "$reason" = PREINIT ]; then
	ip link set dev "$interface" down
	echo 3 > "/proc/sys/net/ipv6/conf/$interface/addr_gen_mode"
	ip link set dev "$interface" up
fi
EOF
cat > "$ROOT/etc/uxplay.conf" <<'EOF'
# /etc/init.d/uxplay's settings (after a change: pkill uxplay)
# NAME: the name the phone lists (empty: the host name)
NAME=
# MODE: auto (gpu if VA-API decodes H.264 here, else soft), gpu (VA-API: Intel, AMD), soft (FFmpeg)
MODE=auto
# Asked of the phone: size (wxh, or wxh@r with r the refresh, else 60) and frames per second
SIZE=1920x1080
FPS=30
# Delay of picture and sound (ms), to ride out the phone's bursts over Wi-Fi (Ethernet: 100 or less)
DELAY=275
# Frames this late (ms) are dropped
LATENESS=25
# More uxplay options, split on spaces (uxplay -h)
ARGS=
EOF
mkdir -p -- "$ROOT/etc/init.d"
cat > "$ROOT/etc/init.d/uxplay" <<EOF
#!/bin/sh
# UxPlay as user uxplay: its window on the slot's Wayland socket, its sound to the slot's PulseAudio.
# gpu: VA-API decodes; vapostproc hands waylandsink a DMA-BUF in BT.601 limited range (what wlroots
#   assumes for YUV), without a copy through the CPU
# soft: FFmpeg decodes; -srgb stays on (off: washed out)
# Run by init (/etc/inittab); settings: /etc/uxplay.conf
NAME= MODE=auto SIZE=1920x1080 FPS=30 DELAY=275 LATENESS=25 ARGS=
[ ! -r /etc/uxplay.conf ] || . /etc/uxplay.conf
export XDG_RUNTIME_DIR=/tmp/uxplay WAYLAND_DISPLAY=$SLOT/wayland/wayland-0 PULSE_SERVER=unix:$SLOT/pulse/native
# As uxplay (HOME etc. its own). --: BusyBox's su would take the program's options (-n, --exists) as its own
user() { su -s /bin/sh -c 'exec "\$0" "\$@"' -- uxplay "\$@"; }
mkdir -p -m 700 "\$XDG_RUNTIME_DIR" && chown 1000:1000 "\$XDG_RUNTIME_DIR"
n=0; while [ ! -S "\$WAYLAND_DISPLAY" ]; do
	[ \$n = 5 ] && echo "uxplay: waiting for \$WAYLAND_DISPLAY (d0 running? the slot's desktop?)"
	n=\$((n + 1)); sleep 1
done
if [ "\$MODE" = auto ]; then
	MODE=soft
	ls /dev/dri/renderD* >/dev/null 2>&1 && user gst-inspect-1.0 --exists vah264dec &&
		user gst-inspect-1.0 --exists vapostproc && MODE=gpu
fi
echo "uxplay: \$MODE"
set -- -n "\${NAME:-\$(hostname)}" -nh -fs -s "\$SIZE" -fps "\$FPS" -vsync "\$DELAY" -as pulsesink \\
	-vs "waylandsink ts-offset=\${DELAY}000000 max-lateness=\${LATENESS}000000 qos=false"
if [ "\$MODE" = gpu ]; then
	set -- "\$@" -vd vah264dec -srgb no \\
		-vc 'vapostproc ! capsfilter caps="video/x-raw(memory:DMABuf),format=DMA_DRM,colorimetry=bt601"'
else
	set -- "\$@" -avdec
fi
set -f   # ARGS: split on spaces, never globbed (not before: the check above globs /dev/dri)
user /usr/local/bin/uxplay "\$@" \$ARGS
sleep 2   # then init starts it again
EOF
chmod 755 "$ROOT/etc/init.d/uxplay"

# 10. Check: every library found, every element UxPlay checks for or uses there, uxplay runs as uxplay
log "check"
cat > "$ROOT/tmp/check.sh" <<'EOF'
set -eu
export HOME=/tmp
for file in /usr/local/bin/uxplay /usr/bin/gst-* /usr/libexec/gstreamer-1.0/* /usr/lib/gstreamer-1.0/*.so \
	/usr/lib/dri/*.so /usr/bin/dbus-daemon /usr/sbin/avahi-daemon /sbin/dhcpcd; do
	if /lib/ld-musl-x86_64.so.1 --list "$file" | grep "not found"; then echo "in $file"; exit 1; fi
done
/lib/ld-musl-x86_64.so.1 --list /usr/local/bin/uxplay | grep -q libdns_sd || { echo "uxplay: not Avahi's mDNS"; exit 1; }
id messagebus >/dev/null && id avahi >/dev/null   # made by the packages' scripts
for element in appsrc queue capsfilter h264parse h265parse avdec_h264 avdec_aac avdec_alac videoconvert \
	videoscale waylandsink audioconvert audioresample volume level pulsesink playbin autovideosink; do
	gst-inspect-1.0 --exists $element || { echo "no element $element"; exit 1; }
done
su -s /bin/sh -c 'exec "$0" "$@"' -- uxplay /usr/local/bin/uxplay -h >/dev/null
EOF
run "chroot $IMAGE sh /tmp/check.sh" "the image is missing something (above)"
rm -rf -- "$ROOT/tmp" "$ROOT/dev"; mkdir -m 1777 -- "$ROOT/tmp"; mkdir -m 755 -- "$ROOT/dev"   # the check's files
log "$(du -sh -- "$ROOT" | cut -f1) unpacked"

# 11. The rootfs and the metadata: the files lxc-create fills in (none: the name is LXC's lxc.uts.name,
#     nothing reads /etc/hostname), what it leaves out (unprivileged: no device nodes, LXC makes /dev at
#     each start), and the container config (desktop.conf, every desktop's)
tar -C "$ROOT" --numeric-owner -cJf "$OUT/$NAME.rootfs.tar.xz" .
META=$WORK/meta
mkdir -- "$META"
: > "$META/templates"
echo './dev/*' > "$META/excludes-user"
cp -- "$HERE/desktop.conf" "$META/config"
{ cat -- "$HERE/desktop.conf"; echo 'lxc.include = LXC_TEMPLATE_CONFIG/userns.conf'; } > "$META/config-user"
tar -cJf "$OUT/$NAME.meta.tar.xz" -C "$META" config config-user templates excludes-user
log "$NAME.rootfs.tar.xz ($(du -h -- "$OUT/$NAME.rootfs.tar.xz" | cut -f1)), $NAME.meta.tar.xz"
