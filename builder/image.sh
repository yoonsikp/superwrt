#!/usr/bin/env bash
# Disk images (README "Bootable Image") from the ImageBuilder build.sh made, one rootfs for both:
#   <name>-uki-efi.img.gz       p1 UKI, p2 erofs (verified), p3 overlay (f2fs)
#   <name>-uki-ram-efi.img.gz   p1 UKI with the erofs in RAM (verified), p2 overlay (ZFS pool)
# Usage: ./builder/image.sh [-p pkgs] [-f firstboot] [-F dir]... [-n name] [-o work] [-a archive]
#                   [-r rootfs MB] [-k keydir] [-s splash.bmp] [-d overlay MB] [-L disk|ram|both] [-x] <openwrt-dir>
# Every run makes new partition GUIDs and a new overlay UUID (README "IDs per build")
set -euo pipefail
HERE=$(cd "$(dirname "$0")/.." && pwd)
PKG_FILE=$HERE/packages.txt FIRSTBOOT= FILES_DIRS=() NAME=default WORK= ARCHIVE= ARCHIVE_GIVEN=
ROOTFS_MB=192 KEYDIR= SPLASH= P3_MB=128 REEXTRACT=0 LAYOUTS=both

die() { echo "error: $*" >&2; exit 1; }
log() { echo "==> $*"; }
abspath() { echo "$(cd "$(dirname "$1")" && pwd)/$(basename "$1")"; }
newid() { cat /proc/sys/kernel/random/uuid 2>/dev/null || uuidgen | tr A-Z a-z; }

while getopts "p:f:F:n:o:a:r:k:s:d:L:xh" opt; do
	case $opt in
		p) PKG_FILE=$OPTARG ;;  f) FIRSTBOOT=$OPTARG ;;  F) FILES_DIRS+=("$OPTARG") ;;
		n) NAME=$OPTARG ;;      o) WORK=$OPTARG ;;       a) ARCHIVE=$OPTARG ARCHIVE_GIVEN=1 ;;
		r) ROOTFS_MB=$OPTARG ;;  k) KEYDIR=$OPTARG ;;
		s) SPLASH=$(abspath "$OPTARG") ;;  d) P3_MB=$OPTARG ;;  x) REEXTRACT=1 ;;  L) LAYOUTS=$OPTARG ;;
		*) sed -n '2,7s/^# //p' "$0"; exit 1 ;;
	esac
