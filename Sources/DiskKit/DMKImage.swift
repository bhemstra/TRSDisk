import Foundation

/// CRC-16/CCITT as used by the WD177x/279x floppy controllers.
public enum CRC16 {
    public static func ccitt<S: Sequence>(_ bytes: S, seed: UInt16 = 0xFFFF) -> UInt16 where S.Element == UInt8 {
        var crc = seed
        for b in bytes {
            crc ^= UInt16(b) << 8
            for _ in 0..<8 {
                crc = crc & 0x8000 != 0 ? (crc << 1) ^ 0x1021 : crc << 1
            }
        }
        return crc
    }
}

/// David Keil's DMK format: a 16 byte header followed by raw track images,
/// each starting with a table of 64 pointers to the sector ID address marks.
///
/// Single density bytes are stored twice unless the header says otherwise.
/// Writing a sector rewrites its data field and data CRC in place, plus the
/// FF the controller leaves after the CRC.
public struct DMKImage: Sendable {
    public private(set) var bytes: [UInt8]
    public let trackCount: Int
    public let trackLength: Int
    public let sides: Int

    struct Location: Sendable {
        var dataOffset: Int     // first data byte, absolute
        var step: Int           // 2 for doubled single density bytes
        var doubleDensity: Bool
        var dam: UInt8
        var size: Int
    }

    private(set) var locations: [SectorAddress: Location] = [:]
    public private(set) var addresses: [SectorAddress] = []

    static func looksLikeDMK(_ b: [UInt8]) -> Bool {
        guard b.count >= 16 else { return false }
        let tlen = Int(b[2]) | Int(b[3]) << 8
        return (b[0] == 0 || b[0] == 0xFF) && (0x0C00...0x4000).contains(tlen)
            && b[5..<12].allSatisfy { $0 == 0 }
    }

    public init(bytes: [UInt8]) throws {
        guard bytes.count >= 16 else { throw DiskImageError.truncated }
        self.bytes = bytes
        trackCount = Int(bytes[1])
        trackLength = Int(bytes[2]) | Int(bytes[3]) << 8
        sides = bytes[4] & 0x10 != 0 ? 1 : 2
        guard trackLength > 128 else { throw DiskImageError.unrecognizedFormat }
        index()
    }

    public var isWriteProtected: Bool { bytes[0] == 0xFF }

    private mutating func index() {
        let ignoreDensity = bytes[4] & 0xC0 != 0
        let images = (bytes.count - 16) / trackLength
        for t in 0..<images {
            let start = 16 + t * trackLength
            let cyl = t / sides, head = t % sides
            for i in 0..<64 {
                let ptr = Int(bytes[start + 2 * i]) | Int(bytes[start + 2 * i + 1]) << 8
                if ptr == 0 { break }
                let dd = ptr & 0x8000 != 0
                let off = ptr & 0x3FFF
                let step = dd || ignoreDensity ? 1 : 2
                func at(_ k: Int) -> UInt8? {
                    let p = start + off + k * step
                    return off + k * step < trackLength && p < bytes.count ? bytes[p] : nil
                }
                guard at(0) == 0xFE, let sec = at(3), let n = at(4) else { continue }
                let size = 128 << Int(n & 3)
                // the data address mark follows within the ID-to-data gap
                var k = 7
                let limit = k + (dd ? 43 : 30)
                var dam: UInt8?
                while k < limit, let b = at(k) {
                    if (0xF8...0xFB).contains(b) { dam = b; break }
                    k += 1
                }
                guard let dam else { continue }
                let dataOffset = start + off + (k + 1) * step
                guard dataOffset + (size + 2) * step <= start + trackLength else { continue }
                let a = SectorAddress(cylinder: cyl, head: head, sector: Int(sec))
                if locations[a] == nil { addresses.append(a) }
                locations[a] = Location(dataOffset: dataOffset, step: step,
                                        doubleDensity: dd, dam: dam, size: size)
            }
        }
        addresses.sort()
    }

    public func read(_ a: SectorAddress) -> [UInt8]? {
        guard let l = locations[a] else { return nil }
        return (0..<l.size).map { bytes[l.dataOffset + $0 * l.step] }
    }

    public func isDoubleDensity(_ a: SectorAddress) -> Bool {
        locations[a]?.doubleDensity ?? false
    }

