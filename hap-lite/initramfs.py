#!/usr/bin/env python3
"""Initramfs helpers for hap-lite/build.sh (python3 -I, stdlib only).

The official ath79/mikrotik initramfs image is
    lzma-loader( lzma( vmlinux-initramfs + DTB ) )
and vmlinux-initramfs carries the rootfs in .init.ramfs as one lzma stream
(cpio inside), followed by .init.ramfs.info: __initramfs_size, a 32-bit
big-endian word at the next 8-byte boundary (asm-generic/vmlinux.lds.h
INIT_RAM_FS, usr/initramfs_data.S).

  split LOADER_BIN DONOR_DTB OUTDIR
      Find the payload in the donor's loader, check it ends with DONOR_DTB,
      find the rootfs stream in it, and write to OUTDIR:
        stream.lzma   the loader's lzma stream (for the lzma check)
        payload.bin   kernel + DTB, as in the donor
        kernel.bin    payload without the DTB
        ramfs.lzma    the rootfs stream, ramfs.cpio its content
        ramfs.info    "OFFSET LENGTH SIZE_WORD_OFFSET"

  cpio ROOTDIR DONOR_CPIO OUT
      newc archive of ROOTDIR, all root:root (like OpenWrt's
      "cpio -H newc -R 0:0"), plus what OpenWrt adds outside the rootfs:
      /init (other-files/init) and the /dev nodes
      (initramfs-base-files.txt), taken from the donor's archive. mtime:
      the donor's.

  list CPIO
      One line per entry: name, mode, rdev, sha1 of the data.

  replace KERNEL_BIN RAMFS_INFO NEW_RAMFS_LZMA OUT
      KERNEL_BIN with its rootfs stream replaced by NEW_RAMFS_LZMA (zero
      padded) and __initramfs_size set to its length. The kernel's
      unpacker skips the zero padding.
"""
import hashlib
import lzma
import os
import stat
import struct
import sys


def die(msg):
    sys.exit("initramfs.py: " + msg)


def find_lzma(buf, props, want, start=0):
    """First lzma-alone stream with these props whose output starts with
    want; returns (offset, stream length, decompressed)."""
    i = start - 1
    while True:
        i = buf.find(bytes([props]), i + 1)
        if i < 0:
            return None
        dic = struct.unpack("<I", buf[i + 1:i + 5])[0]
        if dic & (dic - 1) or not (1 << 12) <= dic <= (1 << 27):
            continue
        try:
            head = lzma.LZMADecompressor(lzma.FORMAT_ALONE).decompress(
                buf[i:i + 65536], max_length=len(want))
        except lzma.LZMAError:
            continue
        if not head.startswith(want):
            continue
        d = lzma.LZMADecompressor(lzma.FORMAT_ALONE)
        out = d.decompress(buf[i:])
        return i, len(buf) - i - len(d.unused_data), out


def split(loader_bin, donor_dtb, outdir):
    b = open(loader_bin, "rb").read()
    dtb = open(donor_dtb, "rb").read()
    # Loader payload: OpenWrt's "lzma e -lc1 -lp2 -pb2" (props 0x6d); it's
    # the kernel, a MIPS raw image, so no magic to look for: take the first
    # stream that decompresses to its full stated size
    i = -1
    while True:
        i = b.find(b"\x6d", i + 1)
        if i < 0:
            die("no lzma payload in " + loader_bin)
        dic, size = struct.unpack("<IQ", b[i + 1:i + 13])
        if dic & (dic - 1) or not (1 << 16) <= dic <= (1 << 26) or not (1 << 20) < size < (1 << 26):
            continue
        try:
            d = lzma.LZMADecompressor(lzma.FORMAT_ALONE)
            payload = d.decompress(b[i:])
        except lzma.LZMAError:
            continue
        if len(payload) == size:
            break
    stream = b[i:len(b) - len(d.unused_data)]
    if not payload.endswith(dtb):
        die("donor payload doesn't end with the donor's DTB")
    kernel = payload[:-len(dtb)]
    # Rootfs: lzma -lc1 -lp2 -pb2 -d20 -eos (props 0x6d), a newc cpio
    r = find_lzma(kernel, 0x6d, b"070701")
    if not r:
        die("no initramfs (lzma cpio) in the donor kernel")
    off, ln, cpio = r
    # __initramfs_size: the first non-zero word on an 8-byte boundary after
    # the stream (right after it in OpenWrt's kernels; after zero padding
    # in one made by "replace")
    info = (off + ln + 7) & ~7
    while info < len(kernel) and not kernel[info:info + 4].strip(b"\0"):
        info += 8
    word = struct.unpack(">I", kernel[info:info + 4])[0]
    if word != ln:
        die("__initramfs_size not found after the rootfs (0x%x at 0x%x, want 0x%x)" % (word, info, ln))
    if kernel[off + ln:info].strip(b"\0"):
        die("unexpected data between the rootfs and __initramfs_size")
    os.makedirs(outdir, exist_ok=True)
    w = lambda n, data: open(os.path.join(outdir, n), "wb").write(data)
    w("stream.lzma", stream)
    w("payload.bin", payload)
    w("kernel.bin", kernel)
    w("ramfs.lzma", kernel[off:off + ln])
    w("ramfs.cpio", cpio)
    open(os.path.join(outdir, "ramfs.info"), "w").write("%d %d %d\n" % (off, ln, info))
    print("donor: kernel+initramfs %d bytes, DTB %d, rootfs %d bytes lzma / %d cpio"
          % (len(kernel), len(dtb), ln, len(cpio)))


