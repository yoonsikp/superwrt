# When a pool's disk goes away: what happens, what to do

A pool on removable storage (an SD card, a USB disk) will see its disk
vanish: pulled, knocked loose, or a slot that drops the card by itself.
This page goes through each case: what you notice, what the box does on its
own, and what's left to you. How the pieces work is in [README.md](README.md)
("Pulled disks").

> **Status:** OpenZFS 2.4.5. Patches 102 to 104 are checked against its
> source (104 also built and run under `ztest`), the hotplug scripts tested
> in a BusyBox shell with stand-ins for `zpool` and `blkid`. Patch 105 and
> the card-reader part of `90-zfs-resume` are tested in QEMU with emulated
> USB card readers. None of it yet on hardware. See
> [Checking it on the box](#checking-it-on-the-box).

## At a glance

| What happened | What you notice | What the box does | Your part |
|---|---|---|---|
| Card pulled while something writes, put back | everything on the pool freezes, then carries on | resumes the pool 2 s after it's back | nothing |
| Card pulled while idle, put back | nothing, then errors in `zpool status` | reopens the pool's disk 2 s after it's back | look at `zpool status -v`, then `zpool clear` |
| Card drops out and back several times (loose contact) | short freezes | one action, 2 s after the last return | check the card (scrub) |
| Card pulled and never put back | everything on the pool stays frozen | nothing (it waits) | `reboot -f` |
| All disks of a multi-disk pool gone, some back | the pool carries on, maybe read errors until the rest are back | resumes once each mirror/raidz has enough disks back | nothing; scrub after |
| Disk imported and written on another machine, put back | the pool doesn't come back | refuses the disk, logs it | decide after a reboot |
| Card swapped in a card reader, the same card back | a short freeze at most | reopens (and resumes) the pool at once | nothing |
| Another card put into a pool's card reader | the pool freezes (one disk) or degrades (mirror) | writes nothing to that card, logs it | put the pool's card back |
| Box boots | — | nothing extra | — |
| A USB stick without ZFS plugged in | — | nothing | — |

## The pieces

| Piece | Job |
|---|---|
| `failmode=wait` (pool property) | while a pool can't write, it waits instead of failing: programs freeze, nothing is lost or half-written |
| `20-by-partuuid` (hotplug) | keeps `/dev/disk/by-partuuid/<PARTUUID>` pointing at each partition, so a disk is found again under a new name (`sdb` → `sdc`); remembers which disks went away. Reads nothing from the disk: the kernel's event carries the PARTUUID (kernel patch `patches/0004`). |
| `90-zfs-resume` (hotplug) | when a pool's disk is back: brings the pool back (`zpool clear` or `zpool reopen`); ZFS decides whether enough disks are back |
| patch 101 | `zpool clear` on a suspended pool reopens its disks (else it would retry on the dead device) |
| patch 102 | `zpool clear` fails at once while not enough disks are back (else it hangs forever) |
| patch 103 | a disk written by another machine meanwhile isn't taken back (else two histories mix on it) |
| patch 104 | `zpool` commands don't read the pool's disks for its stats (else, with a disk gone, one hangs and every later one, `zpool clear` too, waits for it: only a reboot helps) |
| patch 105 | before each transaction group, every disk must still hold one of the pool's uberblocks; a disk whose medium changed is taken out before anything is written to it (else a card swapped in a card reader gets the pool's writes). Off upstream, on here (`zfs_vdev_verify_uberblock=1`) |

## One disk (the SD card)

### Pulled while something writes, then put back

```
card out ──► writes can't land ──► pool SUSPENDED, everything on it freezes
card in  ──► 2 s quiet ──► zpool clear ──► pool ONLINE, frozen programs carry on
```

- Nothing is lost: the writes waited in memory.
- Log: `pool card: zpool clear done (mmcblk1p1, PARTUUID …, back); check zpool status -v card for errors`

### Pulled while idle, then put back

ZFS doesn't notice a disk that's gone while nothing is read or written. A
pulled disk returns "no such device" errors, and only plain I/O errors make
ZFS check, so the pool stays `ONLINE` on a device that no longer exists, and
errors pile up while it says `ONLINE`.

```
card out ──► pool still "ONLINE" on the dead device (errors count up)
card in  ──► 2 s quiet ──► zpool reopen -n ──► pool on the card again
```

