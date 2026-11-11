import Foundation

// Hard disk images in the HDV format (Matthew Reed's, as written by xtrs,
// trs80gp, FreHD and sdltrs): a 256 byte header, then 256 byte sectors,
// 32 to a track, cylinder by cylinder and head by head within a cylinder.
//
// The header's cylinder count and checksum are often wrong, and a file may
// end partway (xtrs only writes what is used), so the number of cylinders
// comes from the file length and sectors past the end read as zeros.
//
// trs80gp's Model II hard disks flag 512 byte sectors in header byte 8
// (bit 3, next to the Model II bit 1). LS-DOS uses the first 256 bytes of
// each.
//
// Without heads in byte 26 the sectors per cylinder in byte 29 can be
// wrong too (0 for 256, while LS-DOS formatted 4 heads), so a GAT whose
// media data block puts it exactly where it is wins over byte 29.

public struct HDVImage: Sendable {
    public static let sectorsPerTrack = 32
    static let headerSize = 256

    public private(set) var bytes: [UInt8]
    public let heads: Int
    /// Bytes per sector in the file: 256, or 512 on a Model II disk
    public let slotSize: Int

    static func looksLikeHDV(_ b: [UInt8]) -> Bool {
        b.count >= headerSize && b[0] == 0x56 && b[1] == 0xCB && (b[2] == 0x10 || b[2] == 0x11)
            && b[4] == 1 && b[6] == 0
    }

    public init(bytes: [UInt8]) throws {
        guard Self.looksLikeHDV(bytes) else { throw DiskImageError.unrecognizedFormat }
        // the heads are in byte 26, or else implied by the sectors per
        // cylinder in byte 29 (0 meaning 256)
        let slotSize = bytes[8] & 0x08 != 0 ? 512 : 256
        var heads = Int(bytes[26])
        if heads == 0, let h = Self.headsFromGAT(bytes, slotSize: slotSize) {
            heads = h
        } else if heads == 0, slotSize == 512 {
            heads = 4
        } else if heads == 0 {
            let spc = bytes[29] == 0 ? 256 : Int(bytes[29])
            guard spc % Self.sectorsPerTrack == 0 else { throw DiskImageError.unrecognizedFormat }
            heads = spc / Self.sectorsPerTrack
        }
        guard (1...16).contains(heads) else { throw DiskImageError.unrecognizedFormat }
        self.bytes = bytes
        self.heads = heads
        self.slotSize = slotSize
    }

    /// The heads of the first partition whose GAT, with a media data block,
    /// sits where that block's own geometry puts it.
    static func headsFromGAT(_ bytes: [UInt8], slotSize: Int) -> Int? {
        let slots = (bytes.count - headerSize) / slotSize
        for i in 0..<slots {
            let o = headerSize + i * slotSize
            let gat = Array(bytes[o..<o + 256])
            guard HardDiskPartition.hasMediaBlock(gat), gat[0xFA] & 0x0F == 0,
                  Int(gat[0xFD] & 0x1F) + 1 == sectorsPerTrack else { continue }
            let heads = Int(gat[0xFD] >> 5) + 1, sides = gat[0xCD] & 0x20 != 0 ? 2 : 1
            let start = Int(gat[0xF9] & 3) << 8 | Int(gat[0xFB])
            if i == (start + Int(gat[0xFF])) * sides * heads * sectorsPerTrack { return heads }
        }
        return nil
    }

    public var isWriteProtected: Bool { bytes[7] & 0x80 != 0 }

    var sectorsPerCylinder: Int { heads * Self.sectorsPerTrack }

    /// Cylinders in the file, counting a last partial one
    public var cylinders: Int {
        (bytes.count - Self.headerSize + sectorsPerCylinder * slotSize - 1) / (sectorsPerCylinder * slotSize)
    }

    public var sectorCount: Int { (bytes.count - Self.headerSize) / slotSize }

    func offset(_ a: SectorAddress) -> Int? {
        guard a.cylinder >= 0, (0..<heads).contains(a.head),
              (0..<Self.sectorsPerTrack).contains(a.sector) else { return nil }
        return Self.headerSize + ((a.cylinder * heads + a.head) * Self.sectorsPerTrack + a.sector) * slotSize
    }

