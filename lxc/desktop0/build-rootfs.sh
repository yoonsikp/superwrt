#!/bin/sh
# Build the root filesystem of desktop0, the trusted compositor container:
# Alpine Linux (x86_64) with sway, seatd, foot, Mesa (without LLVM) and secctx.
#
#   lxc/desktop0/build-rootfs.sh OUTDIR
#
# Result: OUTDIR/usr/share/lxc-system/desktop0/rootfs/, an overlay for image.sh:
#   image.sh -F files-boot -F files-desktop -F OUTDIR ... ~/openwrt
# The container runs it read-only from /rom/usr/share/lxc-system/desktop0/rootfs.
#
# Runs as a normal user: it re-runs itself in a user namespace (unshare from
# util-linux 2.38+), where that user is root and the user's /etc/subuid and
# /etc/subgid ranges are the other IDs (apk sets owners such as group shadow),
# for apk's chroot and its mounts. Needs newuidmap/newgidmap (Debian: uidmap).
# The output is that user's in the end: OpenWrt's erofs makes every file
# root's anyway (--all-root), only the permission bits count. Needs an x86_64 build host,
# or qemu-user with binfmt for x86_64 on other hosts (e.g. aarch64:
# apt install qemu-user-static binfmt-support).
#
# Environment:
#   ALPINE=3.23      Alpine release (sway >= 1.11 is needed: 3.23 or newer)
#   MIRROR=...       Alpine mirror (default dl-cdn.alpinelinux.org)
#   EXTRA_CA=FILE    extra CA certificates trusted during the build only
#                    (e.g. a TLS-inspecting proxy); not left in the image
#   SWAY_SOURCE=FILE sway source archive to use instead of downloading it
#                    (then also SWAY_SHA512=its checksum)
#   MESA_LLVM=1      keep Alpine's Mesa with LLVM instead of rebuilding it (the
#                    rebuild takes up to an hour): for quick tests; a bigger
#                    desktop0, so image.sh may need a bigger -r
set -eu

