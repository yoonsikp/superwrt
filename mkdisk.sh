#!/usr/bin/env bash
# Build the superwrt disk image (README "Disk layout") from the ImageBuilder's
# kernel and erofs rootfs. Called by image.sh; runs on the build host.
#
# Usage: ./mkdisk.sh -K KERNEL -R ROOTFS -i IDS -o OUT.img.gz [-s KEYDIR] [-l BMP] [-d MB] [-c CMDLINE]
#   -K FILE    kernel (ImageBuilder's *-kernel.bin, a bzImage with EFI stub)
#   -R FILE    rootfs partition image (*-erofs-rootfs.img[.gz]: erofs, or
#              squashfs, padded to the rootfs partition size; p2 gets this
#              size, and the padding must hold the hash tree, ~1/128 of it)
#   -i FILE    the build's IDs (image.sh makes new ones every run):
#              SW_KERNEL_GUID, SW_ROOTFS_GUID, SW_DATA_GUID (partition GUIDs)
#              and SW_DATA_FSUUID (the overlay's filesystem UUID)
#   -o FILE    output, gzip-compressed disk image
#   -s DIR     sign the UKI for Secure Boot with DIR/db.key + DIR/db.crt
#              (without: unsigned, boots with Secure Boot off)
#   -l FILE    boot logo (uncompressed BMP), shown centered by the stub
#   -d MB      overlay partition (p3) size, 64-128, default 128; keep it the
#              same across upgrades (a different size changes the slot size)
#   -c STRING  extra kernel command line options
#
# Layout: both slots of the A/B layout, the build in slot A (p1-p3), slot B
# (p4-p6, the same sizes, random GUIDs) empty; sysupgrade writes slot A
# into whichever slot isn't running
#   p1 kernel_a     64 MiB ESP (FAT): \EFI\BOOT\BOOTX64.EFI, the UKI (kernel +
#                   command line, signed with -s); sysupgrade's settings backup
#   p2 rootfs_a     the erofs, verified by dm-verity (/ is /dev/dm-0), and
#                   right after it the hash tree; the root hash is in the
#                   UKI's command line. (Not in p1: dm-verity holds its
#                   devices exclusively, and p1 must stay mountable.)
#   p3 data_a       f2fs (filesystem UUID SW_DATA_FSUUID), empty: the overlay,
#                   mounted by extroot (/etc/config/fstab in the image)
#   p4 kernel_b, p5 rootfs_b, p6 data_b: empty
# Host tools: sgdisk, mkfs.fat + mtools, mkfs.f2fs (f2fs-tools 1.14+),
# veritysetup (cryptsetup), ukify + systemd's linuxx64.efi.stub
# (systemd-ukify, systemd-boot-efi), gzip.
set -euo pipefail
# sgdisk, mkfs.fat, mkfs.f2fs and veritysetup are in /usr/sbin, which isn't
# in a normal user's PATH on Debian (none of them needs root for image files)
PATH=$PATH:/usr/sbin:/sbin

die() { echo "mkdisk: error: $*" >&2; exit 1; }
log() { echo "==> mkdisk: $*"; }

KERNEL="" ROOTFS="" IDS="" OUT="" KEYDIR="" SPLASH="" P3_MB=128 EXTRA=""
while getopts "K:R:i:o:s:l:d:c:h" opt; do
	case $opt in
		K) KERNEL=$OPTARG ;;
		R) ROOTFS=$OPTARG ;;
		i) IDS=$OPTARG ;;
		o) OUT=$OPTARG ;;
		s) KEYDIR=$OPTARG ;;
		l) SPLASH=$OPTARG ;;
		d) P3_MB=$OPTARG ;;
		c) EXTRA=$OPTARG ;;
		h) sed -n '2,33s/^# \{0,1\}//p' "$0"; exit 0 ;;
		*) exit 1 ;;
	esac
