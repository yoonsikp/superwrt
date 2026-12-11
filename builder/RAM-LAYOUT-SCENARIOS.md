# RAM layout: what can happen to disks, ZFS and boot

Each scenario: what the code does, and the outcome. **OK**: handled. **GAP**: wrong or unsafe
behaviour in the code as of commit 66da912 (fixed since: "Changes" below). **LIMIT**: inherent, documented.
"Tested" means run in QEMU (OVMF, swtpm); everything else is read from the code.

## Install and first boot

| # | Scenario | What happens | Outcome |
|---|---|---|---|
| 1 | Fresh `dd` install, first boot | p2 empty: pool created, passphrase asked (serial and desktop0) | OK (tested, on serial and on the screen) |
| 2 | Power loss during `zpool create` at first boot | p2 holds a half-written pool: import fails, `blkid` sees `zfs_member`, nothing is created: reboot loop | **GAP**: a fresh install can't recover without a new `dd`. Fixed (change 3) by clearing p2 and starting over (tested: power cuts at the prompt and 1 s after it); since change 17, a pool on p2 that won't import stops the boot instead, and `n` in the overlay menu replaces it |
| 3 | Power loss after the overlay dataset is created with an empty passphrase, before the key file is written | The overlay exists, its random key is lost: every boot asks for a passphrase nobody knows | **GAP**: key must be stored before the dataset is created; fixed (change 4), tested: power cut 1 s after an empty passphrase, the stored key unlocks |
| 4 | Power loss after the passphrase is set, before the build dataset is created | Next boot: asks the passphrase, creates the dataset | OK (tested: power cut 1 s after the passphrase) |
| 5 | Re-`dd` the image over an installed disk | p2 is zeroed by the image: new pool, new passphrase | OK |
| 6 | `dd` the image over a disk whose old p2 was bigger | Old ZFS labels lie beyond the new p2's end; `blkid` of the new p2 sees zeros | OK |
| 7 | `dd` the image onto the second disk of a mirror by mistake | That half is destroyed; the pool runs degraded on the other | OK (recover: `zpool detach`, `add-boot-disk`) |
| 8 | First boot with no serial console and no working display | Prompt can't be answered: boot waits | LIMIT (needs one of them, by design) |
| 9 | First boot with the box's only disk being one the pool should be restored from (the old pool is on a microSD, see #45) | A new, empty pool is created on the new disk; the old one is ignored | **GAP** (see #45) |
| 10 | systemd-stub on the build host too old to set `LoaderDevicePartUUID` | Preinit can't find the boot disk: reboot loop on every box | **GAP**: should be refused when the image is built |

## Every boot

