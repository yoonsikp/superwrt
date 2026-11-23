#!/usr/bin/env bash
# Build firmware images with the ImageBuilder produced by build.sh.
#
# Usage: ./image.sh [options] <openwrt-dir>
#   -p FILE    package list (default: packages.txt next to this script)
#   -f FILE    first-boot script, installed as /etc/uci-defaults/99-<name>
#   -F DIR     extra files to put in the image (overlay, like OpenWrt FILES=);
#              repeatable, applied in order (later ones win)
#   -n NAME    variant name: outputs go to <out>/images/NAME and image file
#              names get NAME added (default: default)
#   -o DIR     work dir (default: <openwrt-dir>/ib-work)
#   -a FILE    ImageBuilder archive (default: newest in <openwrt-dir>/bin/targets)
#   -P NAME    profile (default: generic)
#   -r MB      rootfs partition size in MB (default: ImageBuilder's)
#   -x         re-extract the ImageBuilder (done automatically when the
#              archive is newer than the extracted copy, e.g. after a rebuild)
#
# Examples:
#   ./image.sh ./openwrt
#   ./image.sh -n lab -f firstboot/lab.sh ./openwrt
#   ./image.sh -n kiosk -p kiosk-packages.txt -f firstboot/kiosk.sh -r 1024 ./openwrt
#   ./image.sh -F files -F ~/desktop0-out -r 1024 ./openwrt   # with desktop0
#
# Run it on the same kind of host that ran build.sh: the ImageBuilder carries
# that host's tools (a macOS-built ImageBuilder runs on macOS, and so on).
set -euo pipefail

HERE=$(cd "$(dirname "$0")" && pwd)
PKG_FILE=$HERE/packages.txt
FIRSTBOOT=""
FILES_DIRS=()
NAME=default
WORK=""
ARCHIVE=""
PROFILE=generic
ROOTFS_MB=""
REEXTRACT=0

die() { echo "error: $*" >&2; exit 1; }
log() { echo "==> $*"; }
usage() { sed -n '2,24s/^# \{0,1\}//p' "$0"; exit "${1:-0}"; }
abspath() { (cd "$(dirname "$1")" && echo "$(pwd)/$(basename "$1")"); }

while getopts "p:f:F:n:o:a:P:r:xh" opt; do
	case $opt in
		p) PKG_FILE=$OPTARG ;;
		f) FIRSTBOOT=$OPTARG ;;
		F) FILES_DIRS+=("$OPTARG") ;;
		n) NAME=$OPTARG ;;
		o) WORK=$OPTARG ;;
		a) ARCHIVE=$OPTARG; ARCHIVE_GIVEN=1 ;;
		P) PROFILE=$OPTARG ;;
		r) ROOTFS_MB=$OPTARG ;;
		x) REEXTRACT=1 ;;
		h) usage 0 ;;
		*) usage 1 ;;
	esac
done
shift $((OPTIND - 1))
[[ $# -eq 1 ]] || usage 1
TREE=$1
[[ -d $TREE ]] || die "openwrt dir not found: $TREE"
# Work dir inside the OpenWrt tree by default, so a shared checkout of this
# repo only ever gets read; keep it out of that tree's "git status".
if [[ -z $WORK ]]; then
	WORK=$TREE/ib-work
	ex=$TREE/.git/info/exclude
	[[ -d $TREE/.git ]] && ! grep -qx '/ib-work/' "$ex" 2>/dev/null && echo '/ib-work/' >> "$ex"
fi

[[ $NAME =~ ^[A-Za-z0-9._-]+$ ]] || die "-n: use letters, digits, . _ - only"
[[ -z $ROOTFS_MB || $ROOTFS_MB =~ ^[0-9]+$ ]] || die "-r: size in MB, e.g. 1024"
[[ -f $PKG_FILE ]] || die "package list not found: $PKG_FILE"
[[ -z $FIRSTBOOT || -f $FIRSTBOOT ]] || die "first-boot script not found: $FIRSTBOOT"
for d in ${FILES_DIRS[@]+"${FILES_DIRS[@]}"}; do [[ -d $d ]] || die "files dir not found: $d"; done

# 1. Find the ImageBuilder archive
if [[ -z $ARCHIVE ]]; then
	[[ -d $TREE/bin/targets ]] || die "$TREE/bin/targets not found; run build.sh first"
	# newest first; ls -t works on Linux and macOS (find -printf is GNU-only)
	ARCHIVE=$(ls -t "$TREE"/bin/targets/*/*/openwrt-imagebuilder-*.tar.* 2>/dev/null | head -n1 || true)
	[[ -n $ARCHIVE ]] || die "no ImageBuilder archive in $TREE/bin/targets (is CONFIG_IB=y?)"
fi
[[ -f $ARCHIVE ]] || die "archive not found: $ARCHIVE"
# With -a the archive may not come from <openwrt-dir>, so don't copy its kmods
ARCHIVE_GIVEN=${ARCHIVE_GIVEN:-}
ARCHIVE=$(abspath "$ARCHIVE")
log "archive : $ARCHIVE"

# 2. Extract once per archive, into its own directory
mkdir -p "$WORK"
WORK=$(cd "$WORK" && pwd)
base=$(basename "$ARCHIVE")
base=${base%.tar.*}
EXTRACT=$WORK/ib/$base
# Rebuilding the same release gives the same file name, so compare times:
# a stale copy would carry the old kernel/base-files/libc, which don't match
# the freshly built kmods.
if [[ $REEXTRACT -eq 1 || ! -f $EXTRACT/.extracted || $ARCHIVE -nt $EXTRACT/.extracted ]]; then
	rm -rf "$EXTRACT"
	mkdir -p "$EXTRACT"
	log "extracting to $EXTRACT"
	case $ARCHIVE in
		*.tar.zst)
			if command -v zstd >/dev/null; then
				zstd -dc "$ARCHIVE" | tar -xf - -C "$EXTRACT"
			elif tar --version 2>/dev/null | grep -q bsdtar; then
				tar -xf "$ARCHIVE" -C "$EXTRACT"   # bsdtar (macOS) reads zstd itself
			else
				rm -rf "$EXTRACT"
				die "zstd not found; install it (apt install zstd / brew install zstd)"
			fi ;;
		*.tar.xz|*.tar.gz|*.tgz) tar -xf "$ARCHIVE" -C "$EXTRACT" ;;
		*) die "unsupported archive format: $ARCHIVE" ;;
	esac
	touch "$EXTRACT/.extracted"
