import Foundation

// MNFS, the native file system of MyDOS/80 (Jim McCusker, 2026): folders,
// long names, 32 bit sizes, and every piece of metadata stored twice.
// Read-only. The format is a draft (revision 2) that may still change; the
// layout below was worked out from volumes made by MyDOS/80 0.10 RC4/RC5
// and checked against "MyDOS/80 - Under the Hood", chapter 11.
//
// Everything is in 256 byte blocks (LSNs). Every metadata block except the
// superblock is a mirrored pair: copy A, then copy B in the next block; a
// reader takes A when its magic and CRC are good, else B. All CRCs are
// CRC-16/CCITT-FALSE over the block minus its last two bytes, stored
// little-endian in those two.
//
//   superblock  LSN 0, a byte-identical backup in the last block.
//               00 'MNFS', 04 version, 06 log2 block size (8), 07 log2
//               cluster size k, 08 blocks (LE32), 0C first data LSN,
//               14 bitmap LSN, 18 bitmap pairs, 1C intent LSN,
//               2C volume ID (8), 34 label (16), 48 free hint (stale),
//               4E bit 0 bootable, 50 boot pointer LSN (LE32) + 54 blocks,
//               80-BF inode 0, the inode table
//   bitmap      'BM', then one bit per cluster from byte 2, low bit first
//               (2016 clusters a pair)
//   intent      'MNIR': the last operation (not needed for reading)
//   inode       64 bytes, 4 to a block of the inode table; inode n is in
//               the table's pair n/4 at (n%4)*64. 00 type (1 file,
//               2 folder), 01 attributes, 04 size (LE32), 08 parent
//               folder, 0A 8.3 alias, 18 modified, 1C created, 20 six
//               extents (cluster LE16, count LE16), 38 first overflow
//               block (FFFF none), 3E CRC over bytes 0-3D.
//               Inode 1 is the root, inode 2 the bad cluster file.
//   time        LE32: high 16 bits days since 1970-01-01, low 16 bits
//               seconds since midnight UTC / 2; 0 when the clock was unset
//   folder      a file of 'DB' blocks: 02 owner inode, entries from 06:
//               length, flags, inode (LE16), name hash, 11 byte alias,
//               name length n, n bytes of name (n = 0: the alias is the
//               name). A zero length ends the block.
//   cluster c   LSN = first data LSN + (c << k)

/// Where an MNFS volume starts on an image, in 256 byte blocks counted
/// linearly over the whole disk
public struct MNFSLocation: Sendable, Hashable, Identifiable {
    public var firstBlock: Int
    public var blocks: Int
    public var label: String
    public var id: Int { firstBlock }
}

public struct MNFSExtent: Sendable, Hashable {
    public var cluster: Int
    public var count: Int
}

/// One name in an MNFS folder, with what its inode says
public struct MNFSEntry: Identifiable, Hashable, Sendable {
    public var inode: Int
    /// The long name, or NAME.EXT made from the alias
    public var name: String
    /// The 8.3 alias, as NAME/EXT
    public var alias: String
    public var hasLongName: Bool
    public var isDirectory: Bool
    public var size: Int
    public var attributes: UInt8
    public var modified: Date?
    public var created: Date?
    public var parent: Int
    public var extents: [MNFSExtent]
    public var overflow: Int?
    public var id: Int { inode }

    public var isReadOnly: Bool { attributes & 0x01 != 0 }
    public var isSystem: Bool { attributes & 0x02 != 0 }
    public var isHidden: Bool { attributes & 0x04 != 0 }
    public var isArchive: Bool { attributes & 0x08 != 0 }
    public var isExecutable: Bool { attributes & 0x10 != 0 }

    /// "RSHAX", a letter for each attribute set
    public var attributeString: String {
        zip("RSHAX", [isReadOnly, isSystem, isHidden, isArchive, isExecutable])
            .map { $1 ? String($0) : "" }.joined()
    }

    /// A name for the file on the Mac
    public var hostName: String { name.replacingOccurrences(of: "/", with: ":") }
}

public enum MNFSError: Error, LocalizedError, Equatable {
    case notMNFS
    case damaged(String)
    case unsupported(String)

    public var errorDescription: String? {
        switch self {
        case .notMNFS: "This is not an MNFS (MyDOS/80) volume."
        case .damaged(let s): "Damaged MNFS volume: \(s)."
        case .unsupported(let s): "Not supported yet: \(s)."
        }
    }
}

public struct MNFSVolume: Sendable {
    public let image: DiskImage
    public let location: MNFSLocation
    /// Block n of the image (a floppy's sectors in track, side, sector order)
    private let blockAddresses: [SectorAddress]

