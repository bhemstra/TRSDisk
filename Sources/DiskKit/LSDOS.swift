import Foundation

// LS-DOS 6 (and LDOS 5) file system.
//
// Layout, as written by LS-DOS FORMAT and used by SYS2/SYS3/FILPOSN:
//   - the directory cylinder is in byte 2 of the boot sector
//   - sector 0 of that cylinder is the GAT, sector 1 the HIT, the rest
//     holds directory entries (32 bytes, 8 per sector)
//   - a directory entry code (DEC) is entry<<5 | sector-2; the HIT has the
//     file name hash at offset DEC
//   - GAT byte n is the allocation bitmap of cylinder n (bit = granule)
//   - an extent is (cylinder, starting granule<<5 | granules-1); a file
//     has four extents in its primary entry (FPDE), the fifth pair links
//     to an extension entry (FXDE: FE, DEC) or is FF FF
//
// TRSDOS 2.3 (Model I) is laid out the same way. TRSDOS 1.3 (Model III)
// uses the same name hash and GAT bits but differs in:
//   - the directory track is in byte 1 of the boot sector
//   - directory entries are 48 bytes, 5 per sector ("(c) 1980 Tandy" in the
//     last 16 bytes); HIT index n is entry n % 5 of sector n / 5 + 2
//   - 13 extents of (track, starting granule<<5 | granules), which may run
//     on into the next tracks; the size is ERN * 256 + the EOF byte
//   - an entry's date is month (byte 1) and year - 1900 (byte 2), no day
//   - GAT bytes 60-BF lock tracks out; HIT bytes E0-FF hold the system
//     files' extents

public enum LSDOSError: Error, LocalizedError, Equatable {
    case notLSDOS
    case fileExists(String)
    case invalidName(String)
    case diskFull
    case directoryFull
    case notFound(String)
    case cannotWrite(String)

    public var errorDescription: String? {
        switch self {
        case .notLSDOS: "No LS-DOS, LDOS or TRSDOS directory found on this disk."
        case .fileExists(let n): "\(n) already exists on this disk."
        case .invalidName(let n): "\"\(n)\" is not a valid LS-DOS file name."
        case .diskFull: "There is not enough free space on the disk."
        case .directoryFull: "The directory is full."
        case .notFound(let n): "\(n) was not found."
        case .cannotWrite(let why): why + " TRSDisk doesn't change it."
        }
    }
}

public struct Geometry: Sendable, Equatable {
    public var cylinders: Int
    public var sides: Int
    public var sectorsPerTrack: Int
    public var firstSector: Int
    public var granulesPerTrack: Int
    public var directoryCylinder: Int
    public var doubleDensity: Bool

    public var granulesPerCylinder: Int { granulesPerTrack * sides }
    public var sectorsPerGranule: Int { sectorsPerTrack / granulesPerTrack }
    public var sectorsPerCylinder: Int { sectorsPerTrack * sides }
    public var totalGranules: Int { cylinders * granulesPerCylinder }
    public var bytesPerGranule: Int { sectorsPerGranule * 256 }
}

/// Date and time stamp of a directory entry. LS-DOS 6.3 keeps the time and
/// the full year in what used to be the access password field.
public struct FileDate: Sendable, Equatable, Hashable {
    public var year: Int
    public var month: Int
    public var day: Int
    public var hour: Int?
    public var minute: Int?

    public init(year: Int, month: Int, day: Int, hour: Int? = nil, minute: Int? = nil) {
        self.year = year
        self.month = month
        self.day = day
        self.hour = hour
        self.minute = minute
    }

    public init(_ date: Date, calendar: Calendar = .current) {
        let c = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: date)
        self.init(year: c.year!, month: c.month!, day: c.day!, hour: c.hour, minute: c.minute)
    }

    public var date: Date? {
        Calendar.current.date(from: DateComponents(year: year, month: month, day: max(day, 1),
                                                   hour: hour ?? 0, minute: minute ?? 0))
    }
}

public struct DirectoryEntry: Identifiable, Hashable, Sendable {
    public let dec: Int
    public let raw: [UInt8]
    public let size: Int
    public let granules: Int
    public let extents: [Extent]
    /// A TRSDOS 1.3 entry (48 bytes, Model III date)
    public internal(set) var model3 = false
    /// A NEWDOS/80 entry: no date, byte 1 holds flags
    public internal(set) var newdos = false

    public var id: Int { dec }

    public struct Extent: Hashable, Sendable {
        public var cylinder: Int
        public var startGranule: Int
        public var count: Int
    }

