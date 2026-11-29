#!/usr/bin/env bash
# Check that a hAP lite running OpenWrt 19.07 (ar71xx, rb-941-2nd) can
# sysupgrade to the image from hap-lite/build.sh (hap-lite/README.md
# "Upgrade from 19.07").
#
# Usage: hap-lite/test-from-19.07.sh [IMAGE]
#   IMAGE  default: hap-lite/work/out/*-941-2nd-squashfs-sysupgrade.bin
#
# 1. Flash simulation (python3, no root): a 16 MiB NOR with 19.07.10
#    installed and its JFFS2 overlay full of data; 19.07's upgrade
#    ("mtd write - firmware") writes IMAGE; then 25.12's partition parsers
#    (mtdsplit_minor, mtdsplit_squashfs) must find the kernel and the
#    rootfs, and the overlay must start with deadc0de (a fresh overlay,
#    not 19.07's).
# 2. 19.07's own "sysupgrade -T -n" (all checks, no flashing) on IMAGE,
#    run in the official 19.07.10 rootfs under qemu-user, as board
#    rb-941-2nd, with two controls: the 19.07 image itself must pass, and
#    IMAGE as another board (rb-951ui-2nd) must be refused. Needs root,
#    unsquashfs (squashfs-tools) and qemu-mips-static with binfmt_misc
#    (qemu-user-static); skipped without them.
set -euo pipefail

