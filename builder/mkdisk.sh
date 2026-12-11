#!/usr/bin/env bash
# superwrt disk image (README "Disk Layout") from the ImageBuilder's kernel and erofs; called by image.sh
# Usage: ./builder/mkdisk.sh -K kernel.bin -R erofs-rootfs.img[.gz] -i ids.sh -o OUT.img.gz [-s keydir] [-l splash.bmp] [-d p3 MB] [-c cmdline]
#        [-L disk|ram] [-B image-root] [-e p1 MB]
#   -L disk (default): p1 the UKI (64 MiB), p2 the erofs + hash tree + FEC, p3 the overlay (f2fs, -d MiB)
#   -L ram: p1 the UKI with the erofs + hash tree in its initramfs (-e MiB), p2 the overlay's
#           ZFS pool (-d MiB, empty: made at first boot); -B: the image's root (programs for /init)
# Host tools: sgdisk, mkfs.fat + mtools, mkfs.f2fs, veritysetup, ukify + linuxx64.efi.stub (or SW_EFI_STUB),
#             grub-mkimage (grub-efi-amd64-bin, or SW_GRUB_DIR), gzip; -L ram: readelf (binutils), cpio
set -euo pipefail
PATH=$PATH:/usr/sbin:/sbin   # sgdisk, mkfs.* and veritysetup on Debian; none needs root for image files
HERE=$(cd "$(dirname "$0")" && pwd)
KERNEL= ROOTFS= IDS= OUT= KEYDIR= SPLASH= P3_MB=128 EXTRA= LAYOUT=disk IMGROOT= P1_MB=64
STUB=${SW_EFI_STUB:-/usr/lib/systemd/boot/efi/linuxx64.efi.stub}
GRUB_DIR=${SW_GRUB_DIR:-/usr/lib/grub/x86_64-efi}   # ARM host: amd64 grub-efi-amd64-bin .deb extracted (README "Build host on an ARM machine")
FEC_ROOTS=${SW_FEC_ROOTS:-2}   # dm-verity FEC: Reed-Solomon parity bytes per 255 (2-24)

die() { echo "mkdisk: error: $*" >&2; exit 1; }
while getopts "K:R:i:o:s:l:d:c:L:B:e:h" opt; do
	case $opt in
		K) KERNEL=$OPTARG ;;  R) ROOTFS=$OPTARG ;;  i) IDS=$OPTARG ;;   o) OUT=$OPTARG ;;
		s) KEYDIR=$OPTARG ;;  l) SPLASH=$OPTARG ;;  d) P3_MB=$OPTARG ;;  c) EXTRA=$OPTARG ;;
		L) LAYOUT=$OPTARG ;;  B) IMGROOT=$OPTARG ;; e) P1_MB=$OPTARG ;;
		*) sed -n '2,9s/^# //p' "$0"; exit 1 ;;
	esac
done
[[ -f $KERNEL && -f $ROOTFS && -f $IDS && -n $OUT ]] || die "need -K, -R, -i and -o (-h)"
[[ $LAYOUT = disk || $LAYOUT = ram ]] || die "-L: disk or ram"
[[ $LAYOUT = disk || -d $IMGROOT ]] || die "-L ram needs -B <the image's root directory>"
[[ $P1_MB =~ ^[0-9]+$ && $P1_MB -ge 64 ]] || die "-e: size in MiB, at least 64"
[[ -f $STUB ]] || die "systemd EFI stub not found: $STUB (systemd-boot-efi, or set SW_EFI_STUB)"
[[ $LAYOUT = disk ]] || grep -aq 'L.o.a.d.e.r.D.e.v.i.c.e.P.a.r.t.U.U.I.D' "$STUB" ||
	die "$STUB doesn't set LoaderDevicePartUUID (systemd too old): the RAM layout can't find its boot disk"