    public var name: String { LSDOSVolume.text(raw[5..<13]) }
    public var ext: String { LSDOSVolume.text(raw[13..<16]) }
    public var fileName: String { ext.isEmpty ? name : "\(name)/\(ext)" }
    /// Name as used on the Mac side: NAME.EXT
    public var hostName: String { ext.isEmpty ? name : "\(name).\(ext)" }

    public var isSystem: Bool { raw[0] & 0x40 != 0 }
    public var isInvisible: Bool { raw[0] & 0x08 != 0 }
    public var isPDS: Bool { raw[0] & 0x20 != 0 }
    public var protection: Int { Int(raw[0] & 7) }
    public var isModified: Bool { !model3 && raw[1] & (newdos ? 0x20 : 0x40) != 0 }
    public var recordLength: Int { raw[4] == 0 ? 256 : Int(raw[4]) }

    public static let protectionNames = ["FULL", "REMOVE", "RENAME", "WRITE",
                                         "UPDATE", "READ", "EXEC", "NO"]
    public var protectionName: String { Self.protectionNames[protection] }

    public var attributeString: String {
        var s = ""
        if isSystem { s += "S" }
        if isInvisible { s += "I" }
        if isPDS { s += "P" }
        if isModified { s += "+" }
        return s
    }

    /// The day is 0 on TRSDOS 1.3, which only keeps the month and year.
    public var date: FileDate? {
        if newdos { return nil }
        let month = Int(raw[1] & 0x0F)
        guard raw[2] != 0, (1...12).contains(month) else { return nil }
        // two digit years; TRSDOS 1.3 came out in 1980
        if model3 { return FileDate(year: (raw[2] < 80 ? 2000 : 1900) + Int(raw[2]), month: month, day: 0) }
        let day = Int(raw[2] >> 3)
        let low = Int(raw[2] & 7)
        let field = Int(raw[18]) | Int(raw[19]) << 8
        if field == 0x4296 || field == 0 {
            return FileDate(year: 1980 + low, month: month, day: day)   // old style
        }
        let c = Int(raw[19] & 0x1F)
        var y = ((low ^ c) & 7) * 32 + c                                    // 6.3.1 Level L
        if y >= 100 { y = c }                                               // Level H
        return FileDate(year: 1980 + y, month: month, day: day,
                        hour: Int(raw[18] >> 3),
                        minute: Int(raw[18] & 7) << 3 | Int(raw[19] >> 5))
    }
}

public enum GranuleState: Sendable, Equatable {
    case free
    case used               // allocated, no file found for it
    case file(Int)          // DEC of the owning file
    case directory
    case locked             // does not exist / locked out
}

public struct LSDOSVolume: Sendable {
    public enum DOS: Sendable { case lsdos, trsdos13, newdos80 }

    public internal(set) var image: DiskImage
    public let geometry: Geometry
    /// LS-DOS, LDOS and TRSDOS 2.3 share a layout; TRSDOS 1.3 and
    /// NEWDOS/80 differ
    public let dos: DOS
    /// Where a NEWDOS/80 disk keeps its lumps; the geometry then counts
    /// lumps as cylinders
    public internal(set) var newdos: Newdos80Layout?
    /// The logical drive on a hard disk; nil for a floppy
    public let partition: HardDiskPartition?

    /// Directory sectors that hold entries (the HIT can address 32 at most)
    public var entrySectors: Int

    /// The file system of one partition of a hard disk.
    public init(image: DiskImage, partition p: HardDiskPartition) throws {
        self.image = image
        partition = p
        dos = .lsdos
        newdos = nil
        geometry = Geometry(cylinders: p.cylinders, sides: p.sides, sectorsPerTrack: p.sectorsPerTrack,
                            firstSector: 0, granulesPerTrack: p.granulesPerTrack,
                            directoryCylinder: p.directoryCylinder, doubleDensity: true)
        // the directory is as long as DIR/SYS, not the whole cylinder
        entrySectors = min(geometry.sectorsPerCylinder - 2, 32)
        guard let dirsys = rawEntry(1), dirsys[0] & 0x10 != 0,
              Self.text(dirsys[5..<13]) == "DIR", Self.text(dirsys[13..<16]) == "SYS"
        else { throw LSDOSError.notLSDOS }
        let sectors = Int(dirsys[20]) | Int(dirsys[21]) << 8
        entrySectors = min(entrySectors, max(2, sectors - 2))
    }

    /// The file system of a floppy, or of the first partition of a hard disk.
    public init(image: DiskImage) throws {
        if case .hdv(let h) = image {
            guard let p = HardDiskPartition.find(in: h).first else { throw LSDOSError.notLSDOS }
            self = try LSDOSVolume(image: image, partition: p)
            return
        }
        if let v = try? LSDOSVolume(lsdos: image) {
            // a NEWDOS/80 disk with 10 sectors and 2 granules to a lump reads as both
            let version = v.gat[0xCB]
            self = (version == 0x80 || version == 0x82) ? Self.newdos80(image) ?? v : v
        } else if let v = try? LSDOSVolume(trsdos13: image) {
            self = v
        } else if let v = Self.newdos80(image) {
            self = v
        } else {
            throw LSDOSError.notLSDOS
        }
    }

