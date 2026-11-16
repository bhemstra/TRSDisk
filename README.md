# TRSDisk

A Mac app for TRS-80 virtual floppies and hard disks, in the spirit of
TRSTOOLS. It creates, opens, shows and edits LS-DOS 6 / LDOS disks in DMK
format; JV3 images and HDV hard disks can be opened and edited too.


<img width="1012" height="624" alt="Scherm­afbeelding 2026-10-28 om 14 09 53" src="https://github.com/user-attachments/assets/b56afe09-5433-4d65-ae52-f0eb3dc34ddc" />

<img width="979" height="624" alt="Scherm­afbeelding 2026-10-28 om 14 10 17" src="https://github.com/user-attachments/assets/bf4686fa-3b03-4e12-8902-1b5b1a2f38a1" />

<img width="1012" height="624" alt="Scherm­afbeelding 2026-10-28 om 14 10 05" src="https://github.com/user-attachments/assets/024640dd-f515-44e3-9f10-946f41fe904d" />


- **TRSDOS:** TRSDOS 2.3 (Model I) disks share the LDOS layout and work like
  any other. TRSDOS 1.3 (Model III) disks, with 48 byte directory entries,
  can be read and written too (adding, replacing, removing, renaming,
  attributes, disk name). New Disk (or `dmktool new13`) creates an empty
  TRSDOS 1.3 data disk laid out byte for byte as its FORMAT does, apart
  from the boot sector, which shows "Not a SYSTEM Disk" with code of its
  own; the master password is PASSWORD.
- **NEWDOS/80:** version 2 disks (and version 1 in single density) are read
  and written: space in lumps of 2-8 granules, the layout found from boot
  byte 2 and the HIT, starting with the disk's own PDRIVE table. Disk Info
  shows the PDRIVE settings; a disk whose layout can't be proven (its table
  disagrees on GPL, SPT or track 0, or more than 96 lumps without a table)
  is left unchanged. Checked with NEWDOS/80 2.5 in trs80gp (DIR, LIST and
  DIRCHECK on a disk TRSDisk wrote). After Lawrence Kesteloot's notes in
  github.com/lkesteloot/trs80 (MIT License).
- **Help:** Help > TRSDisk Help (⌘?) opens a short guide at trs80.nl/software/TRSDisk/help/ (source: `Scripts/Help.md`).
- **Start:** a welcome window with New Disk, Open Disk and the recently
  opened images.
- **Hard disks:** HDV images as used by trs80gp, xtrs, sdltrs and FreHD
  (`hard4-0`, `.hdv`). The LS-DOS/LDOS partitions are found from their boot
  sectors and GATs (with or without the media data block, split by cylinder
  or by head, also with two physical cylinders per logical one); a picker
  in the sidebar chooses one. Images that end early grow when written.
  trs80gp's Model II hard disks (`hard2-0`, 512 byte sectors of which
  LS-DOS uses 256, no boot sector, media data block `03 '631'`) work too.
  Undo keeps 10 steps for a hard disk, since every step is a whole image.
  Creating a new hard disk image is not supported yet.
- **8" disks:** Model II/12/16 disks of LS-DOS 6.3.1 (77 tracks, 30 sectors
  of 256 bytes, one or two sides), including system disks with their
  single density boot track.

- **Files:** directory with size, date, attributes and protection. Drag
  files in from the Finder to add them, and drag rows out to the Finder to
  copy them. Export and Add have a text option that converts between CR and
  LF line endings. Rename and Delete are in the right-click menu, and Undo
  works for every change.
- **Inspector:** extents, date, attributes (System, Invisible, protection)
  and a text or hex preview.
- **Allocation:** the GAT as a map; click a granule to select its file.
- **Sectors:** hex view of every sector, with GAT, HIT and directory labelled
  and CRC errors flagged.
- **Disk Info:** geometry, free space, disk name, and a consistency check
  (HIT, GAT, double allocation, CRCs).