done
[[ -f $KERNEL && -f $ROOTFS && -f $IDS && -n $OUT ]] || die "need -K, -R, -i and -o (see -h)"
[[ $P3_MB =~ ^[0-9]+$ && $P3_MB -ge 64 && $P3_MB -le 128 ]] || die "-d: size in MB, 64 to 128"
if [[ -n $KEYDIR ]]; then
	[[ -f $KEYDIR/db.key && -f $KEYDIR/db.crt ]] || die "-s: $KEYDIR/db.key and db.crt not found"
fi
STUB=${SW_EFI_STUB:-/usr/lib/systemd/boot/efi/linuxx64.efi.stub}
[[ -f $STUB ]] || die "systemd EFI stub not found: $STUB (systemd-boot-efi; or set SW_EFI_STUB)"
for t in sgdisk mkfs.fat mmd mcopy mkfs.f2fs veritysetup ukify gzip; do
	command -v $t >/dev/null || die "$t not found"
done

# The build's IDs: lowercase GUIDs, all different
. "$IDS"
guid='^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
for v in SW_KERNEL_GUID SW_ROOTFS_GUID SW_DATA_GUID SW_DATA_FSUUID; do
	[[ ${!v:-} =~ $guid ]] || die "$IDS: $v missing or not a lowercase GUID"
done
[[ $(printf '%s\n' "$SW_KERNEL_GUID" "$SW_ROOTFS_GUID" "$SW_DATA_GUID" "$SW_DATA_FSUUID" | sort -u | wc -l) -eq 4 ]] ||
	die "$IDS: the four IDs must all differ"

W=$(mktemp -d)
trap 'rm -rf "$W"' EXIT
MiB=$((1024 * 1024))
P1=$((64 * MiB)) P3=$((P3_MB * MiB))

# p2: the rootfs partition as the ImageBuilder made it; verity covers the
# filesystem itself (its length from the superblock, rounded up to 4 KiB):
# erofs (superblock at 1 KiB: blocks at +36, log2 of the block size at +12),
# or squashfs (bytes used at 40)
case $ROOTFS in
	*.gz) gzip -dc "$ROOTFS" > "$W/p2.img" ;;
	*) cp "$ROOTFS" "$W/p2.img" ;;
esac
if [[ $(od -An -t x4 -j 1024 -N 4 "$W/p2.img" | tr -d ' ') == e0f5e1e2 ]]; then
	used=$(( $(od -An -t u4 -j 1060 -N 4 "$W/p2.img") << $(od -An -t u1 -j 1036 -N 1 "$W/p2.img") ))
elif [[ $(head -c 4 "$W/p2.img") == hsqs ]]; then
	used=$(od -An -t u8 -j 40 -N 8 "$W/p2.img" | tr -d ' ')
else
	die "$ROOTFS: neither erofs nor squashfs"
fi
data=$(( (used + 4095) / 4096 * 4096 ))
P2=$(stat -c %s "$W/p2.img")
(( P2 % MiB == 0 && data <= P2 )) || die "$ROOTFS: unexpected size ($P2 bytes, filesystem $used)"
head -c "$data" "$W/p2.img" > "$W/data.img"
veritysetup format "$W/data.img" "$W/hash.img" --no-superblock \
	--data-block-size=4096 --hash-block-size=4096 \
	--salt="$(head -c 32 /dev/urandom | od -An -tx1 | tr -d ' \n')" > "$W/verity.txt"
ROOTHASH=$(sed -n 's/^Root hash:[[:space:]]*//p' "$W/verity.txt")
SALT=$(sed -n 's/^Salt:[[:space:]]*//p' "$W/verity.txt")
[[ -n $ROOTHASH && -n $SALT ]] || die "veritysetup gave no root hash"
hsz=$(stat -c %s "$W/hash.img")
(( data + hsz <= P2 )) || die "hash tree ($hsz bytes) doesn't fit after the filesystem in p2 ($P2 bytes): use a bigger image.sh -r"
# The hash tree goes right after the filesystem, in p2's padding
dd if="$W/hash.img" of="$W/p2.img" bs=4096 seek=$((data / 4096)) conv=notrunc status=none