- Log: `pool card: zpool reopen -n done (…); check zpool status -v card for errors`
- Then: `zpool status -v card` (any damaged files listed?), and
  `zpool clear card` once you've looked, to reset the error counters.

### The card keeps dropping out (loose contact, worn card)

Each return restarts a 2-second timer; the pool is only touched 2 s after
the card has stopped coming and going. A removal within those 2 s cancels
it. One action, however much it flaps.

If the card dropped out by itself (no hand on it), check it once it's back:
`zpool scrub card`.

### Pulled and not put back

Everything on the pool stays frozen: programs, `ls /srv/lxc`, desktops that
live there. That's `failmode=wait` protecting the data.

- `zpool clear card` now fails at once ("no such device or address") rather
  than hanging (patch 102).
- To get the box back without the card: `reboot -f`. A normal reboot hangs
  trying to stop what's frozen. Don't run `sync` first: it hangs on the
  pool too.
- After the reboot, with the card in: `zpool import card` (if it wasn't
  imported at boot), `zpool status -v card`, `zpool scrub card`. Only the
  last few seconds of writes before the pull can be missing.

### "`zpool status` hangs"

With a pool suspended, `zpool status` can wait until the pool is back: it
reads the pool's properties (and with `-v` its list of damaged files)
from the pool's disks. That doesn't block anything else: with patch 104,
`zpool clear` and `zpool reopen` (yours, and the box's) still work, and the
waiting `zpool status` finishes once the pool is resumed. Commands that
never wait:

| To see | Hang-free command |
|---|---|
| a pool's state (`ONLINE`, `SUSPENDED`, …) | `cat /proc/spl/kstat/zfs/card/state` |
| what the box did, and why | `logread \| grep zfs` |
| what's stuck | `for f in /proc/[0-9]*/stat; do read -r l < "$f" && set -- $l && [ "$3" = D ] && echo "$1 $2"; done` |

`ps` can hang too (it reads the command line of stuck processes).
Processes stuck in state `D` can't be killed; a resume or a reboot frees
them.

## Several disks (mirrors, raidz)

The box asks ZFS (`zpool clear`, `zpool reopen`) each time a disk is back,
and ZFS looks at each **group** of the pool: each mirror, raidz or single
disk, special and dedup groups too (cache, spares and logs don't count).
It carries on as soon as every group has **enough disks back to hold its
data**:

| Group | Enough |
|---|---|
| mirror | 1 disk |
| raidz1 / raidz2 / raidz3 | all but 1 / 2 / 3 |
| single disk | that disk |

If a group is short, the pool stays suspended (or shows `UNAVAIL`), the
log says so, and the next disk back tries again:
`pool tank: zpool clear: still SUSPENDED (sdb1, PARTUUID …, back); not every mirror, raidz or single disk is back (zpool status tank)`.
`zpool status tank` shows which disks are missing.

**Why that's safe:** ZFS records, for each disk, every write that disk
missed (a pulled disk, a failing one, one still being filled). When the
others come back, it copies exactly those to them (resilver). Nothing is
overwritten or mixed up, whichever disks come back first.

**What it can cost:** if the disks that came back first are the ones that
left first, they lack the last writes before the others left. Until the
rest are back:

- **read errors:** a file written in that window can't be read
  ("Input/output error"; listed by `zpool status -v`). Its data is on the
  disks still out, and reads fine once they're back; `zpool scrub` then
  clears the list.
- **a refreeze:** if ZFS itself needs one of those blocks (pool metadata),
  the pool suspends again until the rest are back, and the box resumes it
  then.

Disks that left together (a hub or enclosure unplugged) have the same
data: no errors either way.

| Pool | Sequence | What the box does |
|---|---|---|
| 2-way mirror | 2 → 1 | nothing (runs degraded, normal ZFS) |
| | 2 → 1 → 2 | reopens; the returning disk is resilvered from the one that stayed |
| | 2 → 0 → 1 | resumes / reopens with the one; the other is resilvered when back |
| 3-way mirror | 3 → 1 → 2 → 3 | reopens each time |
| | 3 → 0 → 1 → 2 → 3 | resumes with the first, reopens for each next |
| raidz1 of 3 | 3 → 1 → 2 | reopens with 2 of 3 |
| | 3 → 0 → 1 | waits: 1 of 3 can't hold a raidz1's data (an idle pool shows `UNAVAIL` until 2 are back) |
| raidz2 of 4 | 4 → 2 → 3 | reopens: 2 of 4 is enough |
| 2 mirrors striped (mirror-0, mirror-1) | mirror-0 fully out, one of its disks back | reopens: mirror-0 has one |
| | both fully out, a disk of mirror-0 back | waits for a disk of mirror-1 |
| mirror + a single disk | the single disk out, a mirror disk out and back | waits for the single disk: it's its group's only copy |
| any | another disk pulled while one's return is being handled | ZFS checks when the box acts: not enough left, so it waits |
| any | a cache, spare or log device missing | doesn't count; acts on the data disks |

**When it waits and a disk won't come back** (dead for good): that group
can't hold its data without it, so the pool can't carry on; neither the
box nor `zpool clear` can change that. Your options are the usual ZFS
ones: get the disk working again (a different port, cable or reader), or
restore that data from a backup.

A single-disk pool never waits this way: its one disk is all of its disks.

### Pulled again while resilvering

A disk that comes back is brought up to date (resilvered) from the others.
If a disk is pulled before that finishes, nothing is lost. Each disk has
its own list of what it's missing, and ZFS only empties that list once a
resilver has finished while the disk was there for all of it.

Example: a 2-way mirror; `a` stayed, `b` came back and is resilvering from `a`.

**The resilvering disk (`b`) is pulled again**

```
a ██████████ complete
b ████░░░░░░ 40% … pulled
```

- `a` has everything; the pool carries on, degraded.
- The resilver ends "with errors", and `b` is still marked as missing data.
- `b` back → the box reopens → ZFS starts a new resilver
  for `b`. If another is still running, it restarts (under 10% done) or
  follows it.
- Cost: the new resilver copies `b`'s missing data from the start again.
  Time, not data.
- If `b` was the new disk of a `zpool replace`, the replace stays open, and
  the old disk is only detached after a complete resilver.

**The only complete disk (`a`) is pulled**

```
a ██████████ complete … pulled
b ████░░░░░░ 40%
```

- `b` serves what it already has and takes new writes; the pool usually
  stays up, degraded.
- Reading a block `b` doesn't have yet fails. Programs get I/O errors, and
  `zpool status -v` lists "permanent errors", which last only while `a` is
  out. If one of those blocks is the pool's own metadata, the pool
  suspends: everything freezes until `a` is back.
- `a` back → the box reopens (or resumes, if it suspended) → one resilver
  fixes both ways: `a` gets the new writes, `b` the rest of the old data.
  The pool never forked, so nothing conflicts.
- Then `zpool scrub` to clear the error list.

## Card readers

A USB card reader (or a USB floppy drive) stays plugged in when its card is
pulled: only the medium changes. The kernel keeps the card's partitions as
long as ZFS holds one open, so no partition event comes, and the pool's
writes would go, at the same offsets, to whatever card is in the reader.

Two things stop that before patch 105 is even needed. ZFS's own reads and
writes fail while the card is out or right after another goes in (the
reader reports the change), and ZFS stops using the disk. And readers are
asked every 500 ms whether their card changed (`files-boot`'s
`01-media-poll`, in every image; fstools' default is 2 s): a card out for
at least that long is seen as gone, the pool is reopened on the empty
reader, and ZFS writes nothing to the next card until its label has been
checked. In QEMU, with patch 105 off and a
program writing with `fsync` 5 times a second, a foreign card put in after
0.5 to 1.5 s stayed untouched.

| What happened | What the box does |
|---|---|
| Card out and back in (the same card) | the reader reports the change; `90-zfs-resume` runs `zpool reopen -n` on the pools using that reader at once, and `zpool clear` if one is suspended. Log: `medium changed in sdb, zpool reopen -n: ONLINE` |
| Another card in (no ZFS, or another pool's) | patch 105, before the next transaction group: that disk is taken out, nothing is written to the card. Kernel log: `medium changed (none of the pool's uberblocks, …): taken out before writing`. One disk: the pool freezes (`SUSPENDED`); a mirror half: the pool carries on, WRITE errors on that half, and `UNAVAIL` once `90-zfs-resume` has reopened it |
| The pool's card back after that | `90-zfs-resume` reopens and resumes the pool; a mirror half resilvers |
| A reader that doesn't report changes | patch 105 still takes another card out; nothing triggers `90-zfs-resume`, so `zpool clear <pool>` by hand once the pool's card is back |

Until the pool's card is back, its error counters show what was refused;
`zpool clear` resets them once you've looked. Writes outside a transaction
group can still reach another card before the check: see
[Limits](#limits).

## A disk that visited another machine

The dangerous case: the pool is still imported here (frozen or idle), its
disk is taken out, used on another machine, and put back. That machine
wrote into space this pool thinks is free, may have reused blocks this pool
still points to, and wrote its own pointers with the same numbers this pool
will use. Taking the disk back would mix two histories on one disk.

| On the other machine | Result |
|---|---|
| `zpool import card` | refused there: "last accessed by another system" (superwrt's `/etc/hostid` is random from first boot) |
| `zpool import -o readonly=on card` | fine: nothing is written, the disk comes back unchanged |
| `zpool import -f card`, used, put back | **refused here** (patch 103): kernel log `pool 'card': … was written by another system (label hostid …, txg …; this pool is at txg …): not reopened`. The pool stays as it was. |

**After a refused disk, the box reboots** (`reboot -f`, the pool was
frozen). At boot:

| How the other machine left the disk | At boot here | You get |
|---|---|---|
| exported (`zpool export card`) | imported normally | the other machine's state |
| pulled while imported | refused: "last accessed by another system" | `zpool import -f card` gives the other machine's state |
| multi-disk pool, only some of its disks went there | (either of the above) | no clear answer: two histories of one pool. The import trusts the disk with the newest transaction, and the other disks' data shows up as checksum errors and gets "repaired" over, so either side's work can be lost. Import the disks that went there alone, read-only (`zpool import -o readonly=on`), copy off what you need, then decide. |

In the first two rows (a single disk, or all of a pool's disks) the pool
is consistent: this pool's history up to the pull, then the other
machine's changes. Lost: only what this box still held in
memory when the disk was pulled.

**Two boxes with the same `/etc/hostid`** (one flashed from a backup of the
other) are the one gap: to ZFS they're the same machine, so neither the
import check nor patch 103's hostid check tells them apart. Patch 103's
second check (the disk must not be ahead of this pool, one transaction
group of slack) still catches most cases; it can miss a session of a few
seconds whose card was pulled without exporting. Damage then: the other
box's few seconds are lost, and until this box has written past them a
reboot may need `zpool import -F` (rewinds to this box's state, intact).
Avoid it: after cloning an install, delete `/etc/hostid` on the copy; its
first boot makes a new one.

**Best practice either way:** `zpool export card` before taking the disk
elsewhere (needs the pool healthy), or import read-only there.

## Boot and everyday events

- **Booting:** every disk is "added" again at boot. That isn't a return:
  no disk went away, so no pool is touched.
- **A pool's disk plugged in after boot** (a pool that isn't imported):
  not imported automatically, only at boot. By hand: `zpool import
  <pool>`, or `/etc/init.d/zfs restart` (imports and mounts what
  `/etc/config/zfs` lists).
- **A disk added to a pool after boot as `/dev/sdX`** (`zpool attach`,
  `add`, `replace`): ZFS knows it by that name, which can point at another
  device after a re-plug, so it isn't found again under a new name. Point
  it at its link once (README "Pulled disks"): `zpool set
  path=/dev/disk/by-partuuid/<PARTUUID> <pool> sdX1`.
- **A copy of a disk (`dd`, or one image on two cards) next to the
  original:** both have the same PARTUUID. The link stays on the one that
  was there first, logged: `duplicate PARTUUID …: sdc1 and sdb1; … stays on
  sdb1`. Pull the original and the copy is *not* used in its place (it may
  be older: ZFS wouldn't know); plug the copy in again to use it.
- **Partition table re-reads, other USB sticks, SD cards without ZFS:**
  ignored.
- **A disk of another pool with the same name** (an old card also called
  `card`) can make the box reopen your `card`: harmless, ZFS checks every
  disk's label and never takes a disk of another pool.
- **Hotplug never waits on a disk:** OpenWrt handles device events one at
  a time for the whole system (USB, network, buttons). `20-by-partuuid`
  reads nothing from the disk, and `90-zfs-resume` does its one disk read
  and its `zpool` commands in the background, so a card that stops
  answering can't hold up anything else.

## What ZFS's status means here

- **`ONLINE` doesn't mean healthy.** It means the disk could be opened the
  last time ZFS checked. Error counts never change a disk's state by
  themselves; that rule ("10 errors in 10 minutes: faulted") lives in
  ZED, ZFS's event daemon, which this package doesn't run. Read the READ,
  WRITE and CKSUM columns: anything but 0 means something happened since
  the last `zpool clear`.
- **`SUSPENDED`** (shown at the pool level): writes are waiting for the
  disk. Everything using the pool is frozen.
- **`zpool clear`** resets the error counters and resumes a suspended pool.
  On an `ONLINE` pool it doesn't replace a dead device, and it erases the
  evidence; look at `zpool status -v` first.
- **`zpool reopen`** closes and reopens a pool's disks; it doesn't resume a
  suspended pool. `-n` keeps a running scrub going.

## Commands you'll want

| For | Command |
|---|---|
| pool state, never hangs | `cat /proc/spl/kstat/zfs/<pool>/state` |
| what the box did | `logread \| grep zfs` |
| errors and damaged files | `zpool status -v <pool>` |
| synchronous writes (ZIL) so far | `grep zil_commit_count /proc/spl/kstat/zfs/zil` (per dataset: `/proc/spl/kstat/zfs/<pool>/objset-*`) |
| check every block | `zpool scrub <pool>` |
| reset the error counters (after looking) | `zpool clear <pool>` |
| before taking a disk out | `zpool export <pool>` |
| using the disk on another machine safely | `zpool import -o readonly=on <pool>` |
| errors instead of freezing (not for desktops' data) | `zpool set failmode=continue <pool>` |
| out of a frozen pool | `reboot -f` (no `sync`) |
| a pool that won't import after a mess | `zpool import -F <pool>` (rewinds a few transaction groups; loses the newest) |

## How 90-zfs-resume decides

For the curious; `files/zfs-resume.hotplug` follows these steps, one
comment line each.

1. **On the event, nothing slow.** A `remove` cancels that partition's
   pending timer. An `add` (re)starts it: a new random token in
   `/var/run/zfs-resume/dev.<partition>`; an older timer that finds a newer
   token (or none) does nothing. The file stays after its timer is done:
   deleting it could delete a newer add's token. No disk reads and no `zpool` here:
   OpenWrt runs hotplug scripts one at a time for the whole system, and a
   card that stops answering mid-read would hold up every later event.
   The event carries the partition's name (`mmcblk1p1`) and PARTUUID.
2. **2 s after the last add** (a flapping card gives one action), in the
   background:
   - **Which pool:** one `blkid` reads the pool's name from the
     partition's ZFS label. That's data from the disk, so it's checked
     (plain characters, starting with a letter) and never evaluated; the
     pool must be imported. The partition's name must still carry the
     event's PARTUUID (by then the name could be another disk's).
   - **Anything to do:** a suspended pool, yes. An `ONLINE` one only if
     `20-by-partuuid` saw this disk leave (`gone.<PARTUUID>`): a pulled
     disk gives "no such device", and ZFS only checks for removal on plain
     I/O errors, so it may still be using the dead device while showing
     `ONLINE`. Not for an add without a remove before it (boot's replayed
     adds, a partition table re-read): reopening a healthy pool pauses its
     I/O for nothing, and a reopen that fails marks the disk unusable.
3. **Marker set aside:** the partition's `gone.<PARTUUID>` is renamed
   `held.<PARTUUID>`, then its presence is checked: one pulled from then on
   gets a new `gone.*` from `20-by-partuuid`, which this job never
   touches; one already gone again (the kernel removes its device node
   before its event) gets its marker back, and nothing is done. A
   `held.*` left by a job that was killed is given back when that
   partition's next job starts.
4. **ZFS decides:** `zpool clear` a suspended pool (it reopens its disks
   and resumes, patches 101 and 102; it refuses until every mirror, raidz
   and single disk can write again), or `zpool reopen -n` an `ONLINE` one
   (`-n` keeps a running scrub going), and read its state after: `ONLINE`
   or `DEGRADED` is done, `UNAVAIL` means not enough disks yet. Each
   partition that comes back does this on its own; several disks back at
   once (a hub) give one command each, which ZFS runs one after another.
5. **Done:** the marker is dropped (the partition is in use again).
   **Not yet** (or it left again meanwhile): the marker goes back, and
   the next disk back tries again.

## Limits

- **A pool holding the root filesystem** can't be rescued by any of this:
  with it frozen, `hotplug-call`, `sh`, `blkid` and `zpool` can't be loaded
  from it. Not a superwrt setup (its root is the verified erofs image); a
  root pool belongs on disks that don't drop out, mirrored.
- **Two machines with the same `/etc/hostid`:** see above.
- **A new hostid** (a factory reset, `sysupgrade -n`, `zgenhostid -f`):
  pools aren't exported at shutdown, so at the next boot every pool is
  refused ("previously in use from another system") and nothing in
  `/etc/config/zfs` is mounted: `zpool import -f <pool>` once each, then
  `/etc/init.d/zfs restart`. Changed while pools are imported, patch 103
  refuses every disk that comes back (its labels carry the old hostid)
  until the pool is imported again. README "Upgrades".
- **No warning when a disk leaves an idle pool:** it still says `ONLINE`
  until it's back (and reopened) or something reads it.
- **A failed resume isn't retried** until the next disk's return; it's
  logged (`zpool clear: still SUSPENDED`). The pool stays suspended: `zpool clear
  <pool>` by hand once its disk is back, or `reboot -f`.
- **A card swapped faster than the 500 ms poll, while the pool is idle:**
  with no I/O until the next poll, that poll clears the reader's change
  report and only then starts `90-zfs-resume`. Until its `zpool reopen`
  reaches ZFS (the hotplug scripts' delay, not yet measured; likely tenths
  of a second), writes go to the new card. Transaction groups are checked by
  patch 105 first; writes between them aren't: the ZIL (`fsync`, `O_SYNC`,
  zvol flushes such as ext4 or a VM disk on a zvol). How many there are:
  `zil_commit_count` in `/proc/spl/kstat/zfs/zil`. The pool itself isn't
  damaged; the swapped-in card is.
- **A reader that doesn't report changes:** no failed I/O and no event, so
  those writes reach a swapped-in card until the next transaction group
  (`zfs_txg_timeout`, 5 s), which patch 105 then refuses. In QEMU, `fsync`ed
  writes to a zvol put 8 KiB on another card; at most it's what the card
  can write in 5 s. The rest of a group whose check passed just before a
  swap goes to the new card too.
- **`multihost=on` heartbeats** (off by default, not used here) are another
  write between transaction groups: one uberblock slot about every second,
  so one may land on a swapped-in card before the check. Once the card is
  taken out, the heartbeat skips it.
- **An older copy of the pool's card** (a `dd` image from earlier) put back
  isn't caught: it holds the pool's own uberblocks. ZFS reads the missing
  newer blocks as checksum errors (a mirror repairs them from its other
  half).
- **Stale disks back first:** after a full outage the box resumes as soon
  as each group has enough disks, even if those left first; files written
  in the last moments before the rest left read as errors (or the pool
  freezes again) until the rest are back.

## Checking it on the box

After a build with patches 0004 (kernel) and 102 to 105 and the current
scripts:

| Test | Expected |
|---|---|
| `grep PARTUUID /sys/class/block/<partition>/uevent` | `PARTUUID=…` (kernel patch 0004 in) |
| card out while writing, `zpool status card` in one shell, `zpool clear card` in another | the clear fails at once ("no such device or address"), not stuck behind the status |
| card out while writing, `zpool clear card` | fails at once ("no such device or address"), no hang |
| card out while writing, back in | `logread`: `zpool clear done`; state `ONLINE` |
| card out while idle, back in | `logread`: `zpool reopen -n done` |
| plain reboot | no `zpool clear` / `zpool reopen` line |
| card imported with `-f` on another machine, written, exported, back in | kernel log: `was written by another system`; pool unchanged |
| `cat /sys/module/zfs/parameters/zfs_vdev_verify_uberblock` | `1` (patch 105 on) |
| `cat /sys/block/sdX/events_poll_msecs` (a card reader) | `500` |
| card reader: the pool's card out and in again | `logread`: `medium changed in sdX, zpool reopen -n`; state `ONLINE` |
| card reader: another card in, then write to the pool | kernel log: `taken out before writing`; the other card unchanged |