[[ -f $GRUB_DIR/chain.mod ]] || die "GRUB x86_64-efi modules not found: $GRUB_DIR (grub-efi-amd64-bin, or set SW_GRUB_DIR)"
! grep -qa 'Welcome to GRUB' "$GRUB_DIR/kernel.img" || echo "mkdisk: warning: this GRUB prints a banner (screen flash)" >&2
. "$IDS"   # SW_KERNEL_GUID SW_ROOTFS_GUID SW_DATA_GUID (partitions), SW_DATA_FSUUID (the overlay's f2fs)
W=$(mktemp -d); trap 'rm -rf "$W"' EXIT
MiB=$((1024 * 1024)) P1=$((P1_MB * 1024 * 1024)) P3=$((P3_MB * 1024 * 1024))

# p2: the erofs, padded to the partition size; verity covers the filesystem (its size from the
# superblock at 1 KiB: blocks at +36, log2 of the block size at +12, rounded up to 4 KiB),
# and the hash tree goes right after it, in the padding: 4 KiB blocks, 128 sha256 hashes each,
# one level per 128x, up to a single block.
# disk: then the FEC data (forward error correction): Reed-Solomon parity over the erofs and the
# hash tree, so blocks that read back wrong (failing their hash) are rebuilt instead of giving a
# read error. Each codeword takes one byte from each of 255 - FEC_ROOTS blocks spread over the
# whole partition (rounds blocks apart), and blocks failing their hash are known bad (erasures):
# any FEC_ROOTS bad blocks in a codeword are corrected, so up to FEC_ROOTS * rounds bad blocks in
# a row; with 2, about 0.8% of the erofs. FEC covers everything before it (cryptsetup, hash tree
# and FEC in one image), so it starts right after the hash tree.
# ram: no FEC: the erofs and hash tree are read from RAM (the UKI's initramfs), not from a disk
case $ROOTFS in *.gz) gzip -dc "$ROOTFS" > "$W/p2.img" ;; *) cp "$ROOTFS" "$W/p2.img" ;; esac
[[ $(od -An -t x4 -j 1024 -N 4 "$W/p2.img" | tr -d ' ') = e0f5e1e2 ]] || die "$ROOTFS: not an erofs"
used=$(( $(od -An -t u4 -j 1060 -N 4 "$W/p2.img") << $(od -An -t u1 -j 1036 -N 1 "$W/p2.img") ))
data=$(( (used + 4095) / 4096 * 4096 )) P2=$(stat -c %s "$W/p2.img")
hashblocks=0 n=$((data / 4096))
while (( n > 1 )); do n=$(( (n + 127) / 128 )); hashblocks=$((hashblocks + n)); done
fec=$((data + hashblocks * 4096))   # the end of the hash tree: where FEC starts (disk)
if [[ $LAYOUT = disk ]]; then
	veritysetup format "$W/p2.img" "$W/p2.img" --no-superblock --data-blocks=$((data / 4096)) --hash-offset=$data \
		--fec-device="$W/p2.img" --fec-offset=$fec --fec-roots=$FEC_ROOTS > "$W/verity.txt"
else
	veritysetup format "$W/p2.img" "$W/p2.img" --no-superblock --data-blocks=$((data / 4096)) --hash-offset=$data > "$W/verity.txt"
fi
ROOTHASH=$(sed -n 's/^Root hash:[[:space:]]*//p' "$W/verity.txt") SALT=$(sed -n 's/^Salt:[[:space:]]*//p' "$W/verity.txt")
(( P2 % MiB == 0 )) || die "$ROOTFS: not padded to whole MiB"
(( $(stat -c %s "$W/p2.img") == P2 )) || die "the hash tree and FEC data don't fit in p2's padding: use a bigger image.sh -r"