| # | Scenario | What happens | Outcome |
|---|---|---|---|
| 11 | Normal boot, passphrase typed | Unlocks, overlay mounted, settings kept | OK (tested) |
| 12 | Wrong passphrase | `zfs load-key` asks again, endlessly, on both prompts | OK |
| 13 | Forgotten passphrase, nothing stored | Boot waits for ever | LIMIT (encryption) |
| 14 | Key sealed to the TPM, same board | Unlocks unattended | OK (tested) |
| 15 | TPM cleared, replaced, or another board | Unseal fails: asks the passphrase | OK (tested) |
| 16 | Secure Boot turned off, keys or firmware changed (PCR 7 differs) | Unseal fails: asks | OK |
| 17 | No TPM at all | `tpm2_*` fails: asks | OK |
| 18 | Empty-passphrase key file deleted (`<pool>/keystore`) | Asks for a passphrase that never existed | LIMIT (crypto-erase; must be said loudly) |
| 19 | Sealed with a mistyped passphrase (`seal` without a key file) | Unseal gives a wrong key, load fails: asks | OK |
| 20 | Both prompts answered at once | One loads the key, the other fails with "already loaded" and stops | OK |
| 21 | USB keyboard enumerates after the 3 s wait | desktop0's seat has no keyboard (no input hotplug): screen prompt unusable, serial still works | **GAP** (minor): wait for a keyboard, longer |
| 22 | No GPU driver (NVIDIA) | simpledrm: desktop0 works | OK |
| 23 | desktop0 fails to start in preinit | Serial prompt still runs | OK |
| 24 | `efivarfs` or `/dev/zfs` already provided by procd | Tolerated | OK (tested; was a bug) |
| 25 | Boot disk's p2 missing (partition deleted) | No pool: reboot every 120 s | OK (no unconfigured boot); recover from another boot disk or reinstall |
| 26 | Pool member without a PARTUUID | Can't happen on this layout (GPT everywhere, UEFI only) | n/a |
| 27 | A mirror half missing at boot | Imports degraded, boots | OK |
| 28 | The only (striped, `zpool add`) extra device missing | Pool can't import: reboot every 120 s | LIMIT (ZFS needs `-f` for that add) |
| 29 | `zpool upgrade` run, then a fallback to an older build | Older ZFS can't import the pool: fallback build reboot-loops | **GAP**: pool should be created with a `compatibility` feature set |
| 30 | ZFS metadata damaged, single disk | Import fails: reboot loop | LIMIT (single disk; mirror heals) |
| 31 | Checksum errors on one mirror half | ZFS repairs from the other | OK |
| 32 | Two disks with the same ESP GUID (a `dd` clone of a boot disk) | `LoaderDevicePartUUID` matches both: the boot disk (and the pool copy) is picked at random | **GAP**: should stop with a message; fixed (change 5), tested |
| 33 | Another superwrt disk (its own pool) plugged in | Preinit imports only the boot disk's pool; `zfs` (S45) imports the other, locked | OK |
| 34 | Clock wrong, network down | No effect on any of this | OK |

## Firmware (UEFI)

