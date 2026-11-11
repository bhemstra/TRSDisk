import Foundation

/// The floppies FORMAT makes: 5" for the Model 4 (and III), 8" for the
/// Model II/12/16 version of LS-DOS 6.3.1.
public enum DiskSize: Sendable, CaseIterable {
    case fiveInch
    case eightInch

    /// Double density sectors (of 256 bytes) per track
    public var sectorsPerTrack: Int { self == .fiveInch ? 18 : 30 }
    public var granulesPerTrack: Int { 3 }
    public var bytesPerGranule: Int { sectorsPerTrack / granulesPerTrack * 256 }
    /// The cylinder counts FORMAT offers
    public var cylinderChoices: [Int] { self == .fiveInch ? [35, 40, 80] : [77] }
}

extension LSDOSVolume {
    /// Physical sector order of LS-DOS FORMAT's 5" double density table
    static let ddInterleave = [0, 9, 1, 10, 2, 11, 3, 12, 4, 13, 5, 14, 6, 15, 7, 16, 8, 17]

    /// Physical sector order of FORMAT's 8" double density table; each track
    /// starts 12 places further on, and one more after each side
    static let dd8Interleave = (0..<10).flatMap { [$0, $0 + 10, $0 + 20] }

    public static func dd8Order(cylinder c: Int, head h: Int, sides: Int) -> [Int] {
        let start = (c * (12 + sides - 1) + h) % 30
        return Array(dd8Interleave[start...] + dd8Interleave[..<start])
    }

    /// The data disk boot sector written by LS-DOS 6.3.1 FORMAT (assembled
    /// from FORMAT/ASM). Booting it shows "Cannot boot, DATA DISK!".
    /// Byte 2 receives the directory cylinder.
    ///
    /// LS-DOS 6.3.1: Copyright 1982-1984, 1986, 1990 by MISOSYS, Inc.
    /// Roy Soltoff grants free permission to everyone to download and use this
    /// software and documentation and to redistribute it to others, provided
    /// this notice is retained.
    static let dataDiskBoot: [UInt8] = {
        let code: [UInt8] = [
            0x00, 0xFE, 0x00, 0xF3, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
            0x00, 0x00, 0x00, 0x00, 0x11, 0x8D, 0xFB, 0x21, 0x29, 0x43, 0x01, 0x17,
            0x00, 0xED, 0xB0, 0x11, 0x15, 0x3E, 0x21, 0x29, 0x43, 0x01, 0x17, 0x00,
            0xED, 0xB0, 0xC3, 0x26, 0x43,
        ] + Array("Cannot boot, DATA DISK!".utf8)
        return code + [UInt8](repeating: 0, count: 256 - code.count)
    }()

    /// Physical sector order of TRSDOS 1.3 FORMAT: 1, 4, 7 ... 16, 2, 5 ...
    /// on every track
    static let m3Interleave = (1...3).flatMap { Array(stride(from: $0, through: 18, by: 3)) }

    /// TRSDOS 1.3 fills every sector it formats with this
    static let m3Fill = [UInt8](repeating: 0xE5, count: 240) + Array("(c) 1980 Tandy  ".utf8)

    /// The boot sector of a TRSDOS 1.3 data disk. The ROM loads it to 4300H
    /// and jumps there; it shows a message the way FORMAT's does (Tandy's
    /// loader isn't copied). Byte 1 is the directory track.
    ///     4300  FE 11      CP   11H        ; directory track 17
    ///     4302  21 0A 43   LD   HL,MSG
    ///     4305  CD 1B 02   CALL 021BH      ; ROM: display message
    ///     4308  18 FE      JR   $
    ///     430A  MSG: 'Not a SYSTEM Disk',0DH
    static let m3DataDiskBoot: [UInt8] = {
        let code: [UInt8] = [0xFE, 0x11, 0x21, 0x0A, 0x43, 0xCD, 0x1B, 0x02, 0x18, 0xFE]
            + Array("Not a SYSTEM Disk".utf8) + [0x0D]
        return code + [UInt8](repeating: 0, count: 256 - code.count)
    }()