# p1: the UKI (superwrt.efi), its command line signed with it (Secure Boot). disk: dm-init sets up
# the verified root from p2, found by its GUID; fec_blocks (what FEC covers, erofs and hash tree)
# and fec_start (where it is) are both the block after the hash tree. ram: the erofs and its hash
# tree go into the initramfs (/rootfs.img), and its /init sets up the same verified root from RAM
# (initramfs/init). No root=: the initramfs is then tmpfs (loop direct I/O).
# panic=30: after a kernel panic, wait 30 s (time to read it on the serial console), then reboot
if [[ $LAYOUT = disk ]]; then
	table="vroot,,,ro,0 $((data / 512)) verity 1 PARTUUID=$SW_ROOTFS_GUID PARTUUID=$SW_ROOTFS_GUID 4096 4096 $((data / 4096)) $((data / 4096)) sha256 $ROOTHASH $SALT"
	table+=" 8 use_fec_from_device PARTUUID=$SW_ROOTFS_GUID fec_roots $FEC_ROOTS fec_blocks $((fec / 4096)) fec_start $((fec / 4096))"
	CMDLINE="root=/dev/dm-0 rootwait noinitrd panic=30 console=ttyS0,115200n8 dm-mod.waitfor=PARTUUID=$SW_ROOTFS_GUID dm-mod.create=\"$table\"${EXTRA:+ $EXTRA}"
	INITRD=()
