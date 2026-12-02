#!/usr/bin/env python3
"""superwrt RAM layout (README "Disk Layout"): the initramfs of the UKI, called by mkdisk.sh.

Usage: mkinitramfs.py ROOT INIT ROOTFS_IMG OUT

An uncompressed newc cpio (the kernel unpacks it; the erofs in it is already
compressed) with:
  /init           INIT (initramfs/init)
  /rootfs.img     ROOTFS_IMG: the erofs with its dm-verity hash tree
  busybox and the applets /init uses, losetup, dmsetup and the libraries they
  need, taken from ROOT: the image's own root filesystem, so they are the
  image's programs, for its libc
  /dev/console    (the kernel opens it for /init before /init runs)
Device nodes and owners come from the archive itself: no root needed.
"""
import os
import stat
import struct
import sys

PROGRAMS = ("busybox", "losetup", "dmsetup")
APPLETS = ("sh", "mount", "umount", "mkdir", "mknod", "sleep", "cat", "switch_root")
BIN_DIRS = ("bin", "sbin", "usr/bin", "usr/sbin")
LIB_DIRS = ("lib", "usr/lib")
PT_INTERP, PT_DYNAMIC, PT_LOAD, DT_NEEDED, DT_STRTAB = 3, 2, 1, 1, 5


def die(msg):
    sys.exit(f"mkinitramfs: error: {msg}")


def inside(root, path):
    """Resolve PATH (absolute, as seen in the image) to a host path under ROOT,
    following symlinks the way the image would (absolute targets stay in ROOT)."""
    parts = [p for p in path.split("/") if p]
    done = []
    hops = 0
    while parts:
        part = parts.pop(0)
        if part == "..":
            done = done[:-1]
            continue
        host = os.path.join(root, *done, part)
        if os.path.islink(host):
            hops += 1
            if hops > 40:
                die(f"symlink loop at {path}")
            target = os.readlink(host)
            if target.startswith("/"):
                done = []
            parts = [p for p in target.split("/") if p] + parts
            continue
        done.append(part)
    return "/" + "/".join(done)


def elf_deps(data):
    """(interpreter, [DT_NEEDED names]) of an ELF64 little-endian file."""
    if data[:4] != b"\x7fELF" or data[4] != 2 or data[5] != 1:
        die("not an ELF64 little-endian file")
    phoff, = struct.unpack_from("<Q", data, 0x20)
    phentsize, phnum = struct.unpack_from("<HH", data, 0x36)
    interp, dynamic, loads = None, None, []
    for i in range(phnum):
        p_type, _flags, off, vaddr, _paddr, filesz, _memsz, _align = struct.unpack_from(
            "<IIQQQQQQ", data, phoff + i * phentsize)
        if p_type == PT_INTERP:
            interp = data[off:off + filesz].rstrip(b"\0").decode()
        elif p_type == PT_DYNAMIC:
            dynamic = (off, filesz)
        elif p_type == PT_LOAD:
            loads.append((vaddr, off, filesz))
    needed, strtab = [], None
    if dynamic:
        off, size = dynamic
        for j in range(0, size, 16):
            tag, val = struct.unpack_from("<qQ", data, off + j)
            if tag == 0:
                break
            if tag == DT_NEEDED:
                needed.append(val)
            elif tag == DT_STRTAB:
                strtab = val
    names = []
    if needed:
        base = next((o + strtab - v for v, o, s in loads if v <= strtab < v + s), None)
        if base is None:
            die("DT_STRTAB outside the loaded segments")
        for n in needed:
            end = data.index(b"\0", base + n)
            names.append(data[base + n:end].decode())
    return interp, names


class Cpio:
    def __init__(self, out):
        self.out = out
        self.ino = 1
        self.seen = set()

    def _entry(self, name, mode, size=0, rdev=(0, 0), data=b""):
        name = name.lstrip("/")
        hdr = "070701" + "".join(f"{v:08x}" for v in (
            self.ino, mode, 0, 0, 2 if stat.S_ISDIR(mode) else 1, 0, size,
            0, 0, rdev[0], rdev[1], len(name) + 1, 0))
        self.ino += 1
        self.out.write(hdr.encode() + name.encode() + b"\0")
        self._pad(110 + len(name) + 1)
        if data:
            self.out.write(data)
            self._pad(len(data))

    def _pad(self, n):
        self.out.write(b"\0" * (-n % 4))

    def dir(self, path):
        path = path.strip("/")
        if not path or path in self.seen:
            return
        self.dir(os.path.dirname(path))
        self.seen.add(path)
        self._entry(path, stat.S_IFDIR | 0o755)

    def file(self, path, src, mode=0o755):
        if path.strip("/") in self.seen:
            return
        self.dir(os.path.dirname(path.strip("/")))
        self.seen.add(path.strip("/"))
        size = os.path.getsize(src)
        self._entry(path, stat.S_IFREG | mode, size)
        with open(src, "rb") as f:
            while chunk := f.read(1 << 20):
                self.out.write(chunk)
        self._pad(size)

    def symlink(self, path, target):
        if path.strip("/") in self.seen:
            return
        self.dir(os.path.dirname(path.strip("/")))
        self.seen.add(path.strip("/"))
        t = target.encode()
        self._entry(path, stat.S_IFLNK | 0o777, len(t), data=t)

    def chardev(self, path, major, minor, mode=0o600):
        self.dir(os.path.dirname(path.strip("/")))
        self.seen.add(path.strip("/"))
        self._entry(path, stat.S_IFCHR | mode, rdev=(major, minor))

    def trailer(self):
        self._entry("TRAILER!!!", 0)
        self._pad(self.out.tell())


def main():
    if len(sys.argv) != 5:
        die("usage: mkinitramfs.py ROOT INIT ROOTFS_IMG OUT")
    root, init, image, out = sys.argv[1:]
    root = os.path.abspath(root)
    for f in (init, image):
        if not os.path.isfile(f):
            die(f"{f}: not found")

    with open(out, "wb") as o:
        c = Cpio(o)
        for d in ("dev", "proc", "sys", "newroot", "bin", "sbin", "usr/bin", "usr/sbin", "lib", "usr/lib"):
            c.dir(d)
        c.chardev("dev/console", 5, 1)
        c.file("init", init)

        def add(path):
            """Add the image file at PATH (absolute) with what it needs; returns its real path."""
            real = inside(root, path)
            host = root + real
            if not os.path.isfile(host):
                die(f"{path}: not in {root}")
            if real != path:
                c.symlink(path, real)
            if real.strip("/") in c.seen:
                return real
            c.file(real, host, 0o755)
            with open(host, "rb") as f:
                data = f.read()
            if data[:4] != b"\x7fELF":
                return real
            interp, needed = elf_deps(data)
            if interp:
                add(interp)
            for lib in needed:
                for d in LIB_DIRS:
                    cand = f"/{d}/{lib}"
                    if os.path.lexists(root + cand):
                        add(cand)
                        break
                else:
                    die(f"{path}: needs {lib}, not in {root}/{{{','.join(LIB_DIRS)}}}")
            return real

        for prog in PROGRAMS:
            path = next((f"/{d}/{prog}" for d in BIN_DIRS if os.path.lexists(f"{root}/{d}/{prog}")), None)
            if path is None:
                die(f"{prog} not found in {root} (its package must be in the image)")
            real = add(path)
            if prog == "busybox":
                for a in APPLETS:
                    c.symlink(f"/bin/{a}", real)

        c.file("rootfs.img", image, 0o400)
        c.trailer()


if __name__ == "__main__":
    main()