    /// Creates a new, empty TRSDOS 1.3 (Model III) data disk in DMK format,
    /// laid out the way its FORMAT does it: 40 single sided tracks of 18
    /// double density sectors numbered from 1, directory on track 17,
    /// master password PASSWORD.
    public static func formatTRSDOS13(name: String, date: FileDate = FileDate(Date())) throws -> LSDOSVolume {
        let dirtrack = 17
        let blank = DMKImage.blank(cylinders: 40, sides: 1, layout: .modelIII,
                                   sectorOrder: { _, _ in m3Interleave },
                                   dataMark: { c, _, s in c == 0 && s <= 2 ? 0xF8 : 0xFB },
                                   fill: m3Fill)
        var image = DiskImage.dmk(blank)
        func put(_ c: Int, _ s: Int, _ data: [UInt8]) throws {
            try image.write(SectorAddress(cylinder: c, head: 0, sector: s), data)
        }
        try put(0, 1, m3DataDiskBoot)
        // GAT: granule 0 of track 0 for the boot sector, the directory track
        var gat = [UInt8](repeating: 0, count: 256)
        gat[0] = 0x01
        gat[dirtrack] = 0x3F
        gat[0xCE] = 0xD3; gat[0xCF] = 0x8F                 // PASSWORD
        let diskName = String(name.uppercased().filter { $0.isASCII }.prefix(8))
        gat.replaceSubrange(0xD0..<0xD8, with: Array(diskName.padding(toLength: 8, withPad: " ", startingAt: 0).utf8))
        let d = String(format: "%02d/%02d/%02d", date.month, date.day, date.year % 100)
        gat.replaceSubrange(0xD8..<0xE0, with: Array(d.utf8))
        try put(dirtrack, 1, gat)
        // HIT: no files, no system files
        var hit = [UInt8](repeating: 0, count: 256)
        for i in 0xE0..<0x100 { hit[i] = 0xFF }
        try put(dirtrack, 2, hit)
        let empty = [UInt8](repeating: 0, count: 240) + Array("(c) 1980 Tandy  ".utf8)
        for s in 3...18 { try put(dirtrack, s, empty) }
        return try LSDOSVolume(image: image)
    }

