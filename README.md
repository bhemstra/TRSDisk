# TRSDisk

A Mac app for TRS-80 virtual floppies, in the spirit of TRSTOOLS. It
creates, opens, shows and edits LS-DOS 6 / LDOS disks in DMK format; JV3
images can be opened and edited too.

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
- **New disk:** File > New asks for 35/40/80 tracks and one or two sides,
  and creates a data disk exactly as LS-DOS 6.3.1 FORMAT does (GAT, HIT,
  BOOT/SYS, DIR/SYS, Media Data Block, interleave).

## Building (Command Line Tools are enough, no Xcode)

```
Scripts/make-app.sh             # dist/TRSDisk.app and dist/dmktool
Scripts/make-app.sh --install   # also copies the app to ~/Applications
swift run diskkit-tests         # tests (uses the images in ../TRS80_LSDOS631L)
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
dmktool new   DISK.DSK 40 1 [NAME]
dmktool check DISK.DSK
```

## Structure

- `Sources/DiskKit`: DMK/JV3 (reading, writing with CRCs, track layout) and
  the LS-DOS file system (directory, HIT hash, GAT, extents and FXDEs,
  6.3.1 Level L dates up to 2079, FORMAT)
- `Sources/TRSDisk`: the SwiftUI app (DocumentGroup)
- `Sources/dmktool`, `Sources/diskkit-tests`

The data disk boot sector comes from LS-DOS 6.3.1 FORMAT, © MISOSYS, Inc.
It is redistributable under Roy Soltoff's permission notice, which is kept
in `Format.swift`.
