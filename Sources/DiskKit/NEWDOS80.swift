import Foundation

// NEWDOS/80 (version 2, and version 1 in its one single density layout).
//
// The directory entries, HIT and FXDE links are those of the TRSDOS 2.3
// family, but space is counted in lumps, not cylinders. The DOS sees the
// disk as one run of sectors (side 0 of a cylinder, then side 1 if the
// drive is double sided, then the next cylinder), starting at the first
// cylinder of the data area, which skips cylinder 0 when that is in the
// other density. A lump is GPL granules of 5 sectors (GPL 2-8) and has one
// GAT byte; an extent is (lump, granule<<5 | granules-1).
//
// The geometry is in the PDRIVE table of the system the disk was written
// on, not on the disk: boot byte 2 is the directory's lump (DDSL), and the
// rest is found by trying GPL 2-8 on one or two sides and keeping the
// reading whose HIT hashes match its entries. A system disk carries its
// PDRIVE table at cylinder 0 sector 2 (cylinder 1 when cylinder 0 is in
// the other density), which is tried first.
//
// After Lawrence Kesteloot's notes and code (github.com/lkesteloot/trs80,
// packages/trs80-base, FLOPPY_FORMATS.md; MIT License), which check all of
// this against some 60 NEWDOS/80 disks.

/// Where a NEWDOS/80 disk keeps its lumps
public struct Newdos80Layout: Sendable, Equatable {
    /// The first cylinder of the data area (1 when cylinder 0 is in the
    /// other density, PDRIVE's K flag)
    public var firstDataCylinder: Int
    /// Physical sectors per track, and the sides the DOS allocates
    public var sectorsPerTrack: Int
    public var sides: Int
    public var firstSector: Int
    public var granulesPerLump: Int
    /// Lumps on the image, and those the DOS allocates (fewer when the
    /// PDRIVE table says so)
    public var imageLumps: Int
    public var lumpCount: Int
    /// DDSL: boot byte 2
    public var dirLump: Int
    /// GAT byte CB: 0x82 for version 2, 0x80 for version 1
    public var version: UInt8
    public var pdrive: Pdrive?

    public init(firstDataCylinder: Int, sectorsPerTrack: Int, sides: Int, firstSector: Int, granulesPerLump: Int,
                imageLumps: Int, lumpCount: Int, dirLump: Int, version: UInt8, pdrive: Pdrive?) {
        self.firstDataCylinder = firstDataCylinder
        self.sectorsPerTrack = sectorsPerTrack
        self.sides = sides
        self.firstSector = firstSector
        self.granulesPerLump = granulesPerLump
        self.imageLumps = imageLumps
        self.lumpCount = lumpCount
        self.dirLump = dirLump
        self.version = version
        self.pdrive = pdrive
    }

    public static let sectorsPerGranule = 5
    public var sectorsPerLump: Int { Self.sectorsPerGranule * granulesPerLump }

    /// The physical address of sector n of the data area
    public func physical(linear n: Int) -> SectorAddress {
        let perCylinder = sectorsPerTrack * sides
        let r = n % perCylinder
        return SectorAddress(cylinder: firstDataCylinder + n / perCylinder, head: r / sectorsPerTrack,
                             sector: firstSector + r % sectorsPerTrack)
    }
}

/// A PDRIVE line: TI=A,TD=E,TC=40,SPT=18,TSR=3,GPL=2,DDSL=17,DDGA=2
public struct Pdrive: Sendable, Equatable {
    public var interface: Character?        // TI letter, A-E; unknown without a table
    public var sectorOneLowest = false      // TI flag I
    public var trackOneLowest = false       // TI flag J
    public var track0OtherDensity = false   // TI flag K
    public var driveType: Character         // TD, A-H
    public var tracks: Int                  // TC (without track 0 when K)
    public var sectorsPerTrack: Int         // SPT, both sides
    public var stepRate: Int?               // TSR, 0-3; unknown without a table
    public var granulesPerLump: Int         // GPL
    public var dirLump: Int                 // DDSL
    public var dirGranules: Int             // DDGA
    public var lumps: Int?
    /// Read from the disk's own table, rather than worked out from the layout
    public var fromTable: Bool