    public mutating func write(_ a: SectorAddress, _ data: [UInt8]) throws {
        guard let l = locations[a] else { throw DiskImageError.noSuchSector(a) }
        guard data.count == l.size else { throw DiskImageError.sizeMismatch }
        let crc = CRC16.ccitt((l.doubleDensity ? [0xA1, 0xA1, 0xA1] : []) + [l.dam] + data)
        let trackEnd = 16 + ((l.dataOffset - 16) / trackLength + 1) * trackLength
        for (i, b) in (data + [UInt8(crc >> 8), UInt8(crc & 0xFF), 0xFF]).enumerated() {
            for k in 0..<l.step where l.dataOffset + i * l.step + k < min(trackEnd, bytes.count) {
                bytes[l.dataOffset + i * l.step + k] = b
            }
        }
    }

    /// The data address mark of a sector: FB for normal data, F8 ("deleted
    /// data") for the LS-DOS directory, which SYS reads as system sectors.
    public func dataMark(_ a: SectorAddress) -> UInt8? {
        locations[a]?.dam
    }

    /// Changes the data address mark of a sector; the data CRC follows.
    public mutating func setDataMark(_ a: SectorAddress, _ dam: UInt8) throws {
        guard var l = locations[a], let data = read(a) else { throw DiskImageError.noSuchSector(a) }
        for k in 0..<l.step { bytes[l.dataOffset - l.step + k] = dam }
        l.dam = dam
        locations[a] = l
        try write(a, data)
    }

    /// True when the stored data CRC of the sector is correct.
    public func dataCRCIsValid(_ a: SectorAddress) -> Bool {
        guard let l = locations[a], let data = read(a) else { return false }
        let crc = CRC16.ccitt((l.doubleDensity ? [0xA1, 0xA1, 0xA1] : []) + [l.dam] + data)
        let p = l.dataOffset + l.size * l.step
        return bytes[p] == UInt8(crc >> 8) && bytes[p + l.step] == UInt8(crc & 0xFF)
    }

    /// The gaps of an MFM track of 256 byte sectors, as LS-DOS FORMAT writes it
    public struct TrackLayout: Sendable {
        public var length: Int
        public var gap1: Int            // 4E before the first sector
        public var gap3: [UInt8]        // after each sector's data CRC
        public var lastByte: UInt8?     // at the very end of the track
        public var idSync = 12          // 00 bytes before each ID field

        /// FORMAT's 5" double density table
        public static let fiveInch = TrackLayout(length: 0x1900, gap1: 32,
                                                 gap3: [UInt8](repeating: 0x4E, count: 24), lastByte: nil)
        /// FORMAT's 8" double density table (Model II), as trs80gp records it
        public static let eightInch = TrackLayout(length: 0x2930, gap1: 20,
                                                  gap3: [0xFF] + [UInt8](repeating: 0x4E, count: 17), lastByte: 0)
        /// TRSDOS 1.3 FORMAT on the Model III, as trs80gp records it
        public static let modelIII = TrackLayout(length: 0x18EA, gap1: 64,
                                                 gap3: [UInt8](repeating: 0x4E, count: 24), lastByte: 0, idSync: 8)
    }

    /// Builds an unformatted-looking image: every track formatted as MFM with
    /// 256 byte sectors in the order `sectorOrder` gives for each track,
    /// filled with `fill`, with the data mark `dataMark` gives (F8 for the
    /// directory, as LS-DOS FORMAT writes it).
    public static func blank(cylinders: Int, sides: Int, layout: TrackLayout,
                             sectorOrder: (_ cylinder: Int, _ head: Int) -> [Int],
                             dataMark: (_ cylinder: Int, _ head: Int, _ sector: Int) -> UInt8,
                             fill: [UInt8] = [0x6D, 0xB6]) -> DMKImage {
        var image = [UInt8](repeating: 0, count: 16)
        image[1] = UInt8(cylinders)
        image[2] = UInt8(layout.length & 0xFF)
        image[3] = UInt8(layout.length >> 8)
        image[4] = sides == 1 ? 0x10 : 0x00
        let data = (0..<256).map { fill[$0 % fill.count] }
        for c in 0..<cylinders {
            for h in 0..<sides {
                image += mfmTrack(cylinder: c, head: h, sectorOrder: sectorOrder(c, h), data: data,
                                  dam: { dataMark(c, h, $0) }, layout: layout)
            }
        }
        return try! DMKImage(bytes: image)
    }