def read_cpio(path):
    b = open(path, "rb").read()
    pos, ents = 0, []
    while True:
        h = b[pos:pos + 110]
        if h[:6] != b"070701":
            die("%s: bad newc header at %d" % (path, pos))
        f = [int(h[6 + 8 * k:14 + 8 * k], 16) for k in range(13)]
        mode, mtime, fsize, rmaj, rmin, nsize = f[1], f[5], f[6], f[9], f[10], f[11]
        name = b[pos + 110:pos + 110 + nsize - 1].decode()
        pos = (pos + 110 + nsize + 3) & ~3
        data = b[pos:pos + fsize]
        pos = (pos + fsize + 3) & ~3
        if name == "TRAILER!!!":
            return ents
        ents.append(dict(name=name, mode=mode, mtime=mtime, rmaj=rmaj, rmin=rmin, data=data))


def newc(ents):
    out = bytearray()
    for ino, e in enumerate(ents + [dict(name="TRAILER!!!", mode=0, mtime=0, rmaj=0, rmin=0, data=b"")], 1):
        name = e["name"].encode() + b"\0"
        nlink = 2 if stat.S_ISDIR(e["mode"]) else 1
        if e["name"] == "TRAILER!!!":
            ino, nlink = 0, 1
        hdr = "070701" + "".join("%08X" % v for v in (
            ino, e["mode"], 0, 0, nlink, e["mtime"], len(e["data"]),
            0, 0, e["rmaj"], e["rmin"], len(name), 0))
        out += hdr.encode() + name
        out += b"\0" * (-len(out) % 4)
        out += e["data"]
        out += b"\0" * (-len(out) % 4)
    out += b"\0" * (-len(out) % 512)
    return bytes(out)


def make_cpio(rootdir, donor_cpio, out):
    donor = read_cpio(donor_cpio)
    mtime = donor[0]["mtime"]
    extra = [e for e in donor if e["name"] == "init" or
             (e["name"].startswith("dev/") and not stat.S_ISREG(e["mode"]))]
    if not any(e["name"] == "init" for e in extra):
        die("no /init in the donor's initramfs")
    ents, names = [], set()
    for top, dirs, files in os.walk(rootdir):
        dirs.sort()
        for n in sorted(dirs + files):
            p = os.path.join(top, n)
            rel = os.path.relpath(p, rootdir)
            st = os.lstat(p)
            if stat.S_ISLNK(st.st_mode):
                data = os.readlink(p).encode()
            elif stat.S_ISREG(st.st_mode):
                data = open(p, "rb").read()
            elif stat.S_ISDIR(st.st_mode):
                data = b""
            else:
                die("unexpected file type: " + p)
            ents.append(dict(name=rel, mode=st.st_mode, mtime=mtime, rmaj=0, rmin=0, data=data))
            names.add(rel)
    for e in extra:
        if e["name"] in names:
            die("rootfs already has /" + e["name"])
        ents.append(e)
    # parents before children: OpenWrt's "find | LC_ALL=C sort" order
    ents.sort(key=lambda e: e["name"].encode())
    open(out, "wb").write(newc(ents))
    print("cpio: %d entries, %d bytes" % (len(ents), os.path.getsize(out)))


def list_cpio(path):
    for e in read_cpio(path):
        print(e["name"], oct(e["mode"]), e["rmaj"], e["rmin"],
              hashlib.sha1(e["data"]).hexdigest()[:12])


def replace(kernel_bin, info_file, new_lzma, out):
    k = bytearray(open(kernel_bin, "rb").read())
    off, ln, info = map(int, open(info_file).read().split())
    new = open(new_lzma, "rb").read()
    if len(new) > info - off:
        die("new rootfs (%d bytes) is bigger than the donor's (%d)" % (len(new), info - off))
    k[off:info] = new + b"\0" * (info - off - len(new))
    k[info:info + 4] = struct.pack(">I", len(new))
    open(out, "wb").write(k)
    print("rootfs in the kernel: %d bytes (was %d)" % (len(new), ln))


if __name__ == "__main__":
    cmds = {"split": (split, 3), "cpio": (make_cpio, 3), "list": (list_cpio, 1),
            "replace": (replace, 4)}
    if len(sys.argv) < 2 or sys.argv[1] not in cmds or len(sys.argv) != cmds[sys.argv[1]][1] + 2:
        sys.exit(__doc__)
    cmds[sys.argv[1]][0](*sys.argv[2:])
