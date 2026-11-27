#!/usr/bin/env bash
# Build OpenWrt 25.12.6 images for the MikroTik RouterBOARD 941-2nD (hAP lite)
# with the official ath79/mikrotik ImageBuilder (hap-lite/README.md).
#
# Usage: hap-lite/build.sh [options]
#   -p FILE    package list (default: hap-lite/packages.txt)
#   -F DIR     extra files for the image (like OpenWrt FILES=); repeatable,
#              later ones win
#   -w DIR     work dir: downloads, the ImageBuilder (default: hap-lite/work)
#   -o DIR     output dir (default: <work>/out)
#   -I         skip the initramfs image (only needed for the first install)
#   -h         this help
#
# Environment: REL (default 25.12.6), MIRROR (default
# https://downloads.openwrt.org).
#
# Output (in <out>):
#   openwrt-REL-ath79-mikrotik-mikrotik_routerboard-941-2nd-squashfs-sysupgrade.bin
#       sysupgrade, RouterBOOT 6 (ELF kernel)
#   ...-squashfs-sysupgrade-v7.bin
#       sysupgrade, RouterBOOT 7 (NPK kernel)
#   ...-initramfs-kernel.bin
#       for netbooting the first time (RouterBOOT BOOTP/TFTP)
#
# Kernel and kmods are the official ones (same kernel binary as every other
# ath79/mikrotik device), so packages from the official repositories install
# as usual. Only the device tree and two board scripts are new
# (patches/0001-*.patch, the hAP lite's support from ar71xx / OpenWrt 19.07,
# ported to ath79).
#
# Host: Linux x86-64; bash, curl, tar, zstd, python3, cpp, patch, make,
# sha256sum, and a MIPS cross toolchain (gcc + binutils, big-endian):
#   Debian/Ubuntu: apt install build-essential gawk zstd python3 file unzip wget \
#                   gcc-mips-linux-gnu  (the ImageBuilder's own checks need some)
set -euo pipefail

HERE=$(cd "$(dirname "$0")" && pwd)
REL=${REL:-25.12.6}
MIRROR=${MIRROR:-https://downloads.openwrt.org}
PKG_FILE=$HERE/packages.txt
FILES_DIRS=()
WORK=$HERE/work
OUT=""
INITRAMFS=1

DEVICE=mikrotik_routerboard-941-2nd
DTS=qca9533_mikrotik_routerboard-941-2nd
# The initramfs is made from this device's official one (same SoC, kernel
# and flash layout; only the device tree is swapped)
DONOR=mikrotik_routerboard-mapl-2nd
DONOR_DTS=qca9533_mikrotik_routerboard-mapl-2nd

die() { echo "error: $*" >&2; exit 1; }
log() { echo "==> $*"; }
usage() { sed -n '2,35s/^# \{0,1\}//p' "$0"; exit "${1:-0}"; }

while getopts "p:F:w:o:Ih" opt; do
	case $opt in
		p) PKG_FILE=$OPTARG ;;
		F) FILES_DIRS+=("$OPTARG") ;;
		w) WORK=$OPTARG ;;
		o) OUT=$OPTARG ;;
		I) INITRAMFS=0 ;;
		h) usage 0 ;;
		*) usage 1 ;;
	esac