    public func read(_ a: SectorAddress) -> [UInt8]? {
        guard let o = offset(a) else { return nil }
        if o + 256 > bytes.count { return [UInt8](repeating: 0, count: 256) }
        return Array(bytes[o..<o + 256])
    }

    public mutating func write(_ a: SectorAddress, _ data: [UInt8]) throws {
        guard let o = offset(a) else { throw DiskImageError.noSuchSector(a) }
        guard data.count == 256 else { throw DiskImageError.sizeMismatch }
        if o + slotSize > bytes.count { bytes += [UInt8](repeating: 0, count: o + slotSize - bytes.count) }
        bytes.replaceSubrange(o..<o + 256, with: data)
    }

    /// All sector addresses in the file
    public var addresses: [SectorAddress] {
        (0..<sectorCount).map { i in
            SectorAddress(cylinder: i / sectorsPerCylinder, head: i / Self.sectorsPerTrack % heads,
                          sector: i % Self.sectorsPerTrack)
        }
    }
}

/// A block of cylinders and heads of a hard disk that holds an LS-DOS file
/// system of its own (a logical drive). To LS-DOS it is a disk whose tracks
/// are as long as all its heads together. When `doubleCylinders` is set
/// (GAT byte CD bit 5, the floppy "two sided" bit), each logical cylinder
/// has two sides, side 1 being the next physical cylinder.
public struct HardDiskPartition: Sendable, Hashable, Identifiable {
    /// First physical cylinder and head
    public var cylinderOffset: Int
    public var headOffset: Int
    /// Logical cylinders
    public var cylinders: Int
    public var heads: Int
    public var doubleCylinders: Bool
    public var directoryCylinder: Int
    public var granulesPerTrack: Int
    public var name: String

    public var id: String { "\(cylinderOffset)/\(headOffset)" }
    public var sides: Int { doubleCylinders ? 2 : 1 }
    public var sectorsPerTrack: Int { heads * HDVImage.sectorsPerTrack }
    var physicalCylinders: Int { cylinders * sides }

    /// Physical address of logical sector n (counted over both sides) of a
    /// logical cylinder
    public func physical(cylinder: Int, sector n: Int) -> SectorAddress {
        let side = n / sectorsPerTrack, k = n % sectorsPerTrack
        return SectorAddress(cylinder: cylinderOffset + cylinder * sides + side,
                             head: headOffset + k / HDVImage.sectorsPerTrack,
                             sector: k % HDVImage.sectorsPerTrack)
    }

    /// "cylinders 0-139, heads 0-5"
    public var location: String {
        let c = "cylinders \(cylinderOffset)-\(cylinderOffset + physicalCylinders - 1)"
        let h = heads == 1 ? "head \(headOffset)" : "heads \(headOffset)-\(headOffset + heads - 1)"
        return "\(c), \(h)"
    }

    func overlaps(_ o: HardDiskPartition) -> Bool {
        cylinderOffset < o.cylinderOffset + o.physicalCylinders
            && o.cylinderOffset < cylinderOffset + physicalCylinders
            && headOffset < o.headOffset + o.heads && o.headOffset < headOffset + heads
    }

    /// The LS-DOS (and LDOS) partitions of a hard disk, in disk order.
    ///
    /// A partition usually starts with a boot sector whose second byte is
    /// FE and whose third is the directory cylinder. Its layout is in the
    /// GAT: in the media data block that LS-DOS 6.2 and later write (03 'RSH',
    /// or 03 '631' from 6.3.1 on, at F5, then DCT bytes 3-9), or else in
    /// bytes CB-CD, the partition then spanning the remaining heads. A GAT
    /// with a media data block also gives away a partition without a boot
    /// sector, as LS-DOS for the Model II leaves it. A partition only counts
    /// when its directory decodes; one overlapping an earlier one is skipped.
    public static func find(in disk: HDVImage) -> [HardDiskPartition] {
        var found: [HardDiskPartition] = []
        for c in 0..<disk.cylinders {
            for h in 0..<disk.heads {
                guard let first = disk.read(SectorAddress(cylinder: c, head: h, sector: 0)) else { continue }
                var candidates: [(cylinder: Int, dircyl: Int, double: Bool)] = []
                if first[1] == 0xFE {
                    let dircyl = Int(first[2] & 0x7F)
                    candidates += [(c, dircyl, false), (c, dircyl, true)]
                }
                if hasMediaBlock(first) {
                    let dircyl = Int(first[0xFF]), double = first[0xCD] & 0x20 != 0
                    let start = c - dircyl * (double ? 2 : 1)
                    if start >= 0 { candidates.append((start, dircyl, double)) }
                }
                for k in candidates {
                    let gatAddress = SectorAddress(cylinder: k.cylinder + k.dircyl * (k.double ? 2 : 1),
                                                   head: h, sector: 0)
                    guard let gat = disk.read(gatAddress),
                          let p = layout(gat, disk: disk, cylinder: k.cylinder, head: h, dircyl: k.dircyl),
                          p.doubleCylinders == k.double,
                          !found.contains(where: { $0.overlaps(p) }),
                          (try? LSDOSVolume(image: .hdv(disk), partition: p)) != nil
                    else { continue }
                    found.append(p)
                }
            }
        }
        return found.sorted { ($0.cylinderOffset, $0.headOffset) < ($1.cylinderOffset, $1.headOffset) }
    }