ALPINE=${ALPINE:-3.23}
MIRROR=${MIRROR:-https://dl-cdn.alpinelinux.org/alpine}
EXTRA_CA=${EXTRA_CA:-}
MESA_LLVM=${MESA_LLVM:-}
ARCH=x86_64
# bash: udev-seat.sh is a bash script (Alpine only has busybox sh)
# font-jetbrains-mono-vf: the Ctrl+Alt+0 login terminal's font (login-shell)
# capitaine-cursors: a cursor theme (1.9 MB; sizes 24/30/36/48, so sharp at
# fractional output scales); without one, wlroots' built-in cursor (one tiny size)
PACKAGES="sway seatd foot mesa-dri-gallium libinput font-dejavu font-jetbrains-mono-vf capitaine-cursors socat tini bash"
BUILD_DEPS="build-base wayland-dev wayland-protocols pkgconf"
# sway is rebuilt with sway-sandboxed-placement.patch,
# sway-bind-passthrough.patch and sway-title-overlay.patch (see there).
# Same source and checksum as Alpine's package (aports community/sway,
# 3.23); the build stops if Alpine's sway is another version (patches not
# checked).
SWAY_VERSION=1.11
SWAY_URL=https://github.com/swaywm/sway/archive/$SWAY_VERSION/sway-$SWAY_VERSION.tar.gz
SWAY_SHA512=${SWAY_SHA512:-7366b494308b8773e6051a67286e7abe422bb390f58def8df143d6334b949ef4c5df7e8086332053ff57ec65518f5b04f11a2c31bb57a31dd234eda82457aed5}
SWAY_SOURCE=${SWAY_SOURCE:-}
# Alpine's makedepends for sway (aports), plus the compiler (abuild adds
# build-base itself) and patch
SWAY_BUILD_DEPS="basu-dev cairo-dev eudev-dev gdk-pixbuf-dev json-c-dev libcap-utils libevdev-dev libinput-dev libxkbcommon-dev linux-pam-dev meson ninja pango-dev pcre2-dev wayland-dev wayland-protocols wlroots-dev build-base pkgconf patch"
# Mesa is rebuilt without LLVM (see 4c). Same source and checksum as Alpine's
# package (aports main/mesa, 3.23); LLVM and clang are only for build tools
MESA_VERSION=25.2.7
MESA_URL=https://mesa.freedesktop.org/archive/mesa-$MESA_VERSION.tar.xz
MESA_SHA512=87dd815e0d11d6ec0eb969ee93d3f376103bb899d90599e0b7902394e41c58139384df79f89633e132ca969348d3320f55308a74651d409b454d51f1bcda27bc
MESA_BUILD_DEPS="build-base bison flex meson python3 py3-mako py3-packaging py3-ply py3-yaml py3-cparser libdrm-dev elfutils-dev eudev-dev expat-dev libx11-dev libxext-dev libxfixes-dev libxrandr-dev libxxf86vm-dev libxdamage-dev libxshmfence-dev libxcb-dev wayland-dev wayland-protocols xorgproto zlib-dev zstd-dev libxml2-dev glslang-dev cbindgen llvm21-dev clang21-dev libclc-dev spirv-llvm-translator-dev spirv-tools-dev"

HERE=$(cd "$(dirname "$0")" && pwd)
die() { echo "error: $*" >&2; exit 1; }
log() { echo "==> $*"; }

[ $# -eq 1 ] || die "usage: $0 OUTDIR"
# Not root: again, as root of a new user namespace (this user as root, its
# subordinate ranges as the other IDs) with its own mounts and processes; they
# all go when it ends
if [ "$(id -u)" != 0 ]; then
	command -v unshare >/dev/null || die "unshare (util-linux) not found"
	command -v newuidmap >/dev/null || die "newuidmap not found (Debian: apt install uidmap)"
	grep -q "^$(id -un):" /etc/subuid && grep -q "^$(id -un):" /etc/subgid ||
		die "no range for $(id -un) in /etc/subuid and /etc/subgid (e.g. $(id -un):100000:65536)"
	BUILD_USERNS=1 exec unshare --map-root-user --map-auto --mount --pid --fork --kill-child -- "$0" "$@"
fi
OUT=$(mkdir -p "$1" && cd "$1" && pwd)
ROOT=$OUT/usr/share/lxc-system/desktop0/rootfs
[ ! -e "$ROOT" ] || die "$ROOT exists; remove it first"

if [ "$(uname -m)" != "$ARCH" ] && [ ! -e /proc/sys/fs/binfmt_misc/qemu-x86_64 ]; then
	die "not an x86_64 host and no qemu-x86_64 binfmt handler (install qemu-user-static)"
fi
for t in tar sha256sum chroot; do command -v $t >/dev/null || die "$t not found"; done
if command -v curl >/dev/null; then fetch() { curl -fsSL -o "$2" "$1"; }
elif command -v wget >/dev/null; then fetch() { wget -q -O "$2" "$1"; }
else die "need curl or wget"; fi

WORK=$(mktemp -d)
cleanup() {
	for m in tmp dev proc; do
		if mountpoint -q "$ROOT/$m" 2>/dev/null; then
			# in the user namespace /dev's submounts are locked to it: a lazy
			# umount of the top takes the whole tree
			umount -R "$ROOT/$m" 2>/dev/null || umount -l "$ROOT/$m"
		fi
	done
	rm -rf "$WORK"
}
trap cleanup EXIT INT TERM

# 1. Alpine minirootfs, checked against the release's published checksum
log "Alpine $ALPINE $ARCH minirootfs"
REL=$MIRROR/v$ALPINE/releases/$ARCH
fetch "$REL/latest-releases.yaml" "$WORK/releases.yaml"
set -- $(awk '
	/flavor:/ { f = $2 }
	f == "alpine-minirootfs" && /file:/ { file = $2 }
	f == "alpine-minirootfs" && /sha256:/ { print file, $2; exit }' "$WORK/releases.yaml")
[ $# -eq 2 ] || die "no minirootfs in $REL/latest-releases.yaml"
# The name comes from the mirror and becomes a path here (as root): only a
# plain minirootfs file name, no "/" or ".."
case $1 in
	alpine-minirootfs-[0-9]*-$ARCH.tar.gz) ;;
	*) die "unexpected minirootfs name from the mirror: $1" ;;
esac
case $1 in */*|*..*) die "unexpected minirootfs name from the mirror: $1" ;; esac
fetch "$REL/$1" "$WORK/$1"
echo "$2  $WORK/$1" | sha256sum -c - >/dev/null || die "checksum mismatch for $1"
mkdir -p "$ROOT"
tar -xzf "$WORK/$1" -C "$ROOT"
log "extracted $1"

# 2. chroot environment (network and CAs only for the build)
cp /etc/resolv.conf "$ROOT/etc/resolv.conf"
CA_FILES="etc/ssl/certs/ca-certificates.crt etc/apk/ca.pem"
if [ -n "$EXTRA_CA" ]; then
	for f in $CA_FILES; do
		[ -f "$ROOT/$f" ] && cp -p "$ROOT/$f" "$WORK/$(echo "$f" | tr / _)"
		cat "$EXTRA_CA" >> "$ROOT/$f"
	done
fi
mount -t proc proc "$ROOT/proc"
mount --rbind /dev "$ROOT/dev"
# On systemd hosts mounts are shared: without this, unmounting the chroot's
# dev/pts later would propagate to the host's own /dev/pts.
mount --make-rslave "$ROOT/dev"
mount -t tmpfs tmpfs "$ROOT/tmp"
run() { chroot "$ROOT" /bin/sh -c "$*"; }

# 3. Packages
log "installing: $PACKAGES"
run "apk update -q && apk add -q --no-cache $PACKAGES"
run 'sway --version'

# 4. secctx and sec_pulse (built here, build tools removed again)
log "building secctx and sec_pulse"
mkdir -p "$ROOT/tmp/secctx"
cp "$HERE/secctx.c" "$HERE/sec_pulse.c" "$HERE/Makefile" "$ROOT/tmp/secctx/"
run "apk add -q --no-cache --virtual .secctx-build $BUILD_DEPS &&
	make -s -C /tmp/secctx install PREFIX=/usr/local &&
	apk del -q .secctx-build"

# 4b. sway, rebuilt with the patch for sandboxed (tagged) clients: they
# can't move their windows to other workspaces (fullscreen only where they
# are) or put popups outside their window (sway-sandboxed-placement.patch);
# bindsym --passthrough, so the desktop label's Ctrl+Alt bindings don't
# keep the key from the desktops (sway-bind-passthrough.patch); and the
# title_overlay command, the desktop label itself: the window's title bar
# over it, in the same frame as the switch (sway-title-overlay.patch).
# Installed over Alpine's binary; build tools removed again.
log "building sway $SWAY_VERSION with sway-sandboxed-placement.patch, sway-bind-passthrough.patch and sway-title-overlay.patch"
installed=$(run "apk info -e sway >/dev/null && apk list -I sway 2>/dev/null" | sed -n 's/^sway-\([0-9.]*\)-r.*/\1/p')
[ "$installed" = "$SWAY_VERSION" ] ||
	die "Alpine's sway is '$installed', the patch is for $SWAY_VERSION: check and update it"
if [ -n "$SWAY_SOURCE" ]; then cp "$SWAY_SOURCE" "$WORK/sway.tar.gz"
else fetch "$SWAY_URL" "$WORK/sway.tar.gz"; fi
echo "$SWAY_SHA512  $WORK/sway.tar.gz" | sha512sum -c - >/dev/null || die "checksum mismatch for the sway source"
mkdir -p "$ROOT/tmp/sway"
tar -xzf "$WORK/sway.tar.gz" -C "$ROOT/tmp/sway" --strip-components=1
cp "$HERE/sway-sandboxed-placement.patch" "$HERE/sway-bind-passthrough.patch" \
	"$HERE/sway-title-overlay.patch" "$ROOT/tmp/sway/"
# Like Alpine's build: /usr, /etc, sd-bus via basu; only the sway binary is
# replaced (swaybar, swaynag stay Alpine's). No file capability (Alpine's
# cap_sys_nice): sway runs at normal priority (see desktop0's config).
run "apk add -q --no-cache --virtual .sway-build $SWAY_BUILD_DEPS &&
	cd /tmp/sway && patch -s -p1 < sway-sandboxed-placement.patch &&
	patch -s -p1 < sway-bind-passthrough.patch &&
	patch -s -p1 < sway-title-overlay.patch &&
	{ meson setup build --prefix=/usr --sysconfdir=/etc -Dbuildtype=release \
		-Db_lto=false -Dsd-bus-provider=basu -Dswaybar=false -Dswaynag=false \
		-Dman-pages=disabled -Ddefault-wallpaper=false &&
	  meson compile -C build sway/sway; } >/tmp/sway-build.log 2>&1 ||
	{ tail -30 /tmp/sway-build.log; exit 1; }
	install -m 755 build/sway/sway /usr/bin/sway &&
	cd / && apk del -q .sway-build"
run 'sway --version'

# 4c. Mesa without LLVM: Alpine's links every driver against libLLVM (170 MiB, for
# llvmpipe and old GPUs); this one has radeonsi, iris, crocus and softpipe only.
# Stage 1 builds mesa_clc and vtn_bindgen2 (iris's internal shaders) with LLVM,
# stage 2 Mesa with those; its libraries replace Alpine's, libLLVM is deleted.
if [ "$MESA_LLVM" = 1 ]; then
	log "keeping Alpine's Mesa, with LLVM (MESA_LLVM=1)"
else
	log "building Mesa $MESA_VERSION without LLVM"
	installed=$(run "apk list -I mesa 2>/dev/null" | sed -n 's/^mesa-\([0-9.]*\)-r.*/\1/p')
	[ "$installed" = "$MESA_VERSION" ] ||
		die "Alpine's Mesa is '$installed', this build is for $MESA_VERSION: check and update it"
	fetch "$MESA_URL" "$WORK/mesa.tar.xz"
	echo "$MESA_SHA512  $WORK/mesa.tar.xz" | sha512sum -c - >/dev/null || die "checksum mismatch for the Mesa source"
	mkdir -p "$ROOT/tmp/mesa"
	tar -xJf "$WORK/mesa.tar.xz" -C "$ROOT/tmp/mesa" --strip-components=1
	run "apk add -q --no-cache --virtual .mesa-build $MESA_BUILD_DEPS &&
		cd /tmp/mesa && {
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
		} >/tmp/mesa-build.log 2>&1 || { tail -30 /tmp/mesa-build.log; exit 1; }
		rm -rf dest/usr/include dest/usr/lib/pkgconfig /usr/lib/dri/*_dri.so /usr/local/bin/mesa_clc /usr/local/bin/vtn_bindgen2 &&
		cp -a dest/usr/. /usr/ && cd / && apk del -q .mesa-build &&
		! ldd /usr/lib/libgallium-$MESA_VERSION.so | grep -q libLLVM && rm -f /usr/lib/libLLVM*" ||
		die "the Mesa build failed, or its libgallium still needs libLLVM"
fi

# 5. User, groups, container files
log "user and files"
# display: uid/gid 65000, not 1000. In privileged containers uids aren't
# mapped, so a desktop's first user (usually 1000) would otherwise be the
# same kernel user as desktop0's compositor (and own its slot folder).
# 65000-65533 are reserved on Debian and unused by Alpine and OpenWrt.
# Must match user= in files-desktop/etc/init.d/login_sock.
# audio: uid/gid 65001, runs sec_pulse (display-init); Alpine's own audio
# group (gid 18, for sound devices) goes, desktop0 has none. Must match the
# group of the host's /run/pulse-share (files-desktop/etc/init.d/pulseaudio).
run 'getent group seat >/dev/null || addgroup -S seat
	addgroup -g 65000 display
	adduser -D -u 65000 -G display -s /sbin/nologin display
	for g in seat video input; do addgroup display $g; done
	delgroup audio 2>/dev/null
	addgroup -g 65001 audio
	adduser -D -u 65001 -G audio -s /sbin/nologin audio'
cp -R "$HERE/rootfs/." "$ROOT/"
cp "$HERE/udev-seat.sh" "$ROOT/usr/local/bin/udev-seat.sh"
chmod 755 "$ROOT/usr/local/bin/"* "$ROOT/usr/local/sbin/"*
chmod 644 "$ROOT/etc/sway/config" "$ROOT/etc/sway/local.conf"

# 6. Clean up build-only state, record what's inside
if [ -n "$EXTRA_CA" ]; then
	for f in $CA_FILES; do
		saved=$WORK/$(echo "$f" | tr / _)
		if [ -f "$saved" ]; then cp -p "$saved" "$ROOT/$f"; else rm -f "$ROOT/$f"; fi
	done
fi
rm -f "$ROOT/etc/resolv.conf"
rm -rf "$ROOT/var/cache/apk/"* "$ROOT/root/.ash_history"
{
	echo "# desktop0 root filesystem, built $(date -u +%Y-%m-%dT%H:%M:%SZ)"
	echo "# Alpine $(cat "$ROOT/etc/alpine-release") $ARCH, $(run 'sway --version')"
	echo "# sway rebuilt from $SWAY_VERSION source with sway-sandboxed-placement.patch, sway-bind-passthrough.patch, sway-title-overlay.patch"
	if [ "$MESA_LLVM" = 1 ]; then echo "# Mesa: Alpine's, with LLVM (MESA_LLVM=1)"
	else echo "# Mesa rebuilt from $MESA_VERSION source without LLVM (radeonsi, iris, crocus, softpipe)"; fi
	awk '/^P:/ { p = substr($0, 3) } /^V:/ { print p "-" substr($0, 3) }' \
		"$ROOT/lib/apk/db/installed" | sort
} > "$ROOT/etc/desktop0.packages"
cleanup
trap - EXIT INT TERM

# Give the output to the user who ran this, so image.sh (as that user) can read
# all of it, including root-only files like /etc/shadow: in the user
# namespace, root is that user; with sudo, SUDO_UID
if [ "${BUILD_USERNS:-}" = 1 ]; then
	chown -R 0:0 "$OUT"
	log "output owned by the user who ran this (for image.sh)"
elif [ -n "${SUDO_UID:-}" ]; then
	chown -R "$SUDO_UID:${SUDO_GID:-$SUDO_UID}" "$OUT"
	log "output owned by uid $SUDO_UID (for image.sh)"
fi

log "done: $ROOT ($(du -sh "$ROOT" | cut -f1))"
echo "    image.sh -F <repo>/files-boot -F <repo>/files-desktop -F $OUT ... <openwrt-dir>"