    public init(interface: Character? = nil, sectorOneLowest: Bool = false, trackOneLowest: Bool = false,
                track0OtherDensity: Bool = false, driveType: Character, tracks: Int, sectorsPerTrack: Int,
                stepRate: Int? = nil, granulesPerLump: Int, dirLump: Int, dirGranules: Int, lumps: Int? = nil,
                fromTable: Bool) {
        self.interface = interface
        self.sectorOneLowest = sectorOneLowest
        self.trackOneLowest = trackOneLowest
        self.track0OtherDensity = track0OtherDensity
        self.driveType = driveType
        self.tracks = tracks
        self.sectorsPerTrack = sectorsPerTrack
        self.stepRate = stepRate
        self.granulesPerLump = granulesPerLump
        self.dirLump = dirLump
        self.dirGranules = dirGranules
        self.lumps = lumps
        self.fromTable = fromTable
    }

    public var description: String {
        var ti = interface.map(String.init) ?? "A"
        if sectorOneLowest { ti += "I" }
        if trackOneLowest { ti += "J" }
        if track0OtherDensity { ti += "K" }
        var parts = ["TI=\(ti)", "TD=\(driveType)", "TC=\(tracks)", "SPT=\(sectorsPerTrack)"]
        if let stepRate { parts.append("TSR=\(stepRate)") }
        parts += ["GPL=\(granulesPerLump)", "DDSL=\(dirLump)", "DDGA=\(dirGranules)"]
        return parts.joined(separator: ",")
    }

    /// Slot 0 of the PDRIVE table on a system disk: sector 2 of cylinder 0,
    /// or of cylinder 1 when that sector is blank (cylinder 0 in the other
    /// density). Byte layout as decoded by Matthew Reed's TRSTool.
    static func read(_ image: DiskImage, firstSector: Int) -> Pdrive? {
        var cylinder = 0
        guard var t = image.read(SectorAddress(cylinder: 0, head: 0, sector: firstSector + 2)) else { return nil }
        if t.prefix(5).allSatisfy({ $0 == 0xE5 }) {
            cylinder = 1
            guard let t1 = image.read(SectorAddress(cylinder: 1, head: 0, sector: firstSector + 2)) else { return nil }
            t = t1
        }
        guard t.count >= 16, t[0] == t[8], (1...96).contains(t[3]), (1...72).contains(t[4]), (1...8).contains(t[5]),
              t[13] & 0x40 == 0                                   // a hard disk's slot
        else { return nil }
        let letter = (0...4).first { t[13] & (1 << $0) != 0 }.map { Character(UnicodeScalar(0x41 + UInt8($0))) }
        var td = Int(t[15] & 7)
        if cylinder == 1 && td == 0 { td = 4 }                    // a double density track, as TRSTool shows it
        return Pdrive(interface: letter, sectorOneLowest: t[14] & 1 != 0, trackOneLowest: t[14] & 2 != 0,
                      track0OtherDensity: t[14] & 4 != 0 || cylinder == 1,
                      driveType: Character(UnicodeScalar(0x41 + UInt8(td))), tracks: Int(t[3]),
                      sectorsPerTrack: Int(t[4]), stepRate: Int(t[12] & 3), granulesPerLump: Int(t[5]),
                      dirLump: Int(t[0]), dirGranules: Int(t[9]), lumps: Int(t[1]), fromTable: true)
    }
}

extension LSDOSVolume {
    /// A NEWDOS/80 file system with the given layout; the directory's size
    /// comes from HIT byte 1F (entry sectors beyond 8), or from the highest
    /// directory sector the HIT uses.
    init(image: DiskImage, newdos layout: Newdos80Layout) {
        self.image = image
        partition = nil
        dos = .newdos80
        newdos = layout
        geometry = Geometry(cylinders: layout.lumpCount, sides: 1, sectorsPerTrack: layout.sectorsPerLump,
                            firstSector: 0, granulesPerTrack: layout.granulesPerLump,
                            directoryCylinder: layout.dirLump,
                            doubleDensity: image.isDoubleDensity(layout.physical(linear: layout.dirLump * layout.sectorsPerLump)))
        entrySectors = 8
        let h = hit
        var sectors = 8 + Int(h[0x1F])
        for dec in 0..<256 where dec != 0x1F && h[dec] != 0 { sectors = max(sectors, (dec & 0x1F) + 1) }
        entrySectors = min(sectors, 32)
    }

