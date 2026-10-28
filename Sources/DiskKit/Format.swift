import Foundation

extension LSDOSVolume {
    /// Physical sector order of LS-DOS FORMAT's 5" double density table
    static let ddInterleave = [0, 9, 1, 10, 2, 11, 3, 12, 4, 13, 5, 14, 6, 15, 7, 16, 8, 17]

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

    /// Creates a new, empty LS-DOS 6.3.1 data disk in DMK format: double
    /// density, 18 sectors of 256 bytes per track, laid out the way FORMAT
    /// does it (GAT, HIT, BOOT/SYS and DIR/SYS entries, Media Data Block).
    public static func format(cylinders: Int, sides: Int, name: String,
                              date: FileDate = FileDate(Date()),
                              masterPassword: UInt16 = 0x42E0) throws -> LSDOSVolume {
        precondition((1...2).contains(sides) && (35...96).contains(cylinders))
        let spt = 18, gpt = 3
        let gpc = gpt * sides
        let dircyl = cylinders / 2
        var image = DiskImage.dmk(DMKImage.blank(cylinders: cylinders, sides: sides,
                                                  sectorOrder: ddInterleave,
                                                  directoryCylinder: dircyl))
        func put(_ c: Int, _ n: Int, _ data: [UInt8]) throws {
            try image.write(SectorAddress(cylinder: c, head: n / spt, sector: n % spt), data)
        }

        // boot sector (sectors 0 and 1) and the system information sector
        var boot = dataDiskBoot
        boot[2] = UInt8(dircyl)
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
            0x44, 0x42 | (sides == 2 ? 0x20 : 0), 0x00, UInt8(cylinders - 1),
            UInt8(spt - 1), UInt8((gpt - 1) << 5 | (spt / gpt - 1)), UInt8(dircyl),
        ])
        try put(0, 3, gat)          // FORMAT writes the GAT here as well
        try put(dircyl, 0, gat)

        // HIT and the two system entries
        var hit = [UInt8](repeating: 0, count: 256)
        hit[0] = 0xA2                // BOOT/SYS
        hit[1] = 0xC4                // DIR/SYS
        try put(dircyl, 1, hit)
        let dirRecords = min(spt * sides, 34)          // DIR/SYS ERN, as FORMAT
        var bootdir: [UInt8] = [0x5E, 0, 0, 0, 0] + Array("BOOT    SYS".utf8)
        bootdir += [0xF4, 0x71, 0x00, 0x00, 0x05, 0x00, 0x00, 0x00]
        bootdir += [UInt8](repeating: 0xFF, count: 8)
        var dirdir: [UInt8] = [0x5D, 0, 0, 0, 0] + Array("DIR     SYS".utf8)
        dirdir += [0xF4, 0x71, 0x96, 0x42, UInt8(dirRecords), 0x00,
                   UInt8(dircyl), UInt8(gpc - 1), 0xFF, 0xFF]
        dirdir += [UInt8](repeating: 0, count: 6)
        for n in 2..<spt * sides {
            var sec = [UInt8](repeating: 0, count: 256)
            if n == 2 { sec.replaceSubrange(0..<32, with: bootdir) }
            if n == 3 { sec.replaceSubrange(0..<32, with: dirdir) }
            try put(dircyl, n, sec)
        }
        return try LSDOSVolume(image: image)
    }
}