done
shift $((OPTIND - 1))
[[ $# -eq 0 ]] || usage 1
[[ -f $PKG_FILE ]] || die "package list not found: $PKG_FILE"
for d in ${FILES_DIRS[@]+"${FILES_DIRS[@]}"}; do [[ -d $d ]] || die "files dir not found: $d"; done
for t in curl tar zstd python3 cpp patch make sha256sum; do
	command -v $t >/dev/null || die "$t not found (see the host list in $0 -h)"
done
# MIPS objcopy: the host's own objcopy only knows x86
OBJCOPY=""
for c in mips-linux-gnu-objcopy mips-openwrt-linux-objcopy mips-linux-objcopy; do
	command -v $c >/dev/null && { OBJCOPY=$c; break; }
done
[[ -n $OBJCOPY ]] || die "no MIPS objcopy (apt install binutils-mips-linux-gnu)"
CROSS=${OBJCOPY%objcopy}
[[ $INITRAMFS -eq 0 ]] || command -v ${CROSS}gcc >/dev/null ||
	die "${CROSS}gcc not found, needed for the initramfs (apt install gcc-mips-linux-gnu; or -I to skip it)"

mkdir -p "$WORK"
WORK=$(cd "$WORK" && pwd)
OUT=${OUT:-$WORK/out}
mkdir -p "$OUT"
OUT=$(cd "$OUT" && pwd)

# 1. Downloads, checked against the release's sha256sums
URL=$MIRROR/releases/$REL/targets/ath79/mikrotik
IB_TAR=openwrt-imagebuilder-$REL-ath79-mikrotik.Linux-x86_64.tar.zst
DONOR_IMG=openwrt-$REL-ath79-mikrotik-$DONOR-initramfs-kernel.bin
DL=$WORK/dl/$REL
mkdir -p "$DL"
log "sha256sums from $URL"
curl -fsSL -o "$DL/sha256sums" "$URL/sha256sums"
fetch() {
	local f=$1
	if [[ -f $DL/$f ]] && (cd "$DL" && grep -F " *$f" sha256sums | sha256sum -c --status); then
		return
	fi
	log "downloading $f"
	curl -fL --retry 3 -o "$DL/$f.part" "$URL/$f"
	mv "$DL/$f.part" "$DL/$f"
	(cd "$DL" && grep -F " *$f" sha256sums | sha256sum -c --status) || die "$f: sha256 mismatch"
}
fetch "$IB_TAR"
[[ $INITRAMFS -eq 0 ]] || fetch "$DONOR_IMG"
log "downloads verified (sha256sums)"

# 2. Fresh ImageBuilder every run, then the patch (the same one applies to
#    a full OpenWrt tree: README)
IB=$WORK/imagebuilder
rm -rf "$IB" "$WORK/ib-extract"
mkdir -p "$WORK/ib-extract"
log "extracting the ImageBuilder"
zstd -dc "$DL/$IB_TAR" | tar -xf - -C "$WORK/ib-extract"
mv "$WORK"/ib-extract/openwrt-imagebuilder-* "$IB"
rmdir "$WORK/ib-extract"
for p in "$HERE"/patches/*.patch; do
	log "patch: $(basename "$p")"
	patch -d "$IB" -p1 -s --no-backup-if-mismatch < "$p"
done

KDIR=$(ls -d "$IB"/build_dir/target-*/linux-ath79_mikrotik)
LINUX=$(ls -d "$KDIR"/linux-*/)
LINUX=${LINUX%/}
DTC=$LINUX/scripts/dtc/dtc
[[ -x $DTC && -f $KDIR/vmlinuz ]] || die "unexpected ImageBuilder layout ($KDIR)"

# 3. Device tree, built like OpenWrt's Image/BuildDTB. The dt-bindings
#    headers (include/) are Linux's, which the ImageBuilder doesn't carry.
#    Checked first on the donor: its DTB must come out identical to the
#    official one.
build_dtb() {
	cpp -nostdinc -x assembler-with-cpp \
		-I"$IB/target/linux/ath79/dts" -I"$HERE/include" \
		-undef -D__DTS__ -o "$2.tmp" "$IB/target/linux/ath79/dts/$1.dts"
	"$DTC" -q -O dtb -i"$IB/target/linux/ath79/dts" -o "$2" "$2.tmp"
	rm -f "$2.tmp"
}
build_dtb $DONOR_DTS "$WORK/donor-check.dtb"
cmp -s "$WORK/donor-check.dtb" "$KDIR/image-$DONOR_DTS.dtb" ||
	die "rebuilt $DONOR_DTS.dtb differs from the official one (wrong include/?)"
rm -f "$WORK/donor-check.dtb"
build_dtb $DTS "$KDIR/image-$DTS.dtb"
log "device tree: image-$DTS.dtb ($(wc -c < "$KDIR/image-$DTS.dtb") bytes)"

# 4. Kernel: the official vmlinuz with the DTB in .appended_dtb
#    (common-mikrotik.mk: KERNEL := kernel-bin | append-dtb-elf), checked
#    on the donor the same way
append_dtb_elf() {
	cp "$KDIR/vmlinuz" "$2"
	$OBJCOPY --set-section-flags=.appended_dtb=alloc,contents \
		--update-section .appended_dtb="$1" "$2"
}
append_dtb_elf "$KDIR/image-$DONOR_DTS.dtb" "$WORK/donor-check.bin"
cmp -s "$WORK/donor-check.bin" "$KDIR/$DONOR-kernel.bin" ||
	die "rebuilt $DONOR kernel differs from the official one ($OBJCOPY)"
rm -f "$WORK/donor-check.bin"
append_dtb_elf "$KDIR/image-$DTS.dtb" "$KDIR/$DEVICE-kernel.bin"
log "kernel: $DEVICE-kernel.bin"

# 5. Profile: the ImageBuilder lists its devices in .targetinfo
python3 -I - "$IB/.targetinfo" "$DEVICE" <<'EOF'
import sys
path, dev = sys.argv[1], sys.argv[2]
s = open(path).read()
anchor = "Target-Profile: DEVICE_mikrotik_routerboard-mapl-2nd\n"
assert anchor in s and ("DEVICE_" + dev) not in s
block = (
    "Target-Profile: DEVICE_%s\n"
    "Target-Profile-Name: MikroTik RouterBOARD 941-2nD (hAP lite)\n"
    "Target-Profile-Packages: -yafut\n"
    "Target-Profile-hasImageMetadata: 1\n"
    "Target-Profile-SupportedDevices: mikrotik,routerboard-941-2nd rb-941-2nd\n"
    "\n\n"
    "Target-Profile-Description:\n"
    "Build firmware images for MikroTik RouterBOARD 941-2nD (hAP lite)\n"
    "\n\n\n\n\n\n"
    "@@\n\n" % dev)
open(path, "w").write(s.replace(anchor, block + anchor, 1))
EOF
rm -f "$IB/.profiles.mk"

# 6. Files: the patched board scripts (base-files is prebuilt, so they go
#    in as files), then the -F dirs
STAGE=$WORK/files
rm -rf "$STAGE"
for f in etc/board.d/02_network etc/hotplug.d/firmware/10-ath9k-eeprom; do
	mkdir -p "$STAGE/$(dirname $f)"
	cp -p "$IB/target/linux/ath79/mikrotik/base-files/$f" "$STAGE/$f"
done
for d in ${FILES_DIRS[@]+"${FILES_DIRS[@]}"}; do
	cp -R "$d"/. "$STAGE"/
	log "files: $d"
done

# 7. sysupgrade images
PACKAGES=$(sed -e 's/#.*//' "$PKG_FILE" | tr -s ' \t\r\n' '   ' | sed -e 's/^ *//;s/ *$//')
log "packages: $(wc -w <<<"$PACKAGES" | tr -d ' ') from $PKG_FILE"
BIN=$WORK/bin
rm -rf "$BIN"
mkdir -p "$IB/tmp"
make -C "$IB" image PROFILE="$DEVICE" PACKAGES="$PACKAGES" FILES="$STAGE" BIN_DIR="$BIN"
ls "$BIN"/*"$DEVICE"-squashfs-sysupgrade.bin >/dev/null 2>&1 || die "no sysupgrade image (too big for 16 MiB? see the make output)"
cp -p "$BIN"/*"$DEVICE"* "$OUT"/

# 8. initramfs (first install): the donor's official initramfs is
#    lzma-loader(lzma(vmlinux-initramfs + DTB)) (common-mikrotik.mk:
#    KERNEL_INITRAMFS := kernel-bin | append-dtb | lzma | loader-kernel).
#    Take its payload, swap the DTB, and pack it again the same way.
if [[ $INITRAMFS -eq 1 ]]; then
	IW=$WORK/initramfs
	rm -rf "$IW"
	mkdir -p "$IW"
	$OBJCOPY -O binary -j .text "$DL/$DONOR_IMG" "$IW/donor-loader.bin"
	python3 -I - "$IW/donor-loader.bin" "$KDIR/image-$DONOR_DTS.dtb" \
		"$KDIR/image-$DTS.dtb" "$IW/payload.bin" "$IW/donor-stream.lzma" \
		"$IW/donor-payload.bin" <<'EOF'
import lzma, struct, sys
loader, donor_dtb, dtb, out, stream_out, donor_out = sys.argv[1:7]
b = open(loader, "rb").read()
ddtb = open(donor_dtb, "rb").read()
# The lzma stream (OpenWrt's "lzma e -lc1 -lp2 -pb2": props 0x6d)
for off in range(len(b) - 13):
    if b[off] != 0x6d:
        continue
    dic, size = struct.unpack("<IQ", b[off + 1:off + 13])
    if dic & (dic - 1) or not (1 << 16) <= dic <= (1 << 26) or not (1 << 20) < size < (1 << 26):
        continue
    try:
        d = lzma.LZMADecompressor(lzma.FORMAT_ALONE)
        payload = d.decompress(b[off:])
    except lzma.LZMAError:
        continue
    if len(payload) == size:
        break
else:
    sys.exit("no lzma payload in the donor initramfs")
stream_len = len(b) - off - len(d.unused_data)
open(stream_out, "wb").write(b[off:off + stream_len])
open(donor_out, "wb").write(payload)
if not payload.endswith(ddtb):
    sys.exit("donor payload doesn't end with the donor's DTB")
kernel = payload[:-len(ddtb)]
open(out, "wb").write(kernel + open(dtb, "rb").read())
print("donor payload: %d bytes kernel+initramfs, %d bytes DTB" % (len(kernel), len(ddtb)))
EOF
	LZMA=$IB/staging_dir/host/bin/lzma
	# Our lzma must reproduce the donor's stream from the donor's payload
	"$LZMA" e "$IW/donor-payload.bin" -lc1 -lp2 -pb2 "$IW/donor-re.lzma" >/dev/null 2>&1
	cmp -s "$IW/donor-re.lzma" "$IW/donor-stream.lzma" ||
		die "lzma doesn't reproduce the donor's stream"
	"$LZMA" e "$IW/payload.bin" -lc1 -lp2 -pb2 "$IW/payload.lzma" >/dev/null 2>&1
	# lzma-loader, built from the ImageBuilder's source as OpenWrt does
	# (image/Makefile Build/loader-kernel, lzma-loader/Makefile: loaded at
	# 0x80060000, runs from 0x81800000). -fhonour-copts is OpenWrt's own
	# gcc flag, which a stock cross gcc doesn't know; and OpenWrt's
	# toolchain carries the few MIPS kernel headers the loader uses
	# (asm/asm.h, asm/regdef.h, ...: include/asm, from Linux).
	mkdir -p "$IW/bin"
	cat > "$IW/bin/gcc" <<EOF
#!/bin/sh
for a; do shift; [ "\$a" = -fhonour-copts ] || set -- "\$@" "\$a"; done
exec ${CROSS}gcc -I"$HERE/include" -Wl,--build-id=none "\$@"
EOF
	chmod +x "$IW/bin/gcc"
	cp -R "$IB/target/linux/ath79/image/lzma-loader/src" "$IW/loader"
	make -s -C "$IW/loader" CC="$IW/bin/gcc" LD=${CROSS}ld OBJCOPY=${CROSS}objcopy \
		OBJDUMP=${CROSS}objdump LZMA_TEXT_START=0x81800000 LOADADDR=0x80060000 \
		LOADER_DATA="$IW/payload.lzma" BOARD="$DEVICE" all
	initramfs=$OUT/openwrt-$REL-ath79-mikrotik-$DEVICE-initramfs-kernel.bin
	cp "$IW/loader/loader.elf" "$initramfs"
	log "initramfs: $(basename "$initramfs") ($(wc -c < "$initramfs") bytes)"
fi

(cd "$OUT" && sha256sum *"$DEVICE"*.bin > sha256sums)
log "images in $OUT:"
ls -l "$OUT"