    /// Refuses changes to a disk TRSDisk can't write safely
    func writable() throws {
        if let why = writeRefusal { throw LSDOSError.cannotWrite(why) }
    }

    private init(lsdos image: DiskImage) throws {
        self.image = image
        partition = nil
        dos = .lsdos
        newdos = nil
        guard let t0 = image.addresses.filter({ $0.cylinder == 0 && $0.head == 0 }).first,
              let boot = image.read(t0), boot.count >= 3 else { throw LSDOSError.notLSDOS }
        let first = t0.sector
        let dircyl = Int(boot[2])
        let track1 = image.addresses.filter { $0.cylinder == 1 && $0.head == 0 }
        let spt = track1.isEmpty ? image.addresses.filter { $0.cylinder == 0 && $0.head == 0 }.count
                                 : track1.count
        let lastCyl = (image.addresses.map(\.cylinder).max() ?? 0)
        guard spt > 0, dircyl > 0, dircyl <= lastCyl,
              let gat = image.read(SectorAddress(cylinder: dircyl, head: 0, sector: first)),
              gat.count == 256 else { throw LSDOSError.notLSDOS }
        let cfg = gat[0xCD]
        let hasSide1 = image.addresses.contains { $0.cylinder == 1 && $0.head == 1 }
        let sides = (cfg & 0x20 != 0 && hasSide1) ? 2 : 1
        var gpt = Int(cfg & 7) + 1
        if cfg == 0 || spt % gpt != 0 { gpt = spt >= 18 ? 3 : 2 }
        var cylinders = Int(gat[0xCC]) + 35
        if cylinders > lastCyl + 1 || gat[0xCC] > 0x60 { cylinders = lastCyl + 1 }
        let dd = image.isDoubleDensity(SectorAddress(cylinder: dircyl, head: 0, sector: first))
        geometry = Geometry(cylinders: cylinders, sides: sides, sectorsPerTrack: spt,
                            firstSector: first, granulesPerTrack: gpt,
                            directoryCylinder: dircyl, doubleDensity: dd)
        let dirSectors = image.addresses.filter { $0.cylinder == dircyl && $0.head < sides }.count
        entrySectors = max(0, min(dirSectors - 2, 32))
        // An LS-DOS directory has DIR/SYS in DEC 1 (second dir sector, entry 0)
        guard entrySectors > 1,
              let dirsys = rawEntry(1), dirsys[0] & 0x10 != 0,
              Self.text(dirsys[5..<13]) == "DIR", Self.text(dirsys[13..<16]) == "SYS"
        else { throw LSDOSError.notLSDOS }
    }

    private init(trsdos13 image: DiskImage) throws {
        self.image = image
        partition = nil
        dos = .trsdos13
        newdos = nil
        guard let t0 = image.addresses.filter({ $0.cylinder == 0 && $0.head == 0 }).first,
              let boot = image.read(t0), boot.count >= 3 else { throw LSDOSError.notLSDOS }
        let first = t0.sector
        let dirtrack = Int(boot[1] & 0x7F)
        let lastCyl = image.addresses.map(\.cylinder).max() ?? 0
        let spt = image.addresses.filter { $0.cylinder == 1 && $0.head == 0 }.count
        let dd = image.isDoubleDensity(SectorAddress(cylinder: dirtrack, head: 0, sector: first))
        let spg = dd ? 3 : 2
        guard dirtrack > 0, dirtrack <= lastCyl, spt > 2, spt % spg == 0 else { throw LSDOSError.notLSDOS }
        geometry = Geometry(cylinders: lastCyl + 1, sides: 1, sectorsPerTrack: spt, firstSector: first,
                            granulesPerTrack: spt / spg, directoryCylinder: dirtrack, doubleDensity: dd)
        entrySectors = spt - 2
        // every directory sector ends in the copyright
        guard (2..<spt).allSatisfy({ Array(sector(dirtrack, $0)[240..<254]) == Array("(c) 1980 Tandy".utf8) })
        else { throw LSDOSError.notLSDOS }
    }

    // MARK: sectors

    /// Image address of sector n of a cylinder (sectors counted over all
    /// sides, from 0)
    func address(cylinder: Int, logical n: Int) -> SectorAddress {
        if let partition { return partition.physical(cylinder: cylinder, sector: n) }
        if let nd = newdos { return nd.physical(linear: cylinder * nd.sectorsPerLump + n) }
        return SectorAddress(cylinder: cylinder, head: n / geometry.sectorsPerTrack,
                             sector: n % geometry.sectorsPerTrack + geometry.firstSector)
    }