    /// Creates a new, empty LS-DOS 6.3.1 data disk in DMK format, laid out
    /// the way FORMAT does it (GAT, HIT, BOOT/SYS and DIR/SYS entries, Media
    /// Data Block): double density, 18 sectors of 256 bytes per track for a
    /// 5" disk, 30 for an 8" Model II disk (77 cylinders).
    public static func format(cylinders: Int, sides: Int, name: String, size: DiskSize = .fiveInch,
                              date: FileDate = FileDate(Date()),
                              masterPassword: UInt16 = 0x42E0) throws -> LSDOSVolume {
        precondition((1...2).contains(sides) && (35...96).contains(cylinders))
        let spt = size.sectorsPerTrack, gpt = size.granulesPerTrack
        let gpc = gpt * sides
        let dircyl = cylinders / 2
        let dirRecords = min(spt * sides, 34)          // DIR/SYS ERN, as FORMAT
        let blank: DMKImage
        switch size {
        case .fiveInch:
            // the whole directory cylinder gets F8
            blank = DMKImage.blank(cylinders: cylinders, sides: sides, layout: .fiveInch,
                                   sectorOrder: { _, _ in ddInterleave },
                                   dataMark: { c, _, _ in c == dircyl ? 0xF8 : 0xFB })
        case .eightInch:
            // only the sectors of DIR/SYS get F8
            blank = DMKImage.blank(cylinders: cylinders, sides: sides, layout: .eightInch,
                                   sectorOrder: { c, h in dd8Order(cylinder: c, head: h, sides: sides) },
                                   dataMark: { c, h, s in c == dircyl && h * spt + s < dirRecords ? 0xF8 : 0xFB })
        }
        var image = DiskImage.dmk(blank)
        func put(_ c: Int, _ n: Int, _ data: [UInt8]) throws {
            try image.write(SectorAddress(cylinder: c, head: n / spt, sector: n % spt), data)
        }

        // boot sector (sectors 0 and 1) and the system information sector
        var boot = dataDiskBoot
        boot[2] = UInt8(dircyl)
        if size == .eightInch { boot[3] = 0x82 }            // Model II: boot step rate | 80H
        try put(0, 0, boot)
        try put(0, 1, boot)
        var sysinfo = [UInt8](repeating: 0, count: 256)
        sysinfo[0] = 0x63                    // release
        sysinfo[0x20] = 0x0D                 // empty AUTO command
        try put(0, 2, sysinfo)

        // GAT: one byte per cylinder, bits for granules that don't exist set
        let pad = UInt8((0xFF << gpc) & 0xFF)
        var gat = [UInt8](repeating: 0xFF, count: 256)
        for c in 0..<cylinders { gat[c] = pad }
        for c in 0..<cylinders { gat[0x60 + c] = pad }     // lockout table copy
        gat[0] |= 0x01                                     // BOOT/SYS
        gat[dircyl] = 0xFF                                 // directory
        gat[0xCB] = 0x63
        gat[0xCC] = UInt8(cylinders - 1 - 0x22)
        gat[0xCD] = 0x88 | 0x40 | (sides == 2 ? 0x20 : 0) | UInt8(gpt - 1)
        gat[0xCE] = UInt8(masterPassword & 0xFF)
        gat[0xCF] = UInt8(masterPassword >> 8)
        let diskName = String(name.uppercased().filter { $0.isASCII }.prefix(8))
        gat.replaceSubrange(0xD0..<0xD8, with: Array(diskName.padding(toLength: 8, withPad: " ", startingAt: 0).utf8))
        let d = String(format: "%02d/%02d/%02d", date.month, date.day, date.year % 100)
        gat.replaceSubrange(0xD8..<0xE0, with: Array(d.utf8))
        for i in 0xE0..<0x100 { gat[i] = 0 }
        // Media Data Block: release and a copy of DCT+3..DCT+9
        gat.replaceSubrange(0xF5..<0x100, with: [
            0x03, 0x36, 0x33, 0x31,
            size == .fiveInch ? 0x44 : 0x62,                  // DCT+3, bit 5: 8" drive
            0x42 | (sides == 2 ? 0x20 : 0), 0x00, UInt8(cylinders - 1),
            UInt8(spt - 1), UInt8((gpt - 1) << 5 | (spt / gpt - 1)), UInt8(dircyl),
        ])
        try put(0, 3, gat)          // FORMAT writes the GAT here as well
        try put(dircyl, 0, gat)

        // HIT and the two system entries
        var hit = [UInt8](repeating: 0, count: 256)
        hit[0] = 0xA2                // BOOT/SYS
        hit[1] = 0xC4                // DIR/SYS
        try put(dircyl, 1, hit)
        var bootdir: [UInt8] = [0x5E, 0, 0, 0, 0] + Array("BOOT    SYS".utf8)
        bootdir += [0xF4, 0x71, 0x00, 0x00, 0x05, 0x00, 0x00, 0x00]
        bootdir += [UInt8](repeating: 0xFF, count: 8)
        var dirdir: [UInt8] = [0x5D, 0, 0, 0, 0] + Array("DIR     SYS".utf8)
        dirdir += [0xF4, 0x71, 0x96, 0x42, UInt8(dirRecords), 0x00,
                   UInt8(dircyl), UInt8(gpc - 1), 0xFF, 0xFF]
        dirdir += [UInt8](repeating: 0, count: 6)
        // FORMAT clears the whole 5" directory cylinder, but only DIR/SYS on 8"
        for n in 2..<(size == .fiveInch ? spt * sides : dirRecords) {
            var sec = [UInt8](repeating: 0, count: 256)
            if n == 2 { sec.replaceSubrange(0..<32, with: bootdir) }
            if n == 3 { sec.replaceSubrange(0..<32, with: dirdir) }
            try put(dircyl, n, sec)
        }
        return try LSDOSVolume(image: image)
    }
}