else
	# initramfs: /init, /rootfs.img, and /init's programs with their libraries from the image (-B)
	R=$W/initramfs; mkdir -p "$R"/{bin,dev,proc,sys,newroot}
	add() {   # an image file with its interpreter and libraries (ELF), symlinks resolved within the image
		local f=$1 t l d; while t=$(readlink "$IMGROOT$f"); do [[ $t = /* ]] && f=$t || f=$(realpath -ms "${f%/*}/$t"); done
		[[ $f = "$1" || -L $R$1 ]] || { mkdir -p "$R${1%/*}"; ln -s "$f" "$R$1"; }
		[[ -e $R$f ]] && return; mkdir -p "$R${f%/*}"; cp "$IMGROOT$f" "$R$f"
		for l in $(readelf -dl "$R$f" 2>/dev/null | sed -n 's/.*(NEEDED).*\[\(.*\)\]/\1/p; s/.*interpreter: \(.*\)\]/\1/p'); do
			[[ $l = /* ]] || for d in /lib /usr/lib -; do [[ $d = - ]] && die "$f: $l isn't in the image"
				[[ -e $IMGROOT$d/$l || -L $IMGROOT$d/$l ]] && { l=$d/$l; break; }; done
			add "$l"
		done
	}
	for p in /bin/busybox /usr/sbin/losetup /sbin/losetup /usr/sbin/dmsetup /sbin/dmsetup; do [[ -e $IMGROOT$p || -L $IMGROOT$p ]] && add $p; done
	[[ -e $R/bin/busybox && -n $(find "$R" -name losetup) && -n $(find "$R" -name dmsetup) ]] ||
		die "-B $IMGROOT: needs busybox, losetup and dmsetup (the image's packages)"
	for a in sh mount umount mkdir mknod sleep cat switch_root; do ln -s busybox "$R/bin/$a"; done
	install -m 755 "$HERE/initramfs/init" "$R/init"
	head -c $fec "$W/p2.img" > "$R/rootfs.img"
	(cd "$R" && find . | cpio -o -H newc -R 0:0 --quiet) > "$W/initrd.cpio"
	rm -rf "$R"
	CMDLINE="console=ttyS0,115200n8 quiet panic=30 ramroot.verity=$((data / 4096)):$ROOTHASH:$SALT${EXTRA:+ $EXTRA}"
	INITRD=(--initrd "$W/initrd.cpio")
fi
ukify build --linux "$KERNEL" "${INITRD[@]}" --cmdline "$CMDLINE" --stub "$STUB" ${SPLASH:+--splash "$SPLASH"} \
	${KEYDIR:+--secureboot-private-key "$KEYDIR/db.key" --secureboot-certificate "$KEYDIR/db.crt"} --output "$W/superwrt.efi" >/dev/null
rm -f "$W/initrd.cpio"
uki=$(stat -c %s "$W/superwrt.efi")
(( uki + 4 * MiB <= P1 )) || die "the UKI ($((uki / MiB)) MiB) doesn't fit in p1 ($P1_MB MiB): use a bigger image.sh -r"
# BOOTX64.EFI: GRUB chainloads the UKI with no options (firmware that passes its own), no menu; reboots if it fails (no prompt)
printf '%s\n' 'set gfxmode=1920x1080,1280x720' 'terminal_output gfxterm' 'chainloader $prefix/superwrt.efi' 'boot' 'reboot' > "$W/grub.cfg"
grub-mkimage -O x86_64-efi -d "$GRUB_DIR" -p /EFI/BOOT -c "$W/grub.cfg" -o "$W/BOOTX64.EFI" part_gpt fat chain reboot \
	efi_gop gfxterm terminal
[[ -z $KEYDIR ]] || sbsign --key "$KEYDIR/db.key" --cert "$KEYDIR/db.crt" --output "$W/BOOTX64.EFI" "$W/BOOTX64.EFI" >/dev/null 2>&1
truncate -s $P1 "$W/p1.img"
mkfs.fat -F 32 -n kernel "$W/p1.img" >/dev/null 2>&1 || die "mkfs.fat failed"   # lowercase like the GPT names (it warns: DOS only)
mmd -i "$W/p1.img" ::/EFI ::/EFI/BOOT
mcopy -i "$W/p1.img" "$W/BOOTX64.EFI" ::/EFI/BOOT/BOOTX64.EFI
mcopy -i "$W/p1.img" "$W/superwrt.efi" ::/EFI/BOOT/superwrt.efi
if [[ $LAYOUT = ram ]]; then   # fresh-install: only then may preinit make (or take over) a pool
	echo "first boot of a fresh install: preinit deletes this file" > "$W/fresh-install"
	mcopy -i "$W/p1.img" "$W/fresh-install" ::/fresh-install
	cp "$W/superwrt.efi" "${OUT%.img.gz}.efi"; rm -f "$W/p2.img"   # the UKI next to the image
fi

# disk: p3 the overlay, an empty f2fs. ram: p2 the overlay's ZFS pool, empty
# (no host tool makes pools: preinit creates it at first boot, 80_mount_root)
if [[ $LAYOUT = disk ]]; then
	truncate -s $P3 "$W/p3.img"
	mkfs.f2fs -q -l data -U "$SW_DATA_FSUUID" "$W/p3.img" >/dev/null
	parts=(1 2 3)
	sgparts=(-n 2:0:+$((P2 / MiB))M -t 2:8300 -c 2:rootfs -u 2:"$SW_ROOTFS_GUID"
	         -n 3:0:+$((P3 / MiB))M -t 3:8300 -c 3:data   -u 3:"$SW_DATA_GUID")
else
	truncate -s $P3 "$W/p2.img"
	P2=$P3 P3=0
	parts=(1 2)
	sgparts=(-n 2:0:+$((P2 / MiB))M -t 2:BF01 -c 2:data -u 2:"$SW_DATA_GUID")
fi

# The disk: GPT, the partitions back to back from 1 MiB, the build's partition GUIDs
truncate -s $((MiB + P1 + P2 + P3 + MiB)) "$W/disk.img"
sgdisk -U R -n 1:2048:+$((P1 / MiB))M -t 1:EF00 -c 1:kernel -u 1:"$SW_KERNEL_GUID" "${sgparts[@]}" "$W/disk.img" >/dev/null
off=$MiB
for n in "${parts[@]}"; do
	dd if="$W/p$n.img" of="$W/disk.img" bs=1M seek=$((off / MiB)) conv=notrunc,sparse status=none
	off=$((off + $(stat -c %s "$W/p$n.img")))
done
gzip -c "$W/disk.img" > "$OUT"
if [[ $LAYOUT = disk ]]; then
	fecsize=$(( (fec / 4096 + 254 - FEC_ROOTS) / (255 - FEC_ROOTS) * FEC_ROOTS * 4 ))   # KiB: rounds * roots blocks
	echo "==> $OUT: p2 $((P2 / MiB)) MiB (erofs $((data / 1024)) KiB, hash tree $((hashblocks * 4)) KiB, FEC $fecsize KiB), root hash $ROOTHASH"
else
	echo "==> $OUT: p1 $P1_MB MiB (UKI $((uki / MiB)) MiB, erofs $((data / 1024)) KiB in RAM), p2 $((P2 / MiB)) MiB, root hash $ROOTHASH"
fi