    /// The volume's sectors as LS-DOS numbers them: cylinder, side and
    /// sector. For a floppy these are the image's own addresses.
    public var logicalAddresses: [SectorAddress] {
        guard partition != nil else { return image.addresses }
        let g = geometry
        return (0..<g.cylinders).flatMap { c in
            (0..<g.sides).flatMap { s in
                (0..<g.sectorsPerTrack).map { SectorAddress(cylinder: c, head: s, sector: $0) }
            }
        }
    }

    /// Reads a sector by its logical address (see `logicalAddresses`)
    public func readLogical(_ a: SectorAddress) -> [UInt8]? {
        guard partition != nil else { return image.read(a) }
        return image.read(address(cylinder: a.cylinder, logical: a.head * geometry.sectorsPerTrack + a.sector))
    }

    func sector(_ cylinder: Int, _ n: Int) -> [UInt8] {
        image.read(address(cylinder: cylinder, logical: n)) ?? [UInt8](repeating: 0, count: 256)
    }

    mutating func putSector(_ cylinder: Int, _ n: Int, _ data: [UInt8]) throws {
        try image.write(address(cylinder: cylinder, logical: n), data)
    }

    public var gat: [UInt8] { sector(geometry.directoryCylinder, 0) }
    public var hit: [UInt8] { sector(geometry.directoryCylinder, 1) }

    public var diskName: String { Self.text(gat[0xD0..<0xD8]) }
    public var diskDate: String { Self.text(gat[0xD8..<0xE0]) }

    // MARK: directory

    func rawEntry(_ dec: Int) -> [UInt8]? {
        if dos == .trsdos13 {
            guard dec >= 0, dec < entrySectors * 5 else { return nil }
            let sec = sector(geometry.directoryCylinder, dec / 5 + 2)
            return Array(sec[dec % 5 * 48..<dec % 5 * 48 + 48])
        }
        let s = dec & 0x1F
        guard s < entrySectors else { return nil }
        let sec = sector(geometry.directoryCylinder, s + 2)
        let off = (dec >> 5) * 32
        return Array(sec[off..<off + 32])
    }

    mutating func putEntry(_ dec: Int, _ e: [UInt8]) throws {
        if dos == .trsdos13 {
            var sec = sector(geometry.directoryCylinder, dec / 5 + 2)
            sec.replaceSubrange(dec % 5 * 48..<dec % 5 * 48 + 48, with: e)
            try putSector(geometry.directoryCylinder, dec / 5 + 2, sec)
            return
        }
        let s = dec & 0x1F
        var sec = sector(geometry.directoryCylinder, s + 2)
        sec.replaceSubrange((dec >> 5) * 32..<(dec >> 5) * 32 + 32, with: e)
        try putSector(geometry.directoryCylinder, s + 2, sec)
    }

    /// The extents of a file, following FXDE links; also returns the DECs of
    /// the extension entries.
    func extents(of raw: [UInt8]) -> ([DirectoryEntry.Extent], [Int]) {
        var out: [DirectoryEntry.Extent] = []
        if dos == .trsdos13 {
            for i in 0..<13 {
                let c = raw[22 + 2 * i], g = raw[23 + 2 * i]
                if c == 0xFF { break }
                if g & 0x1F > 0 { out.append(.init(cylinder: Int(c), startGranule: Int(g >> 5), count: Int(g & 0x1F))) }
            }
            return (out, [])
        }
        var fxdes: [Int] = []
        var e = raw
        for _ in 0..<32 {           // guard against link loops
            var next: Int?
            for i in 0..<5 {
                let c = e[22 + 2 * i], g = e[23 + 2 * i]
                if c == 0xFF { break }
                if c == 0xFE { next = Int(g); break }
                out.append(.init(cylinder: Int(c), startGranule: Int(g >> 5),
                                 count: Int(g & 0x1F) + 1))
            }
            guard let n = next, let x = rawEntry(n), x[0] & 0x90 == 0x90 else { break }
            fxdes.append(n)
            e = x
        }
        return (out, fxdes)
    }

    public var entries: [DirectoryEntry] {
        var list: [DirectoryEntry] = []
        let model3 = dos == .trsdos13
        for dec in 0..<(model3 ? entrySectors * 5 : 256) {
            guard let raw = rawEntry(dec), raw[0] & 0x90 == 0x10 else { continue }
            let (ext, _) = extents(of: raw)
            let ern = Int(raw[20]) | Int(raw[21]) << 8
            let size = model3 || raw[3] == 0 ? ern * 256 + (model3 ? Int(raw[3]) : 0)
                                             : max(0, ern - 1) * 256 + Int(raw[3])
            list.append(DirectoryEntry(dec: dec, raw: raw, size: size,
                                       granules: ext.reduce(0) { $0 + $1.count },
                                       extents: ext, model3: model3, newdos: dos == .newdos80))
        }
        return list
    }