    public let version: Int
    public let clusterShift: Int
    public let blocks: Int
    public let firstDataBlock: Int
    public let bitmapBlock: Int
    public let bitmapPairs: Int
    public let intentBlock: Int
    public let volumeID: [UInt8]
    public let label: String
    public let isBootable: Bool
    public let bootPointer: (block: Int, count: Int)
    public let superblock: [UInt8]

    public static let rootInode = 1

    /// Whether the volume is read through its backup superblock (the
    /// first block can't be read or is not a valid superblock)
    public let usesBackupSuperblock: Bool

    public init(image: DiskImage, location: MNFSLocation? = nil) throws {
        let addresses = Self.blockAddresses(image)
        let first = location?.firstBlock ?? 0
        var sb = first < addresses.count ? Self.readable(image, addresses[first]) : nil
        var backup = false
        if sb.map(Self.isSuperblock) != true {
            // MyDOS's boot loader falls back on the copy in the last block
            let last = first + (location?.blocks ?? 0) - 1
            guard location != nil, last > first, last < addresses.count,
                  let b = Self.readable(image, addresses[last]), Self.isSuperblock(b),
                  Int(Self.le32(b, 0x08)) == location!.blocks else { throw MNFSError.notMNFS }
            sb = b
            backup = true
        }
        guard let sb else { throw MNFSError.notMNFS }
        usesBackupSuperblock = backup
        self.image = image
        self.blockAddresses = addresses
        superblock = sb
        version = Int(sb[4])
        clusterShift = Int(sb[7])
        blocks = Int(Self.le32(sb, 0x08))
        firstDataBlock = Int(Self.le16(sb, 0x0C))
        bitmapBlock = Int(Self.le32(sb, 0x14))
        bitmapPairs = Int(Self.le16(sb, 0x18))
        intentBlock = Int(Self.le32(sb, 0x1C))
        volumeID = Array(sb[0x2C..<0x34])
        label = String(decoding: sb[0x34..<0x44], as: UTF8.self).trimmingCharacters(in: .whitespaces)
        isBootable = sb[0x4E] & 1 != 0
        bootPointer = (Int(Self.le32(sb, 0x50)), Int(Self.le16(sb, 0x54)))
        self.location = MNFSLocation(firstBlock: first, blocks: blocks, label: label)
        guard clusterShift <= 7, blocks > firstDataBlock, first + blocks <= addresses.count + 1 else {
            throw MNFSError.notMNFS
        }
    }

    // MARK: finding volumes

    static func le16(_ b: [UInt8], _ o: Int) -> UInt16 { UInt16(b[o]) | UInt16(b[o + 1]) << 8 }
    static func le32(_ b: [UInt8], _ o: Int) -> UInt32 {
        UInt32(le16(b, o)) | UInt32(le16(b, o + 2)) << 16
    }

    static func sealed(_ b: [UInt8]) -> Bool {
        b.count >= 2 && CRC16.ccitt(b[0..<(b.count - 2)]) == le16(b, b.count - 2)
    }

    static func isSuperblock(_ b: [UInt8]) -> Bool {
        b.count == 256 && Array(b[0..<4]) == Array("MNFS".utf8) && b[6] == 8 && sealed(b)
    }

    /// A sector as a controller would read it: nil when it is missing or
    /// its data CRC is bad
    static func readable(_ image: DiskImage, _ a: SectorAddress) -> [UInt8]? {
        if case .dmk(let d) = image, !d.dataCRCIsValid(a) { return nil }
        return image.read(a)
    }

    /// The image's blocks in linear order: a hard disk's by cylinder, head
    /// and sector, a floppy's sectors sorted by track, side and sector.
    static func blockAddresses(_ image: DiskImage) -> [SectorAddress] {
        if case .hdv(let h) = image {
            let spt = HDVImage.sectorsPerTrack
            return (0..<h.sectorCount).map {
                SectorAddress(cylinder: $0 / (spt * h.heads), head: $0 / spt % h.heads, sector: $0 % spt)
            }
        }
        return image.addresses.sorted()
    }

    /// The MNFS volumes on an image. A volume is a superblock whose last
    /// block holds a byte-identical copy (which tells it from a backup).
    /// A backup whose superblock can't be read stands in for it.
    public static func find(in image: DiskImage) -> [MNFSLocation] {
        let addresses = blockAddresses(image)
        var found: [MNFSLocation] = []
        var i = 0
        while i < addresses.count {
            if let b = readable(image, addresses[i]), b[0] == 0x4D, isSuperblock(b) {
                let n = Int(le32(b, 0x08))
                var start: Int?
                if n > 1, i + n - 1 < addresses.count, readable(image, addresses[i + n - 1]) == b {
                    start = i                                   // a superblock and its backup
                } else if n > 1, i - n + 1 >= 0, found.allSatisfy({ $0.firstBlock + $0.blocks <= i - n + 1 }),
                          readable(image, addresses[i - n + 1]).map(isSuperblock) != true {
                    start = i - n + 1                           // a backup without its superblock
                }
                if let start, let v = try? MNFSVolume(image: image,
                                                      location: MNFSLocation(firstBlock: start, blocks: n, label: "")) {
                    found.append(v.location)
                    i = start + n
                    continue
                }
            }
            i += 1
        }
        return found
    }