HERE=$(cd "$(dirname "$0")" && pwd)
IMAGE=${1:-$(ls "$HERE"/work/out/*-941-2nd-squashfs-sysupgrade.bin 2>/dev/null | head -n1 || true)}
[[ -f $IMAGE ]] || { echo "no image (run hap-lite/build.sh first, or give one)" >&2; exit 1; }
T=$HERE/work/test-19.07
mkdir -p "$T"
U=https://downloads.openwrt.org/releases/19.07.10/targets/ar71xx/mikrotik
OLD=openwrt-19.07.10-ar71xx-mikrotik-rb-nor-flash-16M-squashfs-sysupgrade.bin
curl -fsSL -o "$T/sha256sums.new" "$U/sha256sums" && mv "$T/sha256sums.new" "$T/sha256sums" ||
	{ [[ -f $T/sha256sums ]] && echo "(downloads.openwrt.org unreachable: using the cached sha256sums)"; } ||
	{ echo "can't fetch $U/sha256sums" >&2; exit 1; }
(cd "$T" && grep -F " *$OLD" sha256sums | sha256sum -c --status 2>/dev/null) ||
	curl -fsSL -o "$T/$OLD" "$U/$OLD"
(cd "$T" && grep -F " *$OLD" sha256sums | sha256sum -c --status) || { echo "$OLD: sha256 mismatch" >&2; exit 1; }
echo "==> image: $IMAGE"

echo "==> 1. flash simulation"
python3 -I - "$IMAGE" "$T/$OLD" <<'EOF'
import os, struct, sys
new = open(sys.argv[1], "rb").read()
old = open(sys.argv[2], "rb").read()
# 16 MiB NOR, 64 KiB erase blocks (25.12: no 4K sectors); "firmware" from
# 0x20000 to the end in both 19.07 (soft_config end, MTDPART_SIZ_FULL)
# and 25.12 (qca9533_mikrotik_routerboard-16m.dtsi: 0x20000 0xfe0000)
FLASH, FW_OFF, EB = 16 << 20, 0x20000, 0x10000
FW_SIZE = FLASH - FW_OFF
up = lambda x: (x + EB - 1) // EB * EB
sq_used = lambda b, o: struct.unpack("<Q", b[o + 40:o + 48])[0]

flash = bytearray(b"\xff" * FLASH)
flash[FW_OFF:FW_OFF + len(old)] = old
o19 = up(old.find(b"hsqs") + sq_used(old, old.find(b"hsqs")))
for blk in range(FW_OFF + o19, FLASH, EB):        # 19.07's overlay, in use
    flash[blk:blk + EB] = struct.pack("<HHI", 0x1985, 0xe001, 12) + os.urandom(EB - 8)

if len(new) > FW_SIZE:
    sys.exit("FAIL: image (%d) larger than firmware (%d)" % (len(new), FW_SIZE))
for blk in range(0, len(new), EB):                 # mtd write: erase + write
    chunk = new[blk:blk + EB]
    flash[FW_OFF + blk:FW_OFF + blk + EB] = chunk + b"\xff" * (EB - len(chunk))
fw = bytes(flash[FW_OFF:])

yt, yid, ysum = struct.unpack(">iiH", fw[:10])
name = fw[10:137].split(b"\0")[0]
if (yt, yid, ysum) != (1, 1, 0xFFFF) or name not in (b"kernel", b"bootimage"):
    sys.exit("FAIL: no yaffs kernel header at the start of firmware")
magics = (b"hsqs", struct.pack("<I", 0x19852003), struct.pack(">I", 0x55424923))
rootfs = next((o for o in range(EB, FW_SIZE, EB) if fw[o:o + 4] in magics), None)
if rootfs is None or fw[rootfs:rootfs + 4] != b"hsqs":
    sys.exit("FAIL: the first rootfs magic in firmware is not the new squashfs")
used = sq_used(fw, rootfs)
if fw[rootfs:rootfs + used] != new[rootfs:rootfs + used]:
    sys.exit("FAIL: squashfs on flash differs from the image")
data = up(FW_OFF + rootfs + used) - FW_OFF
if fw[data:data + 4] != b"\xde\xad\xc0\xde":
    sys.exit("FAIL: rootfs_data at fw+0x%x doesn't start with deadc0de: 19.07's overlay would be mounted" % data)
print("ok: kernel (yaffs \"%s\") fw+0..0x%x, squashfs fw+0x%x (%d bytes), fresh overlay at fw+0x%x, %.1f MiB"
      % (name.decode(), rootfs, rootfs, used, data, (FW_SIZE - data) / 2 ** 20))
EOF

echo "==> 2. 19.07's sysupgrade -T -n"
if [[ $(id -u) -ne 0 ]] || ! command -v unsquashfs >/dev/null || ! command -v qemu-mips-static >/dev/null; then
	echo "skipped (needs root, unsquashfs, qemu-mips-static)"
	exit 0
fi
# musl MIPS binaries have EI_ABIVERSION 1, which some binfmt entries don't match
if [[ ! -e /proc/sys/fs/binfmt_misc/qemu-mips-musl ]]; then
	[[ -e /proc/sys/fs/binfmt_misc/register ]] || mount -t binfmt_misc binfmt_misc /proc/sys/fs/binfmt_misc
	printf '%s' ':qemu-mips-musl:M::\x7fELF\x01\x02\x01\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x02\x00\x08:\xff\xff\xff\xff\xff\xff\xff\x00\x00\xff\xff\xff\xff\xff\xff\xff\xff\xfe\xff\xff:'"$(command -v qemu-mips-static)"':F' \
		> /proc/sys/fs/binfmt_misc/register 2>/dev/null || true
fi
R=$T/root
if [[ ! -x $R/sbin/sysupgrade ]]; then
	off=$(python3 -I -c 'import sys; print(open(sys.argv[1],"rb").read().find(b"hsqs"))' "$T/$OLD")
	tail -c +$((off + 1)) "$T/$OLD" > "$T/rootfs.sqfs"
	unsquashfs -q -f -d "$R" "$T/rootfs.sqfs" >/dev/null
fi
cp "$(command -v qemu-mips-static)" "$R/usr/bin/"
mkdir -p "$R/tmp/sysinfo" "$R/var/lock" "$R/proc"
mountpoint -q "$R/proc" || mount -t proc proc "$R/proc"
trap 'umount "$R/proc" 2>/dev/null || true' EXIT
cp "$IMAGE" "$R/tmp/new.bin"
cp "$T/$OLD" "$R/tmp/old.bin"
fail=0
check() {   # board image want
	echo "$1" > "$R/tmp/sysinfo/board_name"
	local out rc=0
	out=$(timeout 120 chroot "$R" /sbin/sysupgrade -T -n /tmp/$2 < /dev/null 2>&1) || rc=$?
	if [[ $rc -eq $3 ]]; then echo "ok: board $1, $2: exit $rc"; else echo "FAIL: board $1, $2: exit $rc, want $3"; fail=1; fi
	[[ -z $out ]] || sed 's/^/    /' <<<"$out"
}
check rb-941-2nd new.bin 0
check rb-941-2nd old.bin 0
check rb-951ui-2nd new.bin 1
exit $fail