    public func entry(named name: String) -> DirectoryEntry? {
        entries.first { $0.fileName == name.uppercased() }
    }

    /// Absolute granule numbers (cylinder * granules per cylinder + granule)
    func granules(_ ext: [DirectoryEntry.Extent]) -> [Int] {
        ext.flatMap { x in
            (0..<x.count).map { x.cylinder * geometry.granulesPerCylinder + x.startGranule + $0 }
        }
    }

    public func read(_ e: DirectoryEntry) -> [UInt8] {
        var data: [UInt8] = []
        data.reserveCapacity(e.granules * geometry.bytesPerGranule)
        for g in granules(e.extents) {
            let cyl = g / geometry.granulesPerCylinder
            let gi = g % geometry.granulesPerCylinder
            for k in 0..<geometry.sectorsPerGranule {
                data += sector(cyl, gi * geometry.sectorsPerGranule + k)
            }
        }
        return Array(data.prefix(e.size))
    }

    // MARK: allocation

    public var allocationMap: [[GranuleState]] {
        let g = gat, gpc = geometry.granulesPerCylinder
        var map: [[GranuleState]] = (0..<geometry.cylinders).map { c in
            (0..<gpc).map { i in
                g[c] & (1 << i) != 0 ? .used : .free
            }
        }
        for i in 0..<gpc where map.indices.contains(geometry.directoryCylinder) {
            map[geometry.directoryCylinder][i] = .directory
        }
        for e in entries where e.fileName != "DIR/SYS" {
            for a in granules(e.extents) {
                let c = a / gpc, i = a % gpc
                if map.indices.contains(c), map[c][i] != .directory { map[c][i] = .file(e.dec) }
            }
        }
        return map
    }

    public var freeGranules: Int {
        let g = gat
        return (0..<geometry.cylinders).reduce(0) { n, c in
            n + (0..<geometry.granulesPerCylinder).filter { g[c] & (1 << $0) == 0 }.count
        }
    }

    public var freeBytes: Int { freeGranules * geometry.bytesPerGranule }

    // MARK: names

    static func text<C: Collection>(_ bytes: C) -> String where C.Element == UInt8 {
        String(decoding: bytes.map { (0x20..<0x7F).contains($0) ? $0 : 0x3F }, as: UTF8.self)
            .trimmingCharacters(in: .whitespaces)
    }

    /// LS-DOS file name hash, stored in the HIT
    public static func hash(_ name11: [UInt8]) -> UInt8 {
        var c: UInt8 = 0
        for b in name11 {
            let x = c ^ b
            c = x << 1 | x >> 7
        }
        return c == 0 ? 1 : c
    }