    /// Finds the NEWDOS/80 layout of a floppy, or nil.
    static func newdos80(_ image: DiskImage) -> LSDOSVolume? {
        let addresses = image.addresses
        guard let t0 = addresses.first(where: { $0.cylinder == 0 && $0.head == 0 }),
              let boot = image.read(t0), boot.count == 256 else { return nil }
        let lastCyl = addresses.map(\.cylinder).max() ?? 0
        guard lastCyl >= 2 else { return nil }
        // the data area starts at the first cylinder formatted like the rest
        func track(_ c: Int) -> [SectorAddress] { addresses.filter { $0.cylinder == c && $0.head == 0 } }
        let t1 = track(1), c0 = track(0)
        guard let first1 = t1.first else { return nil }
        let otherDensity = image.isDoubleDensity(t0) != image.isDoubleDensity(first1) || c0.count != t1.count
        let firstData = otherDensity ? 1 : 0
        let spt = t1.count, firstSector = t1.map(\.sector).min() ?? 0
        let hasSide1 = addresses.contains { $0.cylinder == 1 && $0.head == 1 }
        let pdrive = Pdrive.read(image, firstSector: c0.map(\.sector).min() ?? 0)
        let dirLump = Int(boot[2])

        // the table's GPL and sides first, then the rest
        var tries: [(gpl: Int, sides: Int)] = []
        if let p = pdrive, (2...8).contains(p.granulesPerLump) {
            tries.append((p.granulesPerLump, p.sectorsPerTrack == spt * 2 && hasSide1 ? 2 : 1))
        }
        for sides in hasSide1 ? [1, 2] : [1] {
            for gpl in 2...8 where !tries.contains(where: { $0 == (gpl, sides) }) { tries.append((gpl, sides)) }
        }
        var best: (volume: LSDOSVolume, score: Int)?
        for (gpl, sides) in tries {
            let spl = Newdos80Layout.sectorsPerGranule * gpl
            let imageLumps = (lastCyl + 1 - firstData) * spt * sides / spl
            guard dirLump < imageLumps, imageLumps <= 192 else { continue }
            var layout = Newdos80Layout(firstDataCylinder: firstData, sectorsPerTrack: spt, sides: sides,
                                        firstSector: firstSector, granulesPerLump: gpl, imageLumps: imageLumps,
                                        lumpCount: imageLumps, dirLump: dirLump, version: 0, pdrive: nil)
            if let p = pdrive, let lumps = p.lumps, p.granulesPerLump == gpl, lumps > dirLump, lumps < imageLumps {
                layout.lumpCount = lumps
            }
            let v = LSDOSVolume(image: image, newdos: layout)
            guard let score = v.newdos80Score(), score > (best?.score ?? 0) else { continue }
            var found = v
            var l = layout
            l.version = v.gat[0xCB]
            l.pdrive = pdrive ?? v.derivedPdrive(l)
            found.newdos = l
            best = (found, score)
        }
        return best?.volume
    }

    /// How well a candidate layout reads: the number of entries whose name
    /// hash is in the HIT, or nil when anything doesn't fit (a hash that
    /// doesn't match, a name that isn't one, an extent past the last lump,
    /// DIR/SYS naming another lump).
    func newdos80Score() -> Int? {
        guard let nd = newdos, entrySectors <= 28 else { return nil }
        let h = hit
        var matches = 0
        for dec in 0..<256 where dec & 0x1F < entrySectors {
            guard let raw = rawEntry(dec), raw[0] & 0x10 != 0 else { continue }
            if raw[0] & 0x80 == 0 {
                guard raw[5..<16].allSatisfy({ (0x20..<0x7F).contains($0) }), raw[5] != 0x20 else { return nil }
            }
            let hash = Self.hash(Array(raw[5..<16]))
            if raw[0] & 0x80 == 0 {
                if h[dec] == hash { matches += 1 }
                else if !(dec == 1 && h[dec] == 0x2C) { return nil }   // old Model I disks: 2C for DIR/SYS
            }
            for i in 0..<4 {
                let l = raw[22 + 2 * i]
                if l == 0xFF || l == 0xFE { break }
                if Int(l) >= nd.imageLumps { return nil }
            }
            if dec == 1, Self.text(raw[5..<16]) == "DIR     SYS", raw[22] != 0xFF, Int(raw[22]) != nd.dirLump { return nil }
        }
        return matches > 0 ? matches : nil
    }