| # | Scenario | What happens | Outcome |
|---|---|---|---|
| 35 | NVRAM reset (boot entries gone) | Firmware boots a disk's default path; `bootorder` remakes the entries | OK (tested) |
| 36 | Firmware reorders `BootOrder` | `bootorder` puts the running build first again | OK |
| 37 | Firmware deletes entries of missing disks | Remade when the disk is back | OK |
| 38 | Firmware ignores `BootNext` | The old build boots; the new build is never tried; next upgrade writes the same disk again | Fixed: reported, disk skipped until it boots (tested with a UKI the firmware can't load) |
| 39 | Firmware without writable NVRAM | `efibootmgr` fails; upgrades still write; boots by firmware default | **GAP** (as #38) |
| 40 | Secure Boot keys reset / only Microsoft keys | UKI refused | LIMIT (re-enrol keys) |
| 41 | UKI corrupted on the first disk in `BootOrder`, Secure Boot on | Firmware refuses it and tries the next entry | OK |
| 42 | UKI or its rootfs corrupted, Secure Boot off | dm-verity or `/init` fails, panic, reboot into the same entry: loop | LIMIT (pick the other disk in the boot menu) |
| 43 | Disk can't be booted by this firmware (microSD reader, some USB) but is a boot disk | Upgrade goes there, `BootNext` fails, old build boots; repeats every upgrade | **GAP**: as #38 |
| 44 | Legacy/CSM boot | UKI can't boot | LIMIT (UEFI only) |

## Disks: add, remove, replace

| # | Scenario | What happens | Outcome |
|---|---|---|---|
| 45 | Pool mirrored to a microSD (or USB stick) the firmware can't boot; the main disk dies | The pool and settings survive on the microSD, but nothing can boot. A new disk with the image gets a new, empty pool (#9) | Fixed: a fresh install takes the surviving pool over and mirrors it onto the new disk (tested: old passphrase and settings, new disk resilvered); then `zpool detach` the dead disk |
| 46 | `add-boot-disk` on a disk the firmware can't boot | It becomes a boot disk; upgrades try it and silently fail (#43) | **GAP** (#38); README should say: data-only mirrors with `zpool attach` |
| 47 | `zpool attach` of a non-boot device (no ESP, or not ours) | Extra mirror; never written by sysupgrade | OK |
| 48 | `add-boot-disk` on a disk already in the pool | Repartitions a live pool member before failing at `zpool attach` | Fixed: restores its ESP only (tested) |
| 49 | `add-boot-disk` on a disk holding other data (another pool, a filesystem) | Erased without asking | **GAP**: refuse disks in use; ask before erasing one with data |
| 50 | `add-boot-disk` on the running boot disk | Refused | OK (tested) |
| 51 | `add-boot-disk` on a too small disk | `sfdisk` fails before anything else | OK |
| 52 | Power loss during `add-boot-disk`, before `zpool attach` | New disk has partitions (and maybe the ESP), isn't in the pool: ignored; rerun works | OK |
| 53 | Power loss during the resilver after `zpool attach` | ZFS resumes it | OK |
| 54 | Boot disk removed for good | Pool degraded; no pruning while degraded; its entry stays, skipped | OK (cleanup: `zpool detach`) |
| 55 | `zpool detach` of a boot disk that stays plugged in | Its ESP and boot entry stay; if the firmware ever boots it: its p2 is no pool member, preinit fails (reboot loop), or with an empty-looking p2 creates a second pool | **GAP**: entries of disks that aren't boot disks must go; preinit must not create a pool outside a first boot |
| 56 | `zpool replace` of a boot disk's p2 with another device | That disk's ESP still boots, but its p2 isn't in the pool any more: as #55 | **GAP** (as #55) |
| 57 | Disks change ports or names | Everything by GUID | OK |
| 58 | A third boot disk | Upgrades rotate (the disk last in `BootOrder`) | OK |
| 59 | Pull the only boot disk while running | Root in RAM keeps running; overlay writes wait; replug: `zfs-resume` | OK (test pending) |
| 60 | Pull a mirror half while running, replug | Stayed REMOVED (no zed) | Fixed: `zfs-resume` brings it back online and resilvers (tested) |
| 61 | Grow p2 and `zpool online -e` | Upgrades compare p1 only | OK |
| 62 | `zpool add` of a single device | ZFS wants `-f`; the device isn't a boot disk | OK / LIMIT (#28) |
| 63 | A boot disk's ESP reformatted or damaged | No UKI: not a boot disk any more, no entry, never written; single disk: unbootable | Fixed: named in the log, `add-boot-disk` restores it (tested) |

## Upgrades (sysupgrade)

| # | Scenario | What happens | Outcome |
|---|---|---|---|
| 64 | Two disks, normal upgrade | Writes the other ESP, `BootNext`, settings to the new dataset; new build becomes default | OK (tested; one disk, in place: tested) |
| 65 | Power loss while writing the other ESP | Running disk untouched; old build boots; the half-written ESP has no UKI (#63) | OK, but **GAP** #63 |
| 66 | Power loss after the ESP and `BootNext` are written, before the settings are copied | The new build boots with an empty overlay: default settings, **no root password** | **GAP**: settings must be in place before p1 and `BootNext` |
| 67 | Settings can't be copied (any error) | Upgrade carries on; new build starts unconfigured | **GAP**: same; must stop before writing |
| 68 | New build panics | `panic=10`, `BootNext` used up: old build | OK (test pending) |
| 69 | New build hangs | Power cycle: old build | OK / LIMIT (watchdog) |
| 70 | New build can't mount the overlay | Reboots after 120 s: old build | OK |
| 71 | New build waits for the passphrase | It's booting; type it | OK |
| 72 | Power loss during the trial boot of the new build | Old build boots (`BootNext` used); it marked the disk `noboot` as if the firmware couldn't boot it | Fixed (#105): tried again at the next reboot, up to 3 times |
| 73 | One disk: power loss while writing its ESP | No bootable build | LIMIT (single disk; README) |
| 74 | Upgrade with a mirror half missing | Writes the running disk in place, without warning | **GAP**: say so before writing |
| 75 | Image of the other layout, or another `-r` | p1 differs: refused, nothing written | OK |
| 76 | Pool almost full | Refused before writing (8 MiB check) | OK |
| 77 | `sysupgrade -n` | New build starts with default settings (no root password) | LIMIT (OpenWrt semantics; README) |
| 78 | Same build again | Target gets the same UKI; settings go into the running build's (mounted) dataset: copy fails | **GAP**: same as #67 |
| 79 | Downgrade to an older build | Works; uses or creates that build's dataset | OK |
| 80 | A boot disk with a foreign ESP in the pool | Never a target | OK (fix b) |
| 81 | sysupgrade's own GPT write interrupted | GPT has a backup copy; worst case the target ESP's GUID is new or old | OK |
| 82 | `efibootmgr` fails after the ESP is written | Upgrade reported done, never tried | **GAP** (#38) |

## Encryption commands

| # | Scenario | What happens | Outcome |
|---|---|---|---|
| 83 | Power loss during `overlay-key passphrase` | `zfs change-key` is atomic; stored keys removed after: stale ones just fail | OK |
| 84 | Power loss during `overlay-key seal` | Key file removed only after sealing | OK |
| 85 | `zfs destroy <pool>/keystore` with an empty passphrase | Overlay unreadable for good | LIMIT (#18) |
| 86 | `zfs change-key` by hand to another key format | Prompt still works for passphrases; raw keys can't be typed | LIMIT |
| 87 | `firstboot`/factory reset tools | Unknown on a ZFS overlay (fstools expects its own overlays) | **test pending** |

## Everyday ZFS commands

| # | Scenario | What happens | Outcome |
|---|---|---|---|
| 88 | `zfs destroy` of the running build's dataset or its parent | Busy: refused | OK |
| 89 | `zpool export` of the overlay pool | Busy: refused | OK |
| 90 | `zpool offline` of a boot disk's member | Degraded; that disk stops being a boot disk until online | OK |
| 91 | `zpool scrub` | Fine | OK |
| 92 | Pool fills up during use | Writes fail; ZFS reserve keeps it deletable | OK |
| 93 | Snapshots of the overlay taken by hand | Kept; pruning destroys old build datasets with `-r` (their snapshots too) | OK |
| 94 | Settings changed after an upgrade, then fallback to the old build | Old build has its old settings | OK (by design) |
| 95 | `apk add` packages | In the build's dataset; gone after an upgrade | LIMIT (README) |
| 96 | Old datasets of builds on no ESP | Pruned at boot when the pool is ONLINE | OK |
| 97 | Pruning while a disk is missing | Skipped | OK |
| 98 | Box moved to another board | Different TPM: asks; boot entries remade | OK |
| 99 | RAM: root (~125 MB) plus ZFS ARC on a 1 GB box | Works; ARC shrinks under pressure | OK |
| 100 | Two boot disks both fail | Nothing to boot; the pool is gone | LIMIT |

## Found by testing

| # | Scenario | What happened | Outcome |
|---|---|---|---|
| 101 | Any RAM-layout sysupgrade | Stage 2's RAM root lacked `tr` and `readlink`: the boot disk wasn't found, nothing was written, and upstream's stage 2 still said "Upgrade completed" | Fixed (copied into stage 2; the failure is said) |
| 102 | Any RAM-layout sysupgrade | `get_partitions` indents its table: the p1 filter emptied it, so the layout check always passed and the settings step failed (nothing written) | Fixed |
| 103 | Passphrase on the screen (first boot) | `/run` doesn't exist in preinit (OpenWrt links it at S10): LXC and the login socket failed | Fixed: the image has `/run -> var/run` (tested: typed in desktop0, booted) |
| 104 | A sway binding on F13-F18 | xkb maps them to XF86Tools/XF86Launch5.. keysyms: `bindsym F14` never fires | Note: bind those keys with `bindcode` (test images only; Ctrl+Alt+0 unchanged) |

## Found in the second review

| # | Scenario | What happened | Outcome |
|---|---|---|---|
| 105 | Power loss, reset or hang during the trial boot | One interruption marked a good build's disk `noboot`: the next upgrade wrote the running disk in place, and the newer build stayed unused until someone picked it in the firmware | Fixed (change 12) (tested: power cut in the trial, retried at the next reboot) |
| 106 | Preinit fails on the boot disk (its p2 unreadable or detached, a clone) while another boot disk is fine | Reboot after 120 s into the same disk, forever: `BootOrder` never moves on | Fixed (change 13) (tested: p2 labels zeroed, booted from the other disk) |
| 107 | Three boot disks, sysupgrade with a build another disk still holds (rollback) | Written to the disk last in `BootOrder`, maybe not the one holding it: two ESPs with one GUID, then #32's stop and #106's loop | Fixed (change 14) (tested with three disks: written to the disk holding it) |
| 108 | sysupgrade with the running image | Its GUID goes to another disk (two ESPs with one GUID), or its settings step mounts the running dataset | Fixed (change 14, 15): written in place, fresh dataset (tested: in place, old files gone, settings kept) |
| 109 | Rollback (sysupgrade with an older build whose dataset is still there), with or without `-n` | That dataset's old upper layer comes back (deleted settings, stale packages), the backup unpacked over it; with `-n` the old state instead of none | Fixed (change 15) (tested: rollback starts from the backup only) |
| 110 | A dead mirror disk replaced (`add-boot-disk` on the new one) | Attached as a third member, the dead one UNAVAIL forever: the pool is never ONLINE, so old datasets are never removed and the small pool fills; the dead disk's boot entry stays | Fixed (change 16) (tested) |

## Known limits (not changed)

| # | Scenario | What happens | Why not changed |
|---|---|---|---|
| 111 | The trial build hangs (no panic) | Stays hung until a power cycle; then it counts as a failed try (#105) | Needs a hardware watchdog: the board's driver and `watchdog` settings, not this layout |
| 112 | Secure Boot off and a corrupted UKI that still loads | dm-verity or `/init` fails, the kernel panics, `panic=10` reboots into the same disk again | `/init` has no `efibootmgr`; with Secure Boot on, the firmware refuses the file and moves on |
| 113 | Forgotten passphrase on a mirrored box, then a fresh `dd` on one disk | The fresh install takes over the other disk's pool and asks its passphrase, forever | Unplug the other disk (or `zpool labelclear` its p2 elsewhere) before the fresh install; a "start over" choice at the prompt would erase data without asking |
| 114 | Serial and screen prompts answered at the same time on the first boot, one empty | The other can win: a stored `keystore/key` that matches nothing is left | Harmless (the next boot asks); `overlay-key passphrase` removes it |
| 115 | Fresh install with another router's pool disk plugged in | Taken over (#9) before any passphrase is asked: `zpool attach` changes that disk's labels | Fresh installs are meant to take over a mirror half; unplug foreign disks first |
| 116 | A boot disk missing (pool DEGRADED) during a sysupgrade | The upgrade goes to another present boot disk; with none, the running disk in place (said) | A missing disk can't be written; plug it back first for the A/B path |
| 117 | Pool DEGRADED for long (a mirror half left out) | Datasets of old builds aren't removed (that needs every boot disk's ESP to be read) | Bring the disk back, or `zpool detach` it |
| 118 | The new build boots but is wrong (e.g. no network) | It's the default from then on | Roll back: `efibootmgr -n <the previous build's entry>` and `reboot` (that build then becomes the default; its settings are those from before the upgrade) |
| 119 | Firmware or Secure Boot keys updated (PCR 7 changes) | TPM unseal fails: every boot asks for the passphrase | Run `overlay-key seal` again after such an update |
| 120 | Factory reset (`firstboot`, reset button) | fstools doesn't know a ZFS overlay; not tested | To reset: destroy the build's dataset (`zfs destroy -r <pool>/overlay/build-...`) and reboot, or a fresh `dd` |
| 121 | Power loss while the only boot disk's ESP is written in place | Unbootable (documented since the start) | A second boot disk avoids it; two UKIs on one ESP would be a larger change |

## Changes (from the GAPs above)

1. **Settings before boot** (#66, #67, #78): the RAM layout puts the settings backup into the new
   build's dataset before it writes p1 or sets `BootNext`, and writes nothing if that fails.
2. **Upgrades that never boot are reported** (#38, #39, #43, #46, #82): sysupgrade records the
   trial (`org.openwrt:trial` on the pool); at the next boot `bootorder` compares it with the
   build that booted. If the trial didn't boot, that disk is marked (`org.openwrt:noboot`), a
   warning goes to the log and the console, and further upgrades skip it (written in place
   instead, with that said). A later successful boot from that disk clears the mark.
3. **Pool creation only on a fresh install** (#2, #9, #45, #55, #56): the image's ESP carries
   `fresh-install`. Only with it may preinit create a pool (on a p2 with no pool label: a pool
   there that won't import stops the boot, change 17). With it, if exactly one other pool named `openwrt-overlay` can be
   imported (the surviving mirror half: microSD, USB), preinit takes that pool over and
   attaches the new disk's p2 to it. The file is deleted once the overlay is mounted.
4. **Key stored before the dataset** (#3): empty passphrase: the key file is written and synced
   first.
5. **Clones** (#32): two partitions with the booted ESP's GUID: stop with a message.
6. **`add-boot-disk`** (#48, #49, #63): a disk whose p2 is already in the pool gets only its ESP
   restored (repair); a disk in use otherwise is refused; a disk with data asks for its name.
7. **Warnings** (#63, #74): `bootorder` names pool disks whose ESP has no UKI; sysupgrade says
   when it writes the running disk in place.
8. **Stale boot entries** (#55): `bootorder` deletes `openwrt-uki` entries for present disks
   that aren't boot disks.
9. **`compatibility` feature set** (#29): pools are created with OpenZFS's `openzfs-2.4`
   set, so `zpool upgrade` can't enable features older builds lack.
10. **Build-time check** (#10): `mkdisk.sh -L ram` refuses a systemd stub without
    `LoaderDevicePartUUID`.
11. **Keyboard wait** (#21): preinit waits up to 10 s for a keyboard before starting desktop0.
12. **Trials retry themselves** (#105): sysupgrade sets `org.openwrt:trial=<ESP>:1`; the new
    build's preinit adds `:started` once it has imported the pool. If it doesn't finish booting,
    `bootorder` on the previous build sets `BootNext` to it again (3 tries). After 3 tries a
    trial that never started is a disk the firmware doesn't boot: marked `noboot` as before
    (cleared when it boots). One that started but never finished is reported and nothing is
    marked: the next upgrade, with another build, goes to that disk as usual.
13. **Preinit failure moves to the next boot disk** (#106): before its 120 s reboot, preinit
    sets `BootNext` to the next `openwrt-uki` entry in `BootOrder` (if any).
14. **One ESP GUID, one disk** (#107, #108): sysupgrade writes the boot disk that already has
    the image's ESP GUID (in place if that's the running one), else the usual other disk.
15. **Fresh dataset per upgrade** (#108, #109): an existing dataset of the image's build is
    renamed `build-...-old` (removed by `bootorder` once all boot disks are there) and a new one
    gets the settings backup (none with `-n`).
16. **`add-boot-disk` replaces a missing member** (#110): asks to `zpool replace` an UNAVAIL,
    FAULTED, REMOVED or OFFLINE member (default yes; no: attach, as before). `bootorder` deletes
    `openwrt-uki` entries of absent disks once the pool is ONLINE (every member present).
17. **A pool on p2 is never cleared by preinit** (#2): one that won't import stops the boot (120 s,
    reboot, tried again), even with `fresh-install`: a half-made pool and a real one that fails to
    import (damaged, newer features, an I/O error) can't be told apart there. The overlay menu,
    shown at every boot for now, replaces it only when asked: `n` (fresh install, confirmed).
