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
            if h[e.dec] != Self.hash(Array(e.raw[5..<16])) {
                problems.append("\(e.fileName): HIT hash does not match")
            }
            if e.fileName == "DIR/SYS" { continue }
            let sectors = (e.size + 255) / 256
            if e.granules * geometry.sectorsPerGranule < sectors {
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
        for dec in 0..<256 where h[dec] != 0 {
            if (rawEntry(dec).map { $0[0] & 0x10 == 0 } ?? true) {
                problems.append(String(format: "HIT entry %02X has no directory entry", dec))
            }
        }
        if case .dmk(let d) = image {
            let bad = d.addresses.filter { !d.dataCRCIsValid($0) }
            if !bad.isEmpty {
                problems.append("\(bad.count) sector(s) with a bad data CRC, first \(bad[0])")
            }
        }
        return problems
    }
}