    /// The PDRIVE line a disk without a table was written with, as far as
    /// the layout tells (not the interface letter or step rate)
    func derivedPdrive(_ l: Newdos80Layout) -> Pdrive {
        let dd = geometry.doubleDensity
        let td: Character = dd ? (l.sides == 2 ? "G" : "E") : (l.sides == 2 ? "C" : "A")
        return Pdrive(interface: nil, track0OtherDensity: l.firstDataCylinder == 1, driveType: td,
                      tracks: l.imageLumps * l.sectorsPerLump / (l.sectorsPerTrack * l.sides),
                      sectorsPerTrack: l.sectorsPerTrack * l.sides, stepRate: nil, granulesPerLump: l.granulesPerLump,
                      dirLump: l.dirLump, dirGranules: (entrySectors + 2 + 4) / 5, lumps: l.lumpCount, fromTable: false)
    }

    /// Why TRSDisk won't change this disk, or nil when it will. Following
    /// the rules trs80-tool writes NEWDOS/80 by: the PDRIVE table must
    /// agree with the layout, a GAT past 96 lumps needs a table to prove it,
    /// existence bits must be allocated, HIT byte 1F must give the size, and
    /// version 1 disks only in single density, one side, GPL 2.
    ///
    /// Unlike trs80-tool, the table's DDSL and DDGA needn't match: FORMAT
    /// alone uses them (the DOS finds the directory by boot byte 2 and its
    /// size by HIT byte 1F), and NEWDOS/86-90's own disks keep the defaults
    /// DDSL=17, DDGA=2 there while their directories are in lump 31.
    public var writeRefusal: String? {
        guard let nd = newdos else { return nil }
        let g = gat, h = hit
        if nd.version == 0x80 {
            guard !geometry.doubleDensity, nd.sides == 1, nd.sectorsPerTrack == 10, nd.granulesPerLump == 2,
                  nd.firstDataCylinder == 0, nd.pdrive?.fromTable != true
            else { return "This NEWDOS/80 version 1 disk isn't single density, single sided with 2 granules to a lump, the one version 1 layout that can be written." }
        }
        if let p = nd.pdrive, p.fromTable {
            if p.granulesPerLump != nd.granulesPerLump || p.sectorsPerTrack != nd.sectorsPerTrack * nd.sides
                || p.track0OtherDensity != (nd.firstDataCylinder == 1)
                || p.sectorOneLowest || p.trackOneLowest || ((p.lumps ?? 0) > 96) != (nd.imageLumps > 96) {
                return "The disk's PDRIVE table (\(p.description)) doesn't match how the disk is laid out."
            }
        } else if nd.imageLumps > 96 {
            return "This disk has \(nd.imageLumps) lumps and no PDRIVE table to show that its GAT runs past byte 5F."
        }
        if nd.imageLumps <= 96 {
            let mask = UInt8((1 << nd.granulesPerLump) - 1)
            for lump in 0..<nd.lumpCount where g[0x60 + lump] & ~g[lump] & mask != 0 {
                return "Lump \(lump) has a granule that doesn't exist but isn't marked in use."
            }
        }
        if Int(h[0x1F]) + 8 != entrySectors {
            return "HIT byte 1F says \(8 + Int(h[0x1F])) directory entry sectors, but the HIT uses \(entrySectors)."
        }
        return nil
    }

    /// A system disk keeps the slots of SYS0-SYS29 free, a data disk only
    /// those of BOOT/SYS and DIR/SYS.
    var newdos80Reserved: Set<Int> {
        let sysSlots = Array(0x02...0x07) + Array(0x20...0x27) + Array(0x40...0x47) + Array(0x60...0x67)
        let system = sysSlots.contains { dec in
            rawEntry(dec).map { $0[0] & 0x10 != 0 && Self.text($0[5..<8]) == "SYS" && Self.text($0[13..<16]) == "SYS" } ?? false
        }
        return Set([0x00, 0x01] + (system ? sysSlots : []))
    }
}