    // MARK: blocks

    /// Block n of the volume
    /// (nil when its sector can't be read)
    public func block(_ n: Int) -> [UInt8]? {
        let i = location.firstBlock + n
        guard n >= 0, n < blocks, i < blockAddresses.count else { return nil }
        return Self.readable(image, blockAddresses[i])
    }

    /// Where block n of the volume is on the disk
    public func address(of n: Int) -> SectorAddress? {
        let i = location.firstBlock + n
        return i < blockAddresses.count ? blockAddresses[i] : nil
    }

    /// Copy A of a mirrored pair at block a when it is good, else copy B
    func pair(_ a: Int, magic: String) -> [UInt8]? {
        for n in [a, a + 1] {
            if let b = block(n), Array(b[0..<2]) == Array(magic.utf8), Self.sealed(b) { return b }
        }
        return nil
    }

    public func lsn(ofCluster c: Int) -> Int { firstDataBlock + c << clusterShift }

    public var clusterCount: Int { (blocks - firstDataBlock - 1) >> clusterShift }

    // MARK: inodes

    static func extents(_ ino: [UInt8]) -> [MNFSExtent] {
        (0..<6).compactMap { i in
            let n = Int(le16(ino, 0x22 + 4 * i))
            return n == 0 ? nil : MNFSExtent(cluster: Int(le16(ino, 0x20 + 4 * i)), count: n)
        }
    }

    /// The blocks of a file or folder, in order
    func blockList(_ ino: [UInt8], what: String) throws -> [Int] {
        guard Self.le16(ino, 0x38) == 0xFFFF else {
            throw MNFSError.unsupported("\(what) in more than six pieces (an overflow chain)")
        }
        return Self.extents(ino).flatMap { e in
            (0..<(e.count << clusterShift)).map { lsn(ofCluster: e.cluster) + $0 }
        }
    }

    /// The inode table's pairs (copy A of each)
    func inodeTable() throws -> [Int] {
        let table = Array(superblock[0x80..<0xC0])
        return try blockList(table, what: "the inode table").enumerated()
            .filter { $0.offset % 2 == 0 }.map(\.element)
    }

    /// Inode n: the first copy whose CRC is good
    public func inode(_ n: Int) throws -> [UInt8] {
        let table = try inodeTable()
        guard n >= 0, n / 4 < table.count else { throw MNFSError.damaged("inode \(n) is outside the inode table") }
        let off = (n % 4) * 64
        for b in [table[n / 4], table[n / 4] + 1] {
            if let blk = block(b) {
                let ino = Array(blk[off..<off + 64])
                if Self.sealed(ino) { return ino }
            }
        }
        throw MNFSError.damaged("both copies of inode \(n) are bad")
    }

    static func time(_ v: UInt32) -> Date? {
        guard v != 0 else { return nil }
        return Date(timeIntervalSince1970: Double(v >> 16) * 86400 + Double(v & 0xFFFF) * 2)
    }

    static func aliasText(_ a: ArraySlice<UInt8>) -> (name: String, ext: String) {
        let s = String(decoding: a, as: UTF8.self)
        return (String(s.prefix(8)).trimmingCharacters(in: .whitespaces),
                String(s.dropFirst(8)).trimmingCharacters(in: .whitespaces))
    }

    /// The entries of a folder, in the order they are stored
    public func entries(in folder: Int = rootInode) throws -> [MNFSEntry] {
        let dir = try inode(folder)
        guard dir[0] == 2 else { throw MNFSError.damaged("inode \(folder) is not a folder") }
        let list = try blockList(dir, what: "a folder")
        var out: [MNFSEntry] = []
        for a in stride(from: 0, to: list.count, by: 2) {
            guard let b = pair(list[a], magic: "DB") else {
                throw MNFSError.damaged("both copies of folder block \(list[a]) are bad")
            }
            var o = 6
            while o < 254, b[o] != 0 {
                let len = Int(b[o])
                guard len >= 17, o + len <= 254 else { throw MNFSError.damaged("a bad entry in folder block \(list[a])") }
                let n = Int(Self.le16(b, o + 2))
                let alias = Self.aliasText(b[(o + 5)..<(o + 16)])
                let nameLength = Int(b[o + 16])
                let longName = nameLength > 0 && 17 + nameLength <= len
                    ? String(decoding: b[(o + 17)..<(o + 17 + nameLength)], as: UTF8.self) : nil
                let ino = try inode(n)
                out.append(MNFSEntry(
                    inode: n,
                    name: longName ?? (alias.ext.isEmpty ? alias.name : "\(alias.name).\(alias.ext)"),
                    alias: alias.ext.isEmpty ? alias.name : "\(alias.name)/\(alias.ext)",
                    hasLongName: longName != nil,
                    isDirectory: ino[0] == 2,
                    size: Int(Self.le32(ino, 0x04)),
                    attributes: ino[1],
                    modified: Self.time(Self.le32(ino, 0x18)),
                    created: Self.time(Self.le32(ino, 0x1C)),
                    parent: Int(Self.le16(ino, 0x08)),
                    extents: Self.extents(ino),
                    overflow: Self.le16(ino, 0x38) == 0xFFFF ? nil : Int(Self.le16(ino, 0x38))))
                o += len
            }
        }
        return out
    }