- **New disk:** File > New asks for 5¼" (35/40/80 tracks) or 8" (77
  tracks) and one or two sides, and creates a data disk exactly as LS-DOS
  6.3.1 FORMAT does (GAT, HIT, BOOT/SYS, DIR/SYS, Media Data Block,
  interleave; for 8" also the track skew, checked byte for byte against
  disks formatted in trs80gp).

## Building (Command Line Tools are enough, no Xcode)

```
Scripts/make-app.sh             # dist/TRSDisk.app, dist/dmktool (and dist/dmkfs)
Scripts/make-app.sh --install   # also copies the app to ~/Applications
swift run diskkit-tests         # tests (uses the images in ../TRS80_LSDOS631L)
# more tests on images of your own: TRSDISK_HARDDISKS=hd1:hd2 (HDV) and
# TRSDISK_M2REF=folder (8" disks formatted in trs80gp, see the test source)
```

Without Xcode the script builds against the macOS 26 SDK: in the macOS 27
SDK, SwiftUI's `@State` is a macro whose plugin ships only with Xcode. The
build products go to `~/Library/Caches/TRSDisk-build`, outside iCloud Drive.

The app is signed ad hoc. The first time, open it with right-click > Open.

## dmktool

```
dmktool ls    DISK.DSK
dmktool get   DISK.DSK FILE/EXT [output]
dmktool put   DISK.DSK hostfile [FILE/EXT]
dmktool rm    DISK.DSK FILE/EXT
dmktool new   DISK.DSK 40 1 [NAME]     # 77 cylinders: an 8" Model II disk
dmktool check DISK.DSK
dmktool fix   DISK.DSK
```

`fix` gives the sectors of DIR/SYS the F8 data mark that LS-DOS needs
("GAT read error" otherwise). Disks made with `new` or File > New before
October 28, 2026 lack it.

## dmkfs

Mounts a disk image as a volume in the Finder, through
[FUSE-T](https://www.fuse-t.org) (no kernel extension). `make-app.sh`
builds it when FUSE-T is installed.

```
dmkfs [-r] [-f] [-d] DISK.DSK MOUNTPOINT
umount MOUNTPOINT
```

- Files appear as `NAME.EXT`; names are matched without regard to case.
  New names must be valid LS-DOS names (8.3, letters and digits, starting
  with a letter), otherwise you get "Invalid argument".
- A changed file is written to the image as soon as it is saved or closed.
  Each change rewrites the whole image file. Attributes, protection, LRL
  and the update password of a file stay as they were.
- When a file does not fit, nothing of it stays on the disk: a new file
  disappears again, an existing one keeps what it had. A new file goes on
  the disk once it has data (the Finder creates the file before it finds
  out that it does not fit); until then, and if it stays empty, it is only
  in memory and gone after unmounting.
- System files (BOOT/SYS, DIR/SYS, SYS0-SYS13, ...) are read only.
- Write protected DMK images (and `-r`) are mounted read only.
- Names starting with a dot (`.DS_Store`, `._` AppleDouble files with the
  Finder's metadata) are kept in memory only and are gone after unmounting.
- `-f` keeps dmkfs in the foreground, `-d` also prints every FUSE call.

Do not let an emulator write to the image while it is mounted: dmkfs
does not see such changes, and its next write overwrites them.

## Structure

- `Sources/DiskKit`: DMK/JV3 (reading, writing with CRCs, track layout) and
  the LS-DOS file system (directory, HIT hash, GAT, extents and FXDEs,
  6.3.1 Level L dates up to 2079, FORMAT)
- `Sources/TRSDisk`: the SwiftUI app (DocumentGroup)
- `Sources/dmkfs`: the FUSE file system, `Sources/CFuseT`: FUSE-T headers
- `Sources/dmktool`, `Sources/diskkit-tests`

The data disk boot sector comes from LS-DOS 6.3.1 FORMAT, © MISOSYS, Inc.
It is redistributable under Roy Soltoff's permission notice, which is kept
in `Format.swift`.