    /// One MFM track of 256 byte sectors.
    static func mfmTrack(cylinder: Int, head: Int, sectorOrder: [Int], data: [UInt8],
                         dam damFor: (Int) -> UInt8, layout: TrackLayout) -> [UInt8] {
        let length = layout.length
        var ptrs = [UInt8](repeating: 0, count: 128)
        var t = [UInt8](repeating: 0x4E, count: layout.gap1)
        for (i, s) in sectorOrder.enumerated() {
            let dam = damFor(s)
            t += [UInt8](repeating: 0x00, count: layout.idSync) + [0xA1, 0xA1, 0xA1]
            let idam = 128 + t.count
            ptrs[2 * i] = UInt8(idam & 0xFF)
            ptrs[2 * i + 1] = UInt8(idam >> 8) | 0x80
            let id: [UInt8] = [0xFE, UInt8(cylinder), UInt8(head), UInt8(s), 0x01]
            let idcrc = CRC16.ccitt([0xA1, 0xA1, 0xA1] + id)
            t += id + [UInt8(idcrc >> 8), UInt8(idcrc & 0xFF)]
            t += [UInt8](repeating: 0x4E, count: 22) + [UInt8](repeating: 0x00, count: 12)
            t += [0xA1, 0xA1, 0xA1, dam] + data
            let dcrc = CRC16.ccitt([0xA1, 0xA1, 0xA1, dam] + data)
            t += [UInt8(dcrc >> 8), UInt8(dcrc & 0xFF)]
            t += layout.gap3
        }
        precondition(128 + t.count < length, "track too long")
        t += [UInt8](repeating: 0x4E, count: length - 128 - t.count)
        if let last = layout.lastByte { t[t.count - 1] = last }
        return ptrs + t
    }
}

/// Jeff Vavasour's JV3 format: up to 2901 three byte sector headers
/// (track, sector, flags) followed by the sector data, possibly repeated.
public struct JV3Image: Sendable {
    public private(set) var bytes: [UInt8]
    struct Location: Sendable { var offset: Int; var size: Int; var doubleDensity: Bool; var flags: Int }
    private(set) var locations: [SectorAddress: Location] = [:]
    public private(set) var addresses: [SectorAddress] = []

    static let headerEntries = 2901
    static let blockHeader = 2901 * 3 + 1

    static func looksLikeJV3(_ b: [UInt8]) -> Bool {
        guard b.count > blockHeader else { return false }
        // track numbers must be sane and the write protect byte 0 or FF
        let wp = b[blockHeader - 1]
        guard wp == 0 || wp == 0xFF else { return false }
        for i in 0..<headerEntries where b[3 * i] != 0xFF {
            if b[3 * i] > 95 { return false }
        }
        return b[0] != 0xFF
    }

    public init(bytes: [UInt8]) throws {
        self.bytes = bytes
        var pos = 0
        while pos + Self.blockHeader <= bytes.count {
            let hdr = pos
            pos += Self.blockHeader
            var used = false
            for i in 0..<Self.headerEntries {
                let t = bytes[hdr + 3 * i], s = bytes[hdr + 3 * i + 1], f = bytes[hdr + 3 * i + 2]
                if t == 0xFF { continue }
                used = true
                let size = [256, 128, 1024, 512][Int(f & 3)]
                guard pos + size <= bytes.count else { throw DiskImageError.truncated }
                let a = SectorAddress(cylinder: Int(t), head: Int(f >> 4) & 1, sector: Int(s))
                if locations[a] == nil { addresses.append(a) }
                locations[a] = Location(offset: pos, size: size, doubleDensity: f & 0x80 != 0,
                                        flags: hdr + 3 * i + 2)
                pos += size
            }
            if !used { break }
        }
        addresses.sort()
    }

    public func read(_ a: SectorAddress) -> [UInt8]? {
        guard let l = locations[a] else { return nil }
        return Array(bytes[l.offset..<l.offset + l.size])
    }

    public func isDoubleDensity(_ a: SectorAddress) -> Bool {
        locations[a]?.doubleDensity ?? false
    }

    public mutating func write(_ a: SectorAddress, _ data: [UInt8]) throws {
        guard let l = locations[a] else { throw DiskImageError.noSuchSector(a) }
        guard data.count == l.size else { throw DiskImageError.sizeMismatch }
        bytes.replaceSubrange(l.offset..<l.offset + l.size, with: data)
    }

    /// Sets the data address mark in the sector's flags (bits 5-6): double
    /// density 00 = FB, 20 = F8; single density FB, FA, F9, F8.
    public mutating func setDataMark(_ a: SectorAddress, _ dam: UInt8) throws {
        guard let l = locations[a] else { throw DiskImageError.noSuchSector(a) }
        let bits: UInt8 = l.doubleDensity ? (dam == 0xF8 ? 0x20 : 0x00) : (0xFB - min(max(dam, 0xF8), 0xFB)) << 5
        bytes[l.flags] = bytes[l.flags] & ~0x60 | bits
    }
}
