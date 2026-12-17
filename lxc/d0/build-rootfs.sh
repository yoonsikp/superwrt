#!/bin/sh
# d0's root filesystem: Alpine x86_64 with sway (patched), seatd, foot, Mesa (no LLVM), sec_ctx_wl
#   lxc/d0/build-rootfs.sh OUTDIR    -> two ways into an image:
#     OUTDIR/d0-base-VERSION.tar.zst (config, rootfs/): the d0-base package's source (feed/utils/d0-base).
#       VERSION: today's date and the last commit to lxc/d0
#     OUTDIR/files: the same two, for image.sh -F OUTDIR/files (without d0-base)
# As a normal user it runs in a user namespace: that user is root, its /etc/subuid, /etc/subgid ranges the
# other IDs (needs uidmap). Owners don't matter in the image (erofs --all-root). Not x86_64: qemu-user-static.
# Env: ALPINE=3.23, MIRROR, EXTRA_CA=FILE (trusted during the build only), SWAY_SOURCE=FILE (+ SWAY_SHA512),
#      MESA_LLVM=1 (keep Alpine's Mesa: quick, bigger)
set -eu

ALPINE=${ALPINE:-3.23} MIRROR=${MIRROR:-https://dl-cdn.alpinelinux.org/alpine} ARCH=x86_64
EXTRA_CA=${EXTRA_CA:-} MESA_LLVM=${MESA_LLVM:-} SWAY_SOURCE=${SWAY_SOURCE:-}
# jetbrains font: the login terminal (the cursor theme: rootfs/usr/share/icons, below);
# droid-nonlatin: CJK, Arabic, Hebrew, Thai, … in title bars (DejaVu has none; 13 MB, font-noto-cjk is 89 MB)
PACKAGES="sway seatd foot mesa-dri-gallium libinput font-dejavu font-droid-nonlatin font-jetbrains-mono-vf socat tini swayidle pamixer"
# pamixer (the volume keys) comes with PulseAudio's client library and all that links (7.4 MB). Of it,
# what pamixer never loads (3.5 MB), deleted in step 7:
PAMIXER_UNUSED="usr/share/alsa usr/bin/aserver usr/bin/sndfile-* \
	usr/lib/libasound.so.* usr/lib/libatopology.so.* usr/lib/libgomp.so.* usr/lib/libltdl.so* \
	usr/lib/liborc-0.4.so.* usr/lib/libout123.so.* usr/lib/libpulse-simple.so.* usr/lib/libsoxr*.so.* \
	usr/lib/libspeexdsp.so.* usr/lib/libsyn123.so.* usr/lib/libtdb.so.* usr/lib/libvorbisfile.so.* \
	usr/lib/pulseaudio/libpulsecore-*.so usr/lib/pulseaudio/libpulsedsp.so"
BUILD_DEPS="build-base wayland-dev wayland-protocols pkgconf"
# sway and Mesa: the same sources as Alpine's packages (aports, 3.23)
SWAY_VERSION=1.11
SWAY_URL=https://github.com/swaywm/sway/archive/$SWAY_VERSION/sway-$SWAY_VERSION.tar.gz
SWAY_SHA512=${SWAY_SHA512:-7366b494308b8773e6051a67286e7abe422bb390f58def8df143d6334b949ef4c5df7e8086332053ff57ec65518f5b04f11a2c31bb57a31dd234eda82457aed5}
SWAY_PATCHES="sway-sandboxed-placement.patch sway-bind-passthrough.patch sway-title-overlay.patch sway-xdg-shell-v6.patch sway-focus-end-grab.patch sway-sandbox-globals.patch"
SWAY_BUILD_DEPS="basu-dev cairo-dev eudev-dev gdk-pixbuf-dev json-c-dev libcap-utils libevdev-dev libinput-dev libxkbcommon-dev linux-pam-dev meson ninja pango-dev pcre2-dev wayland-dev wayland-protocols wlroots-dev build-base pkgconf patch"
MESA_VERSION=25.2.7
MESA_URL=https://mesa.freedesktop.org/archive/mesa-$MESA_VERSION.tar.xz
MESA_SHA512=87dd815e0d11d6ec0eb969ee93d3f376103bb899d90599e0b7902394e41c58139384df79f89633e132ca969348d3320f55308a74651d409b454d51f1bcda27bc
MESA_BUILD_DEPS="build-base bison flex meson python3 py3-mako py3-packaging py3-ply py3-yaml py3-cparser libdrm-dev elfutils-dev eudev-dev expat-dev libx11-dev libxext-dev libxfixes-dev libxrandr-dev libxxf86vm-dev libxdamage-dev libxshmfence-dev libxcb-dev wayland-dev wayland-protocols xorgproto zlib-dev zstd-dev libxml2-dev glslang-dev cbindgen llvm21-dev clang21-dev libclc-dev spirv-llvm-translator-dev spirv-tools-dev"

HERE=$(cd "$(dirname "$0")" && pwd)
die() { echo "error: $*" >&2; exit 1; }
log() { echo "==> $*"; }
[ $# -eq 1 ] || die "usage: $0 OUTDIR"

# Not root: again, in a user namespace with its own mounts and processes (gone when it ends)
if [ "$(id -u)" != 0 ]; then
	u=$(id -un)
	command -v newuidmap >/dev/null || die "newuidmap not found (apt install uidmap)"
	grep -q "^$u:" /etc/subuid && grep -q "^$u:" /etc/subgid || die "no range for $u in /etc/subuid, /etc/subgid"
	BUILD_USERNS=1 exec unshare --map-root-user --map-auto --mount --pid --fork --kill-child -- "$0" "$@"
fi
OUT=$(mkdir -p "$1" && cd "$1" && pwd)
command -v zstd >/dev/null || die "zstd not found"
V=$(date -u +%Y.%m.%d)-$(git -C "$HERE" log -1 --abbrev=7 --format=%h -- .) || die "no git history for $HERE"
D0=$OUT/files/usr/share/lxc-system/d0 ROOT=$D0/rootfs
[ ! -e "$ROOT" ] || die "$ROOT exists; remove it first"
[ "$(uname -m)" = $ARCH ] || [ -e /proc/sys/fs/binfmt_misc/qemu-x86_64 ] || die "not x86_64 and no qemu-x86_64 binfmt"
fetch() { curl -fsSL -o "$2" "$1"; }
check() { echo "$2  $1" | ${3:-sha512}sum -c - >/dev/null || die "checksum mismatch: $1"; }

WORK=$(mktemp -d)
cleanup() {
	for m in tmp dev proc; do   # user namespace: /dev's submounts are locked to it, umount -l takes the tree
		if mountpoint -q "$ROOT/$m" 2>/dev/null; then umount -R "$ROOT/$m" 2>/dev/null || umount -l "$ROOT/$m"; fi
	done
	rm -rf "$WORK"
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
mkdir -p "$ROOT"; tar -xzf "$WORK/$1" -C "$ROOT"

# 2. chroot (network and extra CAs for the build only)
cp /etc/resolv.conf "$ROOT/etc/resolv.conf"
CA_FILES="etc/ssl/certs/ca-certificates.crt etc/apk/ca.pem"
if [ -n "$EXTRA_CA" ]; then
	for f in $CA_FILES; do
		if [ -f "$ROOT/$f" ]; then cp -p "$ROOT/$f" "$WORK/$(echo "$f" | tr / _)"; fi
		cat "$EXTRA_CA" >> "$ROOT/$f"
	done
fi
mount -t proc proc "$ROOT/proc"
mount --rbind /dev "$ROOT/dev"; mount --make-rslave "$ROOT/dev"   # rslave: our umounts stay out of the host's /dev
mount -t tmpfs tmpfs "$ROOT/tmp"
run() { chroot "$ROOT" /bin/sh -c "$*"; }
version() { run "apk list -I $1 2>/dev/null" | sed -n "s/^$1-\([0-9.]*\)-r.*/\1/p"; }

# 3. Packages, sec_ctx_wl and sec_pulse
log "packages"
run "apk update -q && apk add -q --no-cache $PACKAGES"
log "sec_ctx_wl, sec_pulse"
mkdir -p "$ROOT/tmp/sec_ctx_wl"
cp "$HERE/sec_ctx_wl.c" "$HERE/sec_pulse.c" "$HERE/Makefile" "$ROOT/tmp/sec_ctx_wl/"
run "apk add -q --no-cache --virtual .sec_ctx_wl-build $BUILD_DEPS &&
	make -s -C /tmp/sec_ctx_wl install PREFIX=/usr/local && apk del -q .sec_ctx_wl-build"

# 4. sway with our patches (see each), over Alpine's binary: like Alpine's build, without its cap_sys_nice
log "sway $SWAY_VERSION, patched"
[ "$(version sway)" = $SWAY_VERSION ] || die "Alpine's sway is $(version sway), the patches are for $SWAY_VERSION"
if [ -n "$SWAY_SOURCE" ]; then cp "$SWAY_SOURCE" "$WORK/sway.tar.gz"; else fetch "$SWAY_URL" "$WORK/sway.tar.gz"; fi
check "$WORK/sway.tar.gz" "$SWAY_SHA512"
mkdir -p "$ROOT/tmp/sway"
tar -xzf "$WORK/sway.tar.gz" -C "$ROOT/tmp/sway" --strip-components=1
for p in $SWAY_PATCHES; do cp "$HERE/sway/$p" "$ROOT/tmp/sway/"; done
run "apk add -q --no-cache --virtual .sway-build $SWAY_BUILD_DEPS && cd /tmp/sway &&
	for p in $SWAY_PATCHES; do patch -s -p1 < \$p || exit 1; done &&
	{ meson setup build --prefix=/usr --sysconfdir=/etc -Dbuildtype=release -Db_lto=false \
		-Dsd-bus-provider=basu -Dswaybar=false -Dswaynag=false -Dman-pages=disabled -Ddefault-wallpaper=false &&
	  meson compile -C build sway/sway; } >/tmp/build.log 2>&1 || { tail -30 /tmp/build.log; exit 1; }
	install -m 755 build/sway/sway /usr/bin/sway && cd / && apk del -q .sway-build"

# 5. Mesa without LLVM (Alpine's links libLLVM, 170 MiB): radeonsi, iris, crocus, softpipe. Stage 1 builds
#    iris's shader tools with LLVM, stage 2 Mesa with them; libLLVM is deleted. Its libGL (GLX, for X11
#    programs: none here) is left out: it needs libXxf86vm, which isn't installed
if [ "$MESA_LLVM" = 1 ]; then
	log "Mesa: Alpine's, with LLVM"
else
	log "Mesa $MESA_VERSION without LLVM (up to an hour)"
	[ "$(version mesa)" = $MESA_VERSION ] || die "Alpine's Mesa is $(version mesa), this build is for $MESA_VERSION"
	fetch "$MESA_URL" "$WORK/mesa.tar.xz"; check "$WORK/mesa.tar.xz" "$MESA_SHA512"
	mkdir -p "$ROOT/tmp/mesa"
	tar -xJf "$WORK/mesa.tar.xz" -C "$ROOT/tmp/mesa" --strip-components=1
	run "apk add -q --no-cache --virtual .mesa-build $MESA_BUILD_DEPS && cd /tmp/mesa && {
		PATH=\$PATH:/usr/lib/llvm21/bin meson setup tools -Dllvm=enabled -Dshared-llvm=enabled \
			-Dgallium-drivers=iris -Dvulkan-drivers= -Dplatforms= -Dglx=disabled -Degl=disabled \
			-Dgbm=disabled -Dopengl=false -Dgles1=disabled -Dgles2=disabled -Dmesa-clc=enabled \
			-Dprecomp-compiler=enabled -Dintel-rt=disabled -Dvideo-codecs= -Dbuild-tests=false &&
		ninja -C tools src/compiler/clc/mesa_clc src/compiler/spirv/vtn_bindgen2 &&
		cp tools/src/compiler/clc/mesa_clc tools/src/compiler/spirv/vtn_bindgen2 /usr/local/bin/ &&
		meson setup build --prefix=/usr --buildtype=release -Db_ndebug=true -Dllvm=disabled \
			-Damd-use-llvm=false -Ddraw-use-llvm=false -Dmesa-clc=system -Dprecomp-compiler=system \
			-Dgallium-drivers=radeonsi,iris,crocus,softpipe -Dvulkan-drivers= -Dplatforms=x11,wayland \
			-Dglx=dri -Dgbm=enabled -Degl=enabled -Dgles1=enabled -Dgles2=enabled -Dexpat=enabled \
			-Dzstd=enabled -Dshader-cache=enabled -Dxmlconfig=enabled -Dgallium-va=disabled \
			-Dgallium-vdpau=disabled -Dgallium-rusticl=false -Dvideo-codecs= -Dbuild-tests=false \
			-Dintel-rt=disabled &&
		ninja -C build && DESTDIR=/tmp/mesa/dest meson install -C build --no-rebuild --strip; \
		} >/tmp/build.log 2>&1 || { tail -30 /tmp/build.log; exit 1; }
		rm -rf dest/usr/include dest/usr/lib/pkgconfig dest/usr/lib/libGL.so* /usr/lib/dri/*_dri.so /usr/local/bin/mesa_clc /usr/local/bin/vtn_bindgen2 &&
		cp -a dest/usr/. /usr/ && cd / && apk del -q .mesa-build &&
		! ldd /usr/lib/libgallium-$MESA_VERSION.so | grep -q libLLVM && rm -f /usr/lib/libLLVM*" ||
		die "the Mesa build failed, or libgallium still needs libLLVM"
fi

# 6. Users: display 65000 (not 1000: a privileged desktop's first user; = user in init.d/d0-login),
#    audio 65001 (sec_pulse; = group of the host's /run/pulse-share). Then our files
log "users, files"
run 'getent group seat >/dev/null || addgroup -S seat
	addgroup -g 65000 display && adduser -D -u 65000 -G display -s /sbin/nologin display
	for g in seat video input; do addgroup display $g; done
	delgroup audio 2>/dev/null
	addgroup -g 65001 audio && adduser -D -u 65001 -G audio -s /sbin/nologin audio'
# With them, the cursor theme (rootfs/usr/share/icons): Simp1e Mix Dark (GPL-3.0, gitlab.com/cursors/simp1e,
# release 20230817 as built on gnome-look; not packaged by Alpine), sharp at 24 px: solid strokes, little
# anti-aliasing
cp -R "$HERE/rootfs/." "$ROOT/"
chmod 755 "$ROOT/usr/local/bin/"* "$ROOT/usr/local/sbin/"*
chmod 644 "$ROOT/etc/sway/config" "$ROOT/etc/sway/local.conf"

# 7. Build-only state out, a record of what's in. Last of the chroot: the files pamixer doesn't load
#    (other packages' builds above still had them); it has to start without them
run "cd / && rm -rf $PAMIXER_UNUSED && pamixer --version >/dev/null" ||
	die "pamixer doesn't start without PAMIXER_UNUSED (an Alpine update?)"
if [ -n "$EXTRA_CA" ]; then
	for f in $CA_FILES; do
		s=$WORK/$(echo "$f" | tr / _)
		if [ -f "$s" ]; then cp -p "$s" "$ROOT/$f"; else rm -f "$ROOT/$f"; fi
	done
fi
rm -rf "$ROOT/etc/resolv.conf" "$ROOT/var/cache/apk/"* "$ROOT/root/.ash_history"
{
	echo "# d0 rootfs, built $(date -u +%Y-%m-%dT%H:%M:%SZ): Alpine $(cat "$ROOT/etc/alpine-release"), $(run 'sway --version')"
	echo "# sway rebuilt with $SWAY_PATCHES"
	if [ "$MESA_LLVM" = 1 ]; then echo "# Mesa: Alpine's, with LLVM"; else echo "# Mesa $MESA_VERSION without LLVM"; fi
	echo "# pamixer's packages without the files it doesn't load (PAMIXER_UNUSED)"
	awk '/^P:/ { p = substr($0, 3) } /^V:/ { print p "-" substr($0, 3) }' "$ROOT/lib/apk/db/installed" | sort
} > "$ROOT/etc/d0.packages"
cleanup; trap - EXIT INT TERM

log "packing"
TAR=$OUT/d0-base-$V.tar.zst
cp "$HERE/config" "$D0/config"
tar -C "$D0" -c config rootfs | zstd -q -T0 -19 -o "$TAR"

# The output to the user who ran this
if [ "${BUILD_USERNS:-}" = 1 ]; then chown -R 0:0 "$OUT"
elif [ -n "${SUDO_UID:-}" ]; then chown -R "$SUDO_UID:${SUDO_GID:-$SUDO_UID}" "$OUT"; fi
log "done: $TAR ($(du -h "$TAR" | cut -f1)). For feed/utils/d0-base/Makefile:"
echo "PKG_VERSION:=$(echo "$V" | tr - "~")"
echo "PKG_HASH:=$(sha256sum "$TAR" | cut -d' ' -f1)"