    /// Validates and normalises "NAME/EXT" (or "NAME.EXT") to 11 bytes.
    public static func encodeName(_ spec: String) throws -> [UInt8] {
        let s = spec.uppercased().replacingOccurrences(of: ".", with: "/")
        let parts = s.split(separator: "/", omittingEmptySubsequences: false)
        guard (1...2).contains(parts.count) else { throw LSDOSError.invalidName(spec) }
        let name = String(parts[0]), ext = parts.count > 1 ? String(parts[1]) : ""
        func ok(_ p: String, _ max: Int, _ min: Int) -> Bool {
            p.count >= min && p.count <= max
                && p.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber) }
                && (p.first.map { $0.isLetter } ?? true)
        }
        guard ok(name, 8, 1), ok(ext, 3, 0) else { throw LSDOSError.invalidName(spec) }
        return Array((name.padding(toLength: 8, withPad: " ", startingAt: 0)
                      + ext.padding(toLength: 3, withPad: " ", startingAt: 0)).utf8)
    }

    /// Makes a valid LS-DOS name from a Mac file name ("my file.txt" -> MYFILE/TXT).
    public static func suggestedName(for hostName: String) -> String {
        let url = URL(fileURLWithPath: hostName)
        func clean(_ s: String, _ n: Int) -> String {
            String(s.uppercased().filter { $0.isASCII && ($0.isLetter || $0.isNumber) }.prefix(n))
        }
        var name = clean(url.deletingPathExtension().lastPathComponent, 8)
        if name.first.map({ !$0.isLetter }) ?? true { name = String(("F" + name).prefix(8)) }
        var ext = clean(url.pathExtension, 3)
        if ext.first.map({ !$0.isLetter }) ?? false { ext = String(("X" + ext).prefix(3)) }
        return ext.isEmpty ? name : "\(name)/\(ext)"
    }

    // MARK: writing

    /// Directory slots in the order LS-DOS hands them out to user files;
    /// DECs 00-07 and 20-27 are reserved for BOOT, DIR and SYS0-SYS13.
    func freeSlots(excluding taken: Set<Int> = []) -> [Int] {
        let h = hit
        if dos == .trsdos13 {
            return (0..<entrySectors * 5).filter { dec in
                h[dec] == 0 && !taken.contains(dec) && (rawEntry(dec).map { $0[0] & 0x10 == 0 } ?? false)
            }
        }
        if dos == .newdos80 {
            let reserved = newdos80Reserved
            return (0..<256).filter { dec in
                (dec & 0x1F) < entrySectors && !reserved.contains(dec) && h[dec] == 0 && !taken.contains(dec)
                    && (rawEntry(dec).map { $0[0] & 0x10 == 0 } ?? false)
            }
        }
        let order = Array(0x28...0xFF) + Array(0x08...0x1F)
        return order.filter { dec in
            (dec & 0x1F) < entrySectors && h[dec] == 0 && !taken.contains(dec)
                && (rawEntry(dec).map { $0[0] & 0x10 == 0 } ?? false)
        }
    }

    /// Free directory entries (a file with more than four extents needs more
    /// than one)
    public var freeEntries: Int { freeSlots().count }

    /// Adds a file. Fails when the name exists; remove the old one first.
    @discardableResult
    public mutating func addFile(named spec: String, data: [UInt8],
                                 date: FileDate = FileDate(Date())) throws -> DirectoryEntry {
        try writable()
        let name11 = try Self.encodeName(spec)
        let display = Self.text(name11[0..<8]) + (name11[8] == 0x20 ? "" : "/" + Self.text(name11[8..<11]))
        if entry(named: display) != nil { throw LSDOSError.fileExists(display) }

        let geo = geometry
        let sectors = (data.count + 255) / 256
        let needed = (sectors + geo.sectorsPerGranule - 1) / geo.sectorsPerGranule

        // allocate granules: the first free run that is long enough, else
        // first fit run by run (LS-DOS does much the same, cylinder by cylinder)
        var gatBytes = gat
        let model3 = dos == .trsdos13
        // TRSDOS 1.3's lockout table, NEWDOS/80's existence table (up to 96 lumps)
        let lockout = model3 || (newdos.map { $0.imageLumps <= 96 } ?? false)
        // a floppy image may lack sectors (damaged when imaged): skip their granules
        let present: Set<SectorAddress>? = image.isHardDisk ? nil : Set(image.addresses)
        func isFree(_ a: Int) -> Bool {
            let c = a / geo.granulesPerCylinder, gi = a % geo.granulesPerCylinder, bit = UInt8(1 << gi)
            guard c != geo.directoryCylinder, gatBytes[c] & bit == 0,
                  !(lockout && gatBytes[0x60 + c] & bit != 0) else { return false }
            return present.map { p in
                (0..<geo.sectorsPerGranule).allSatisfy { p.contains(address(cylinder: c, logical: gi * geo.sectorsPerGranule + $0)) }
            } ?? true
        }
        let free = (0..<geo.totalGranules).filter(isFree)
        guard free.count >= needed else { throw LSDOSError.diskFull }
        var runs: [[Int]] = []
        for a in free {
            if let last = runs.last?.last, last + 1 == a { runs[runs.count - 1].append(a) }
            else { runs.append([a]) }
        }
        var chosen: [Int] = []
        if let run = runs.first(where: { $0.count >= needed }) {
            chosen = Array(run.prefix(needed))
        } else {
            for run in runs where chosen.count < needed {
                chosen += run.prefix(needed - chosen.count)
            }
        }
        // extents: contiguous, at most 32 granules (31 on TRSDOS 1.3, where
        // they may run on into the next tracks), start granule < 8
        var extents: [DirectoryEntry.Extent] = []
        for a in chosen {
            if var x = extents.last,
               x.cylinder * geo.granulesPerCylinder + x.startGranule + x.count == a, x.count < (model3 ? 31 : 32) {
                x.count += 1
                extents[extents.count - 1] = x
            } else {
                extents.append(.init(cylinder: a / geo.granulesPerCylinder,
                                     startGranule: a % geo.granulesPerCylinder, count: 1))
            }
        }
        let chunks = stride(from: 0, to: max(extents.count, 1), by: 4).map {
            Array(extents[$0..<min($0 + 4, extents.count)])
        }
        var slots = freeSlots()
        guard slots.count >= chunks.count else { throw LSDOSError.directoryFull }
        // NEWDOS/80 puts a new file in the directory sector its hash picks
        if dos == .newdos80, let p = slots.filter({ $0 & 0x1F == Int(Self.hash(name11) & 0x1F) % entrySectors }).min() {
            slots = [p] + slots.filter { $0 != p }
        }
        if model3 {
            guard extents.count <= 13 else { throw LSDOSError.diskFull }   // too scattered
            guard let slot = slots.first else { throw LSDOSError.directoryFull }
            try writeData(data, extents)
            var e = [UInt8](repeating: 0xFF, count: 48)
            e.replaceSubrange(0..<5, with: [0x10, UInt8(date.month), UInt8(date.year % 100),
                                            UInt8(data.count & 0xFF), 0])
            e.replaceSubrange(5..<16, with: name11)
            e.replaceSubrange(16..<20, with: [0xEF, 0x5C, 0xEF, 0x5C])          // no passwords
            let full = data.count / 256                                       // whole sectors
            e.replaceSubrange(20..<22, with: [UInt8(full & 0xFF), UInt8(full >> 8)])
            for (i, x) in extents.enumerated() {
                e.replaceSubrange(22 + 2 * i..<24 + 2 * i, with: [UInt8(x.cylinder), UInt8(x.startGranule << 5 | x.count)])
            }
            try putEntry(slot, e)
            var h = hit
            h[slot] = Self.hash(name11)
            try putSector(geo.directoryCylinder, 1, h)
            var g = gat
            for a in chosen { g[a / geo.granulesPerCylinder] |= UInt8(1 << (a % geo.granulesPerCylinder)) }
            try putSector(geo.directoryCylinder, 0, g)
            return entries.first { $0.dec == slot }!
        }

        try writeData(data, extents)
        for a in chosen { gatBytes[a / geo.granulesPerCylinder] |= UInt8(1 << (a % geo.granulesPerCylinder)) }

        // directory entries: FPDE plus FXDEs for every further 4 extents
        let h = Self.hash(name11)
        var hitBytes = hit
        func pairs(_ xs: [DirectoryEntry.Extent], link: Int?) -> [UInt8] {
            var p: [UInt8] = []
            for x in xs { p += [UInt8(x.cylinder), UInt8(x.startGranule << 5 | (x.count - 1))] }
            while p.count < 8 { p += [0xFF, 0xFF] }
            return p + (link.map { [0xFE, UInt8($0)] } ?? [0xFF, 0xFF])
        }
        var fpde = [UInt8](repeating: 0, count: 32)
        fpde[0] = 0x10
        fpde[1] = 0x40 | UInt8(date.month)                          // modified + month
        let y = max(0, min(99, date.year - 1980))
        let c = y & 0x1F, q = y >> 5
        fpde[2] = UInt8(date.day << 3 | ((c ^ q) & 7))
        let newdos2 = dos == .newdos80 && newdos?.version != 0x80
        fpde[3] = UInt8(data.count & 0xFF)
        fpde[4] = 0                                                  // LRL 256
        fpde.replaceSubrange(5..<16, with: name11)
        fpde[16] = 0x96; fpde[17] = 0x42                             // no password
        let hour = date.hour ?? 0, minute = date.minute ?? 0
        fpde[18] = UInt8(hour << 3 | minute >> 3)
        fpde[19] = UInt8((minute & 7) << 5 | c)
        if dos == .newdos80 {
            // no dates: byte 1 flags (version 2 sets "written"), byte 2 unused
            fpde[1] = newdos2 ? 0x20 : 0
            fpde[2] = 0
            fpde[18] = 0x96; fpde[19] = 0x42
        }
        fpde[20] = UInt8(sectors & 0xFF)
        fpde[21] = UInt8(sectors >> 8)
        fpde.replaceSubrange(22..<32, with: pairs(chunks[0], link: chunks.count > 1 ? slots[1] : nil))
        try putEntry(slots[0], fpde)
        hitBytes[slots[0]] = h
        for k in 1..<chunks.count {
            var fxde = [UInt8](repeating: 0, count: 32)
            fxde[0] = 0x90
            fxde[1] = UInt8(slots[0])                                // link back to FPDE
            fxde.replaceSubrange(22..<32, with: pairs(chunks[k], link: k + 1 < chunks.count ? slots[k + 1] : nil))
            try putEntry(slots[k], fxde)
            hitBytes[slots[k]] = h
        }
        try putSector(geo.directoryCylinder, 1, hitBytes)
        var g = gat
        g.replaceSubrange(0..<geo.cylinders, with: gatBytes[0..<geo.cylinders])
        try putSector(geo.directoryCylinder, 0, g)
        return entries.first { $0.dec == slots[0] }!
    }

    /// Writes a file's data into the granules of its extents, padding the
    /// last one with zeros. TRSDOS 1.3 writes file data with the F8 data
    /// mark and reads FB sectors as empty.
    mutating func writeData(_ data: [UInt8], _ extents: [DirectoryEntry.Extent]) throws {
        let geo = geometry
        for (i, a) in granules(extents).enumerated() {
            let cyl = a / geo.granulesPerCylinder, gi = a % geo.granulesPerCylinder
            for k in 0..<geo.sectorsPerGranule {
                let n = i * geo.sectorsPerGranule + k
                var chunk = n * 256 < data.count ? Array(data[(n * 256)..<min(data.count, n * 256 + 256)]) : []
                chunk += [UInt8](repeating: 0, count: 256 - chunk.count)
                if dos == .trsdos13 {
                    try image.write(address(cylinder: cyl, logical: gi * geo.sectorsPerGranule + k), chunk,
                                    dataMark: 0xF8)
                } else {
                    try putSector(cyl, gi * geo.sectorsPerGranule + k, chunk)
                }
            }
        }
    }

    /// Replaces the contents of a file, keeping its name, attributes, record
    /// length and update password. Nothing changes when the new data does
    /// not fit.
    @discardableResult
    public mutating func replaceFile(_ old: DirectoryEntry, data: [UInt8],
                                     date: FileDate = FileDate(Date())) throws -> DirectoryEntry {
        try writable()
        var v = self
        try v.remove(old)
        let e = try v.addFile(named: old.fileName, data: data, date: date)
        var raw = e.raw
        raw[0] = (raw[0] & 0x90) | (old.raw[0] & 0x6F)              // S, P, I, protection
        raw[4] = old.raw[4]                                          // LRL
        raw[16] = old.raw[16]; raw[17] = old.raw[17]                 // update password
        try v.putEntry(e.dec, raw)
        self = v
        return entries.first { $0.dec == e.dec }!
    }

    /// Removes a file the way SYS10 does: free its granules, clear the "in
    /// use" bit of its entries and their HIT bytes.
    public mutating func remove(_ e: DirectoryEntry) throws {
        try writable()
        guard let raw = rawEntry(e.dec), raw[0] & 0x10 != 0 else {
            throw LSDOSError.notFound(e.fileName)
        }
        let (ext, fxdes) = extents(of: raw)
        var g = gat
        for a in granules(ext) {
            let c = a / geometry.granulesPerCylinder
            if c < geometry.cylinders, c != geometry.directoryCylinder {
                g[c] &= ~UInt8(1 << (a % geometry.granulesPerCylinder))
            }
        }
        var h = hit
        for dec in [e.dec] + fxdes {
            if var x = rawEntry(dec) {
                x[0] &= ~0x10
                try putEntry(dec, x)
            }
            h[dec] = 0
        }
        try putSector(geometry.directoryCylinder, 1, h)
        try putSector(geometry.directoryCylinder, 0, g)
    }

    public mutating func rename(_ e: DirectoryEntry, to spec: String) throws {
        try writable()
        let name11 = try Self.encodeName(spec)
        let newName = Self.text(name11[0..<8]) + (name11[8] == 0x20 ? "" : "/" + Self.text(name11[8..<11]))
        if newName != e.fileName, entry(named: newName) != nil { throw LSDOSError.fileExists(newName) }
        guard var raw = rawEntry(e.dec) else { throw LSDOSError.notFound(e.fileName) }
        raw.replaceSubrange(5..<16, with: name11)
        try putEntry(e.dec, raw)
        let (_, fxdes) = extents(of: raw)
        var h = hit
        for dec in [e.dec] + fxdes { h[dec] = Self.hash(name11) }
        try putSector(geometry.directoryCylinder, 1, h)
    }

    public mutating func setAttributes(_ e: DirectoryEntry, system: Bool, invisible: Bool,
                                       protection: Int) throws {
        try writable()
        guard var raw = rawEntry(e.dec) else { throw LSDOSError.notFound(e.fileName) }
        raw[0] = (raw[0] & 0xB0) | (system ? 0x40 : 0) | (invisible ? 0x08 : 0) | UInt8(protection & 7)
        try putEntry(e.dec, raw)
    }

    public mutating func setDiskName(_ name: String) throws {
        try writable()
        var g = gat
        let n = String(name.uppercased().filter { $0.isASCII && !$0.isNewline }.prefix(8))
        g.replaceSubrange(0xD0..<0xD8, with: Array(n.padding(toLength: 8, withPad: " ", startingAt: 0).utf8))
        try putSector(geometry.directoryCylinder, 0, g)
    }

    /// Writes raw bytes to a sector (sector editor).
    public mutating func writeSector(_ a: SectorAddress, _ data: [UInt8]) throws {
        try image.write(a, data)
    }
}
