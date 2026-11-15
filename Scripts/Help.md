# TRSDisk Help

*Version 0.9.6 · a Mac app for TRS-80 disk images*

[Getting started](#getting-started) · [Files](#working-with-files) · [Views](#views) · [Which DOSes](#which-doses) · [NEWDOS/80](#newdos80) · [Command line](#command-line)

## Getting started

At launch TRSDisk shows a welcome window with **New Disk**, **Open Disk** and recently opened images.
Images are opened and saved like any Mac document; every change can be undone with Edit > Undo, and
nothing is written to the image file until you save.

Supported image formats: **DMK**, **JV3** (floppies) and **HDV** (hard disks, as used by trs80gp,
xtrs, sdltrs and FreHD). A hard disk with several partitions has a picker in the sidebar.

## Working with files

| | |
|---|---|
| **Add files** | Drag files from the Finder into the list, or use the **+** button. "Add Text Files" converts Mac line endings (LF) to TRS-80 ones (CR). |
| **Copy files out** | Drag rows to the Finder, or use Export. "Export as Text" converts CR to LF. |
| **Between disks** | Drag rows from one TRSDisk window to another; the name, date and attributes come along. |
| **Rename, delete** | Right-click a file. Delete also works with the Delete key. |
| **Attributes** | Double-click a file (or the Info button) for the inspector: system, invisible, protection level, extents and a preview. |

## Views

| | |
|---|---|
| **Files** | The directory: name, size, date, attributes, protection and granules. |
| **Allocation** | The GAT as a map; click a granule to select the file that owns it. |
| **Sectors** | A hex view of every sector, with the GAT, HIT and directory labelled and CRC errors flagged. |
| **Disk Info** | Geometry, free space, disk name, and **Check Disk**, which looks for HIT, GAT and allocation problems and bad CRCs. For NEWDOS/80 it also shows the PDRIVE settings. |

## Which DOSes

| DOS | Read | Write | New disk |
|---|---|---|---|
| LS-DOS 6, LDOS 5 (5¼" and 8") | yes | yes | yes |
| TRSDOS 2.3 (Model I) | yes | yes | – |
| TRSDOS 1.3 (Model III) | yes | yes | yes |
| NEWDOS/80 version 2 (and 1) | yes | yes, see below | – |
| LS-DOS hard disks (HDV) | yes | yes | – |

New disks are laid out the way the DOS's own FORMAT does it (checked byte for byte against disks formatted in
trs80gp). A TRSDOS 1.3 data disk gets a boot sector of TRSDisk's own that shows "Not a SYSTEM Disk"; its master
password is PASSWORD.

## NEWDOS/80

NEWDOS/80 counts space in **lumps** of 2–8 granules rather than in cylinders, and a disk doesn't
describe its own geometry: that is in the PDRIVE table of the system it was used on. TRSDisk finds the layout
by trying the possibilities and keeping the one whose directory checks out, starting with the disk's own PDRIVE
table if it has one (system disks do).

Disk Info shows the PDRIVE line, for example `TI=A,TD=E,TC=40,SPT=18,TSR=3,GPL=2,DDSL=17,DDGA=2`.
When it says "worked out from how the disk is laid out", the interface letter and step rate aren't known. Use these
settings in NEWDOS/80's PDRIVE command for the drive you put the disk in.

| | |
|---|---|
| **TI** | Interface (A Tandy, B Omikron, C Percom doubler, D Apparat, E LNW), plus K when track 0 is in the other density |
| **TD** | Drive type: A single density single sided, C double sided, E double density single sided, G double sided |
| **TC, SPT** | Tracks, and sectors per track counting both sides |
| **GPL** | Granules (of 5 sectors) per lump |
| **DDSL, DDGA** | Lump and size in granules of the directory, used by FORMAT |

TRSDisk writes a NEWDOS/80 disk only when it can be sure how the DOS will read it. It refuses (and Disk Info
says why) when the disk's PDRIVE table disagrees with the layout on GPL, SPT or track 0's density, when a disk of more
than 96 lumps has no table, or for a version 1 disk in anything but single density on one side. New files get no date,
since NEWDOS/80 keeps none.

## Command line

Next to the app, `dmktool` does the same from Terminal:

| | |
|---|---|
| `dmktool ls IMAGE` | list the files (and the PDRIVE line of a NEWDOS/80 disk) |
| `dmktool get IMAGE NAME/EXT FILE` | copy a file out |
| `dmktool put IMAGE FILE NAME/EXT` | copy a file in |
| `dmktool rm IMAGE NAME/EXT` | delete a file |
| `dmktool new IMAGE 40 1 NAME` | new LS-DOS disk (77 tracks: 8") |
| `dmktool new13 IMAGE NAME` | new TRSDOS 1.3 disk |
| `dmktool check IMAGE` | check the disk |

`dmkfs` (with FUSE-T installed) mounts an LS-DOS image as a Finder volume.

NEWDOS/80 support follows Lawrence Kesteloot's notes in the trs80 project (github.com/lkesteloot/trs80, MIT License).
