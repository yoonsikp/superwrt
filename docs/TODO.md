# TODO

## Boot / console (SECURITY.md "Console and boot")

- [ ] The first real sysupgrade on the eMMC box stopped after the GUIDs
      once (stage 2, cause unknown; by hand the same steps worked).
- [ ] On the box: efivarfs mounted (`grep efivarfs /proc/mounts`;
      `kmod-fs-efivarfs` + `/etc/init.d/efivarfs`), LUKS (`cryptsetup
      open`), LVM (incl. a RAID LV) and `mdadm` with the modules (dm-crypt,
      dm-raid, md RAID); `build.sh` reports the built kernel's dm/verity
      symbols as built in.

