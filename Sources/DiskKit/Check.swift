import Foundation

extension LSDOSVolume {
    /// Consistency check of the file system: HIT hashes, granules allocated
    /// in the GAT and not shared between files, extents on the disk, and
    /// (for DMK) the data CRC of every sector.
    public func check() -> [String] {
        var problems: [String] = []
        let h = hit, g = gat, gpc = geometry.granulesPerCylinder
        var owner: [Int: String] = [:]
        for e in entries {
            // old Model I NEWDOS/80 disks have 2C for DIR/SYS
            if h[e.dec] != Self.hash(Array(e.raw[5..<16])), !(dos == .newdos80 && e.dec == 1 && h[1] == 0x2C) {
                problems.append("\(e.fileName): HIT hash does not match")
            }
            if e.fileName == "DIR/SYS" { continue }
            let sectors = (e.size + 255) / 256
            // on a hard disk BOOT/SYS spans the boot track, not its granule
            if e.granules * geometry.sectorsPerGranule < sectors, !(partition != nil && e.fileName == "BOOT/SYS") {
                problems.append("\(e.fileName): \(sectors) sectors but only \(e.granules) granules")
            }
            for a in granules(e.extents) {
                let c = a / gpc
                guard c < geometry.cylinders else {
                    problems.append("\(e.fileName): extent beyond the last cylinder")
                    break
                }
                if g[c] & (1 << (a % gpc)) == 0 {
                    problems.append("\(e.fileName): granule \(c).\(a % gpc) not allocated in GAT")
                }
                if let other = owner[a] {
                    problems.append("\(e.fileName): granule \(c).\(a % gpc) also used by \(other)")
                }
                owner[a] = e.fileName
            }
        }
        // TRSDOS 1.3 keeps system file extents after its 80 HIT bytes
        // NEWDOS/80 keeps the directory's size in HIT byte 1F
        for dec in 0..<(dos == .trsdos13 ? entrySectors * 5 : 256)
        where h[dec] != 0 && !(dos == .newdos80 && dec & 0x1F >= entrySectors) {
            if (rawEntry(dec).map { $0[0] & 0x10 == 0 } ?? true) {
                problems.append(String(format: "HIT entry %02X has no directory entry", dec))
            }
        }
        if case .dmk(let d) = image {
            let bad = d.addresses.filter { !d.dataCRCIsValid($0) }
            if !bad.isEmpty {
                problems.append("\(bad.count) sector(s) with a bad data CRC, first \(bad[0])")
            }
            let marks = dos == .lsdos ? directoryWithoutF8(d) : []
            if !marks.isEmpty {
                problems.append("\(marks.count) directory sector(s) without the F8 data mark, first \(marks[0]) (LS-DOS: GAT read error)")
            }
        }
        return problems
    }

    /// Double density sectors of DIR/SYS whose data mark is not F8. Only
    /// those are read as the directory: the 8" FORMAT leaves the rest of a
    /// double sided directory cylinder with FB.
    func directoryWithoutF8(_ d: DMKImage) -> [SectorAddress] {
        let dirsys = rawEntry(1) ?? []
        let records = dirsys.count == 32 ? Int(dirsys[20]) | Int(dirsys[21]) << 8 : geometry.sectorsPerCylinder
        return (0..<min(records, geometry.sectorsPerCylinder))
            .map { address(cylinder: geometry.directoryCylinder, logical: $0) }
            .filter { d.isDoubleDensity($0) && d.dataMark($0).map { $0 != 0xF8 } ?? false }
    }

    /// Gives every directory sector the F8 data mark LS-DOS expects (disks
    /// formatted by DiskKit before this was fixed have FB). Returns the
    /// number of sectors changed.
    @discardableResult
    public mutating func repairDirectoryMarks() throws -> Int {
        guard case .dmk(var d) = image, dos == .lsdos else { return 0 }
        let marks = directoryWithoutF8(d)
        for a in marks { try d.setDataMark(a, 0xF8) }
        image = .dmk(d)
        return marks.count
    }
}