    /// GAT bytes F5-F8: 03 'RSH' (LS-DOS 6.2) or 03 '631'
    static func hasMediaBlock(_ gat: [UInt8]) -> Bool {
        gat.count == 256 && gat[0xF5] == 0x03
            && (Array(gat[0xF6..<0xF9]) == [0x52, 0x53, 0x48] || Array(gat[0xF6..<0xF9]) == [0x36, 0x33, 0x31])
    }

    /// The partition the media data block describes, when it fits where
    /// the GAT was found
    static func mediaBlockLayout(_ gat: [UInt8], cylinder: Int, head: Int, dircyl: Int) -> HardDiskPartition? {
        guard hasMediaBlock(gat) else { return nil }
        let double = gat[0xCD] & 0x20 != 0
        let flag1 = gat[0xF9], flag2 = gat[0xFA], curcyl = gat[0xFB], maxcyl = gat[0xFC]
        let geo = gat[0xFD], gran = gat[0xFE]
        let start = Int(flag1 & 3) << 8 | Int(curcyl)
        let heads = Int(geo >> 5) + 1
        let gpt = Int(gran >> 5) + 1, spg = Int(gran & 0x1F) + 1
        guard Int(geo & 0x1F) + 1 == HDVImage.sectorsPerTrack, gpt * spg == heads * HDVImage.sectorsPerTrack,
              Int(gat[0xFF]) == dircyl, Int(flag2 & 0x0F) == head,
              start * (double ? 2 : 1) == cylinder else { return nil }
        return HardDiskPartition(cylinderOffset: cylinder, headOffset: head, cylinders: Int(maxcyl) + 1,
                                 heads: heads, doubleCylinders: double, directoryCylinder: dircyl,
                                 granulesPerTrack: gpt, name: "")
    }

    static func layout(_ gat: [UInt8], disk: HDVImage, cylinder: Int, head: Int,
                       dircyl: Int) -> HardDiskPartition? {
        let double = gat[0xCD] & 0x20 != 0
        var p: HardDiskPartition
        if let m = mediaBlockLayout(gat, cylinder: cylinder, head: head, dircyl: dircyl) {
            p = m
        } else {
            // LDOS 5.x and LS-DOS 6.x only: other DOSes lay out their GATs differently.
            // Also when the media data block doesn't fit (a stale one, say
            // with 24 sectors per track): LS-DOS goes by its DCT, not the block.
            guard (0x50...0x53).contains(gat[0xCB]) || (0x60...0x63).contains(gat[0xCB]) else { return nil }
            let heads = disk.heads - head
            let gpt = Int(gat[0xCD] & 7) + 1
            guard (heads * HDVImage.sectorsPerTrack) % gpt == 0 else { return nil }
            p = HardDiskPartition(cylinderOffset: cylinder, headOffset: head, cylinders: Int(gat[0xCC]) + 35,
                                  heads: heads, doubleCylinders: double, directoryCylinder: dircyl,
                                  granulesPerTrack: gpt, name: "")
        }
        guard dircyl < p.cylinders, head + p.heads <= disk.heads else { return nil }
        p.name = LSDOSVolume.text(gat[0xD0..<0xD8])
        return p
    }
}