    /// The contents of a file
    public func read(_ e: MNFSEntry) throws -> [UInt8] {
        let ino = try inode(e.inode)
        var data: [UInt8] = []
        let size = Int(Self.le32(ino, 0x04))
        for b in try blockList(ino, what: "a file") {
            guard data.count < size else { break }
            guard let blk = block(b) else { throw MNFSError.damaged("block \(b) of \(e.name) can't be read") }
            data += blk
        }
        guard data.count >= size else { throw MNFSError.damaged("\(e.name) is shorter than its size") }
        return Array(data.prefix(size))
    }

    // MARK: space

    /// Clusters marked in use in the bitmap
    public var usedClusters: Int? {
        var used = 0
        for p in 0..<bitmapPairs {
            guard let b = pair(bitmapBlock + 2 * p, magic: "BM") else { return nil }
            let first = p * 2016
            for c in 0..<min(2016, max(0, clusterCount - first)) where b[2 + c / 8] & (1 << (c % 8)) != 0 {
                used += 1
            }
        }
        return used
    }

    public var freeBytes: Int? {
        usedClusters.map { (clusterCount - $0) << clusterShift * 256 }
    }

    public var totalBytes: Int { clusterCount << clusterShift * 256 }

    // MARK: checking

    /// What is wrong with the volume, read-only: the superblock backup,
    /// both copies of every pair, every inode reached from the root, and
    /// every file's data.
    public func check() -> [String] {
        var problems: [String] = []
        if usesBackupSuperblock {
            problems.append("The superblock (block 0) can't be read; the backup in block \(blocks - 1) is used.")
        } else if block(blocks - 1) != superblock {
            problems.append("The backup superblock differs from the superblock.")
        }
        func checkPair(_ a: Int, _ magic: String, _ what: String) {
            let good = [a, a + 1].map { n -> Bool in
                guard let b = block(n) else { return false }
                return Array(b[0..<2]) == Array(magic.utf8) && Self.sealed(b)
            }
            if !good[0] && !good[1] {
                problems.append("\(what) (blocks \(a)-\(a + 1)): both copies are bad.")
            } else if !good[0] || !good[1] {
                problems.append("\(what) (blocks \(a)-\(a + 1)): copy \(good[0] ? "B" : "A") is bad.")
            } else if block(a) != block(a + 1) {
                problems.append("\(what) (blocks \(a)-\(a + 1)): the two copies differ.")
            }
        }
        for p in 0..<bitmapPairs { checkPair(bitmapBlock + 2 * p, "BM", "Bitmap") }
        checkPair(intentBlock, "MN", "Intent block")
        var seen: Set<Int> = [MNFSVolume.rootInode]
        func walk(_ folder: Int, _ path: String) {
            do {
                if let list = try? blockList(try inode(folder), what: "a folder") {
                    for a in stride(from: 0, to: list.count, by: 2) {
                        checkPair(list[a], "DB", "Folder \(path.isEmpty ? "/" : path)")
                    }
                }
                for e in try entries(in: folder) {
                    let p = path + "/" + e.name
                    guard seen.insert(e.inode).inserted else {
                        problems.append("\(p): inode \(e.inode) has a second name.")
                        continue
                    }
                    if e.parent != folder { problems.append("\(p): its inode names folder \(e.parent) as its parent.") }
                    if e.isDirectory {
                        walk(e.inode, p)
                    } else {
                        do { _ = try read(e) } catch { problems.append("\(p): \(error.localizedDescription)") }
                    }
                }
            } catch {
                problems.append("\(path.isEmpty ? "/" : path): \(error.localizedDescription)")
            }
        }
        walk(MNFSVolume.rootInode, "")
        if usedClusters == nil { problems.append("Bitmap: both copies of a pair are bad.") }
        return problems
    }
}