# The command line: the kernel sets up the verified root itself (dm-init, no
# initramfs), finding its rootfs by the build's GUID (p2 or p5, whichever slot
# it is in); data and hash tree both on that partition
table="vroot,,,ro,0 $((data / 512)) verity 1 PARTUUID=$SW_ROOTFS_GUID PARTUUID=$SW_ROOTFS_GUID 4096 4096 $((data / 4096)) $((data / 4096)) sha256 $ROOTHASH $SALT"
CMDLINE="root=/dev/dm-0 rootwait noinitrd console=ttyS0,115200n8 dm-mod.waitfor=PARTUUID=$SW_ROOTFS_GUID dm-mod.create=\"$table\"${EXTRA:+ $EXTRA}"

# p1: the UKI in a FAT filesystem
ukify build --linux "$KERNEL" --cmdline "$CMDLINE" --stub "$STUB" ${SPLASH:+--splash "$SPLASH"} \
	${KEYDIR:+--secureboot-private-key "$KEYDIR/db.key" --secureboot-certificate "$KEYDIR/db.crt"} \
	--output "$W/BOOTX64.EFI" >/dev/null
truncate -s "$P1" "$W/p1.img"
mkfs.fat -F 32 -n KERNEL "$W/p1.img" >/dev/null
mmd -i "$W/p1.img" ::/EFI ::/EFI/BOOT
mcopy -i "$W/p1.img" "$W/BOOTX64.EFI" ::/EFI/BOOT/BOOTX64.EFI

# p3: empty f2fs with the build's filesystem UUID
truncate -s "$P3" "$W/p3.img"
mkfs.f2fs -q -l data -U "$SW_DATA_FSUUID" "$W/p3.img" >/dev/null

# The disk: GPT (a random disk GUID), slot A with the build's partition
# GUIDs, slot B with random ones (sysupgrade sets a build's GUIDs on the slot
# it writes)
DISK=$W/disk.img
truncate -s $(( MiB + 2 * (P1 + P2 + P3) + MiB )) "$DISK"
sgdisk -Z "$DISK" >/dev/null 2>&1 || true
sgdisk -U R \
	-n 1:2048:+$((P1 / MiB))M -t 1:EF00 -c 1:kernel_a -u 1:"$SW_KERNEL_GUID" \
	-n 2:0:+$((P2 / MiB))M    -t 2:8300 -c 2:rootfs_a -u 2:"$SW_ROOTFS_GUID" \
	-n 3:0:+$((P3 / MiB))M    -t 3:8300 -c 3:data_a   -u 3:"$SW_DATA_GUID" \
	-n 4:0:+$((P1 / MiB))M    -t 4:EF00 -c 4:kernel_b -u 4:R \
	-n 5:0:+$((P2 / MiB))M    -t 5:8300 -c 5:rootfs_b -u 5:R \
	-n 6:0:+$((P3 / MiB))M    -t 6:8300 -c 6:data_b   -u 6:R "$DISK" >/dev/null
for n in 1 2 3; do
	start=$(sgdisk -i $n "$DISK" | sed -n 's/^First sector: \([0-9]*\).*/\1/p')
	dd if="$W/p$n.img" of="$DISK" bs=512 seek="$start" conv=notrunc status=none
done
gzip -9 -c "$DISK" > "$OUT"
log "$(basename "$OUT"): slot B empty; slot A: p1 64 MiB (UKI $( [[ -n $KEYDIR ]] && echo signed || echo unsigned)), p2 $((P2 / MiB)) MiB (rootfs $((data / 1024)) KiB + hash tree $((hsz / 1024)) KiB), p3 $P3_MB MiB; root hash $ROOTHASH"