else
	log "reusing extracted ImageBuilder (-x to re-extract)"
fi
# The archive holds a single top-level directory
IB_DIR=$(find "$EXTRACT" -mindepth 1 -maxdepth 1 -type d | head -n1)
[[ -f $IB_DIR/Makefile ]] || die "no ImageBuilder found in $EXTRACT"
mkdir -p "$IB_DIR/tmp"   # silences make's "TMPDIR ... No such file" warnings

# 3. Local packages. A non-standalone 25.12 ImageBuilder only embeds
#    base-files/libc/kernel and expects kmods from the official
#    kmods/<vermagic>/ repository, which does not exist for a custom kernel.
#    So put this build's kmods and the local feed's packages into the
#    ImageBuilder's local repository (packages/); it indexes and signs them.
if [[ -z $ARCHIVE_GIVEN ]]; then
	n=0
	while IFS= read -r -d '' apk; do
		cp -p "$apk" "$IB_DIR/packages/"
		n=$((n + 1))
	done < <(find "$TREE/bin" \( -name 'kmod-*.apk' -o -path '*/packages/*/custom/*.apk' \) -type f -print0)
	[[ $n -gt 0 ]] || die "no kmod-*.apk under $TREE/bin; did build.sh finish?"
	log "local packages: $n from $TREE/bin (kmods + custom feed)"
fi
# The local feed has no online repository; drop its line
if grep -q '/custom/packages.adb' "$IB_DIR/repositories" 2>/dev/null; then
	grep -v '/custom/packages.adb' "$IB_DIR/repositories" > "$IB_DIR/repositories.new"
	mv "$IB_DIR/repositories.new" "$IB_DIR/repositories"
	log "removed online 'custom' feed from repositories"
fi

# 4. Package list: drop comments and blank lines
PACKAGES=$(sed -e 's/#.*//' "$PKG_FILE" | tr -s ' \t\r\n' '   ' | sed -e 's/^ *//;s/ *$//')
log "packages: $(wc -w <<<"$PACKAGES" | tr -d ' ') from $PKG_FILE"

# 5. Files overlay: -F dirs (in order) + first-boot script, staged per variant
STAGE=$WORK/files/$NAME
rm -rf "$STAGE"
mkdir -p "$STAGE"
for d in ${FILES_DIRS[@]+"${FILES_DIRS[@]}"}; do
	cp -R "$d"/. "$STAGE"/
	log "files: $d"
done
if [[ -n $FIRSTBOOT ]]; then
	fb=$(basename "$FIRSTBOOT")
	fb=${fb%.sh}
	[[ $fb =~ ^[0-9] ]] || fb=99-$fb
	mkdir -p "$STAGE/etc/uci-defaults"
	cp "$FIRSTBOOT" "$STAGE/etc/uci-defaults/$fb"
	chmod 0755 "$STAGE/etc/uci-defaults/$fb"
	log "first boot: /etc/uci-defaults/$fb"
fi

# 6. Build
OUT=$WORK/images/$NAME
rm -rf "$OUT"
mkdir -p "$OUT"
args=(PROFILE="$PROFILE" PACKAGES="$PACKAGES" BIN_DIR="$OUT")
[[ $NAME != default ]] && args+=(EXTRA_IMAGE_NAME="$NAME")
[[ -n $(ls -A "$STAGE") ]] && args+=(FILES="$STAGE")
[[ -n $ROOTFS_MB ]] && args+=(ROOTFS_PARTSIZE="$ROOTFS_MB")
log "building variant '$NAME' (profile $PROFILE)"
make -C "$IB_DIR" image "${args[@]}"

log "images in $OUT:"
ls -1 "$OUT"