done
shift $((OPTIND - 1))
[[ $# -eq 1 && -d $1 ]] || die "usage: ./builder/image.sh [options] <openwrt-dir> (-h)"
TREE=$1 WORK=${WORK:-$1/ib-work}   # the work dir lives in the OpenWrt tree, so this repo is only read

[[ $NAME =~ ^[A-Za-z0-9._-]+$ ]] || die "-n: letters, digits, . _ - only"
[[ $ROOTFS_MB =~ ^[0-9]+$ ]] || die "-r: size in MB"
[[ $P3_MB =~ ^[0-9]+$ && $P3_MB -ge 64 && $P3_MB -le 128 ]] || die "-d: size in MB, 64 to 128"
[[ $LAYOUTS = disk || $LAYOUTS = ram || $LAYOUTS = both ]] || die "-L: disk, ram or both"
[[ -f $PKG_FILE ]] || die "package list not found: $PKG_FILE"
[[ -z $FIRSTBOOT || -f $FIRSTBOOT ]] || die "first-boot script not found: $FIRSTBOOT"
[[ -z $KEYDIR || ( -f $KEYDIR/db.key && -f $KEYDIR/db.crt ) ]] || die "-k: $KEYDIR/db.key and db.crt not found"
[[ -z $SPLASH || -f $SPLASH ]] || die "-s: $SPLASH not found"
for d in ${FILES_DIRS[@]+"${FILES_DIRS[@]}"}; do [[ -d $d ]] || die "files dir not found: $d"; done

# 1. The ImageBuilder: the newest archive, extracted again when it's newer than the copy (a rebuild)
ARCHIVE=${ARCHIVE:-$(ls -t "$TREE"/bin/targets/*/*/openwrt-imagebuilder-*.tar.* 2>/dev/null | head -n1)}
[[ -f $ARCHIVE ]] || die "no ImageBuilder archive in $TREE/bin/targets: run build.sh first"
mkdir -p "$WORK"; WORK=$(cd "$WORK" && pwd)
EXTRACT=$WORK/ib/$(basename "${ARCHIVE%.tar.*}")
if [[ $REEXTRACT = 1 || ! -f $EXTRACT/.extracted || $ARCHIVE -nt $EXTRACT/.extracted ]]; then
	log "extracting $ARCHIVE"
	rm -rf "$EXTRACT"; mkdir -p "$EXTRACT"
	tar -xf "$ARCHIVE" -C "$EXTRACT"   # .tar.zst needs zstd installed
	touch "$EXTRACT/.extracted"
fi
IB=$(find "$EXTRACT" -mindepth 1 -maxdepth 1 -type d | head -n1)
[[ -f $IB/Makefile ]] || die "no ImageBuilder in $EXTRACT"
mkdir -p "$IB/tmp"

# 2. Local packages: there is no online kmods repository for our kernel, nor for the custom feed,
#    so this build's kmods and feed packages go into the ImageBuilder's local repository
if [[ -z $ARCHIVE_GIVEN ]]; then   # with -a the archive may not come from <openwrt-dir>
	find "$TREE/bin" -type f \( -name 'kmod-*.apk' -o -path '*/packages/*/custom/*.apk' \) -exec cp -p {} "$IB/packages/" \;
	ls "$IB"/packages/kmod-*.apk >/dev/null 2>&1 || die "no kmod-*.apk under $TREE/bin: did build.sh finish?"
fi
[[ ! -f $IB/repositories ]] || sed -i.bak '/\/custom\/packages.adb/d' "$IB/repositories"   # it has no online repository

# 3. Packages: the list without comments, plus what the disk layouts need (README "Disk Layout"):
#    extroot and f2fs for p3, FAT for p1, sfdisk, efibootmgr and efivarfs for sysupgrade; the
#    RAM layout's /init: losetup and dmsetup (lvm2), its overlay: zfs, blkid, tpm2-tools
PACKAGES="$(sed 's/#.*//' "$PKG_FILE" | xargs) block-mount kmod-fs-f2fs kmod-fs-vfat sfdisk efibootmgr kmod-fs-efivarfs"
[[ $LAYOUTS = disk ]] || PACKAGES="$PACKAGES losetup lvm2 zfs blkid tpm2-tools"

# 4. Files: the -F dirs in order, then this build's IDs and fstab, and the first-boot script
STAGE=$WORK/files/$NAME IDS=$WORK/ids-$NAME.sh
rm -rf "$STAGE"; mkdir -p "$STAGE/etc/config"
for d in ${FILES_DIRS[@]+"${FILES_DIRS[@]}"}; do cp -R "$d"/. "$STAGE"/; done
rm -f "$STAGE/README.md"   # the -F dirs' notes stay out of the image
printf 'SW_%s=%s\n' KERNEL_GUID "$(newid)" ROOTFS_GUID "$(newid)" DATA_GUID "$(newid)" DATA_FSUUID "$(newid)" > "$IDS"
. "$IDS"
cat > "$STAGE/etc/config/fstab" <<EOF
config global
	option anon_swap '0'
	option anon_mount '0'
	option auto_swap '1'
	option auto_mount '1'
	option delay_root '5'
	option check_fs '0'

# The overlay: this build's p3, mounted by extroot in preinit (78_overlay_device pins the device)
config mount
	option target '/overlay'
	option uuid '$SW_DATA_FSUUID'
	option enabled '1'
EOF
if [[ -n $FIRSTBOOT ]]; then
	fb=$(basename "${FIRSTBOOT%.sh}"); [[ $fb =~ ^[0-9] ]] || fb=99-$fb
	install -D -m 755 "$FIRSTBOOT" "$STAGE/etc/uci-defaults/$fb"
fi

# 5. Build. EROFSCOMP: lz4hc, fast to read (OpenWrt would pick lzma, as slow as xz)
OUT=$WORK/images/$NAME
rm -rf "$OUT"; mkdir -p "$OUT"
make -C "$IB" image PROFILE=generic PACKAGES="$PACKAGES" BIN_DIR="$OUT" FILES="$STAGE" \
	EROFSCOMP=lz4hc,12 ROOTFS_PARTSIZE="$ROOTFS_MB" $([[ $NAME = default ]] || echo "EXTRA_IMAGE_NAME=$NAME")

# 6. The disks (mkdisk.sh), each with its own partition GUIDs:
#    disk: p1 the UKI (64 MiB), p2 the erofs with its hash tree (-r), p3 the overlay (-d)
#    ram:  p1 the UKI with the erofs in its initramfs (-r + 64 MiB: kernel and room to grow),
#          p2 the overlay's ZFS pool (-d): the same total size as the disk layout
kernel=$(ls "$OUT"/*-kernel.bin | head -n1)
rootfs=$(ls "$OUT"/*-erofs-rootfs.img* | head -n1)
base=${rootfs%-erofs-rootfs.img*}
if [[ $LAYOUTS != ram ]]; then
	"$HERE/builder/mkdisk.sh" -K "$kernel" -R "$rootfs" -i "$IDS" -o "$base-uki-efi.img.gz" -d "$P3_MB" \
		${KEYDIR:+-s "$KEYDIR"} ${SPLASH:+-l "$SPLASH"}
	log "install / sysupgrade: $base-uki-efi.img.gz"
fi
if [[ $LAYOUTS != disk ]]; then
	# /init's programs come from the image itself (fsck.erofs from erofs-utils)
	ROOTDIR=$WORK/root-$NAME
	rm -rf "$ROOTDIR"
	case $rootfs in *.gz) gzip -dc "$rootfs" > "$WORK/erofs-$NAME.img" ;; *) cp "$rootfs" "$WORK/erofs-$NAME.img" ;; esac
	fsck.erofs --extract="$ROOTDIR" "$WORK/erofs-$NAME.img" >/dev/null || die "fsck.erofs --extract failed (erofs-utils)"
	rm -f "$WORK/erofs-$NAME.img"
	IDS_RAM=$WORK/ids-$NAME-ram.sh
	printf 'SW_%s=%s\n' KERNEL_GUID "$(newid)" ROOTFS_GUID "$(newid)" DATA_GUID "$(newid)" DATA_FSUUID "$(newid)" > "$IDS_RAM"
	"$HERE/builder/mkdisk.sh" -L ram -B "$ROOTDIR" -e $((ROOTFS_MB + 64)) -K "$kernel" -R "$rootfs" -i "$IDS_RAM" \
		-o "$base-uki-ram-efi.img.gz" -d "$P3_MB" ${KEYDIR:+-s "$KEYDIR"} ${SPLASH:+-l "$SPLASH"}
	rm -rf "$ROOTDIR"
	log "install / sysupgrade (RAM layout): $base-uki-ram-efi.img.gz"
fi
