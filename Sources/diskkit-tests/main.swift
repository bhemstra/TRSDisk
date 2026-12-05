import DiskKit
import Foundation

// Tests for DiskKit, as a plain program: swift-testing macros do not build
// reliably with only the Command Line Tools, and XCTest needs Xcode.
//
//   swift run diskkit-tests

var failures = 0
var current = ""

func expect(_ ok: @autoclosure () throws -> Bool, _ what: String = "", line: Int = #line) {
    do {
        if try !ok() {
            failures += 1
            print("  FAIL \(current) (line \(line)) \(what)")
        }
    } catch {
        failures += 1
        print("  FAIL \(current) (line \(line)) threw \(error)")
    }
}

func expectError<E: Error & Equatable>(_ expected: E, line: Int = #line, _ body: () throws -> Void) {
    do {
        try body()
        failures += 1
        print("  FAIL \(current) (line \(line)) no error, expected \(expected)")
    } catch let e as E where e == expected {
    } catch {
        failures += 1
        print("  FAIL \(current) (line \(line)) \(error), expected \(expected)")
    }
}

func test(_ name: String, _ body: () throws -> Void) {
    current = name
    let before = failures
    let start = Date()
    do { try body() } catch {
        failures += 1
        print("  FAIL \(name) threw \(error)")
    }
    let t = Date().timeIntervalSince(start)
    print((failures == before ? "ok   \(name)" : "FAIL \(name)") + (t >= 1 ? String(format: " (%.1fs)", t) : ""))
}

/// Disk images of the TRS80_LSDOS631L repository next to this package.
let imageDir = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    .deletingLastPathComponent().appendingPathComponent("TRS80_LSDOS631L/LSDOS631L")
let haveImages = FileManager.default.fileExists(atPath: imageDir.appendingPathComponent("LD4-631L.DSK").path)

func loadImage(_ name: String) throws -> LSDOSVolume {
    try LSDOSVolume(image: DiskImage(data: Data(contentsOf: imageDir.appendingPathComponent(name))))
}

func bytes(_ n: Int, seed: UInt8 = 1) -> [UInt8] {
    var x = UInt32(seed)
    return (0..<n).map { _ in x = x &* 1_103_515_245 &+ 12345; return UInt8(truncatingIfNeeded: x >> 16) }
}

// MARK: reading

if haveImages {
    test("distribution disk") {
        let v = try loadImage("LD4-631L.DSK")
        expect(v.geometry.cylinders == 40 && v.geometry.sides == 1)
        expect(v.geometry.directoryCylinder == 20)
        expect(v.diskName == "LSDOS631")
        guard let sys0 = v.entry(named: "SYS0/SYS") else { return expect(false, "no SYS0") }
        expect(sys0.size == 4528 && v.read(sys0).count == 4528)
        expect(sys0.isSystem && sys0.isInvisible)
        expect(v.check().isEmpty, "\(v.check())")
    }
    test("double sided DMK and JV3") {
        let bin = try loadImage("L631BIN.DSK")
        expect(bin.geometry.sides == 2 && bin.geometry.cylinders == 80)
        expect(bin.entries.count == 63)
        expect(bin.check().isEmpty)
        let src = try loadImage("L631SYS.DSK")
        guard let asm = src.entry(named: "COPYCOM/ASM") else { return expect(false) }
        expect(String(decoding: src.read(asm), as: UTF8.self).contains("MISOSYS"))
    }
    test("Level L dates") {
        // written by the MRAS build at "time 06:31", 31 Dec 2024
        let e = try loadImage("L631BIN.DSK").entry(named: "LOG/CMD")
        expect(e?.date == FileDate(year: 2024, month: 12, day: 31, hour: 6, minute: 31))
    }
}

test("hash") {
    expect(LSDOSVolume.hash(Array("BOOT    SYS".utf8)) == 0xA2)
    expect(LSDOSVolume.hash(Array("DIR     SYS".utf8)) == 0xC4)
}

test("names") {
    expect(LSDOSVolume.suggestedName(for: "hello world.txt") == "HELLOWOR/TXT")
    expect(LSDOSVolume.suggestedName(for: "2048.bas") == "F2048/BAS")
    expect(LSDOSVolume.suggestedName(for: "README") == "README")
    for bad in ["1ABC/CMD", "TOOLONGNAME/CMD", "A/B/C", "", "A/TOOL"] {
        expect((try? LSDOSVolume.encodeName(bad)) == nil, bad)
    }
    expect(try LSDOSVolume.encodeName("ok.cmd") == Array("OK      CMD".utf8))
}

// MARK: writing

for (c, s) in [(40, 1), (40, 2), (80, 1), (80, 2), (35, 1)] {
    test("format \(c) cylinders, \(s) side(s)") {
        let v = try LSDOSVolume.format(cylinders: c, sides: s, name: "test")
        expect(v.geometry.cylinders == c && v.geometry.sides == s)
        expect(v.geometry.directoryCylinder == c / 2)
        expect(v.diskName == "TEST")
        expect(v.entries.map(\.fileName) == ["BOOT/SYS", "DIR/SYS"])
        // everything free except the boot granule and the directory cylinder
        expect(v.freeGranules == c * 3 * s - 1 - 3 * s)
        expect(v.check().isEmpty, "\(v.check())")
        let again = try LSDOSVolume(image: DiskImage(data: v.image.data))
        expect(again.geometry == v.geometry)
        // the directory cylinder has the F8 data mark, as FORMAT writes it
        guard case .dmk(let d) = v.image else { return expect(false) }
        for a in d.addresses {
            expect(d.dataMark(a) == (a.cylinder == c / 2 ? 0xF8 : 0xFB), "\(a)")
        }
    }
}

test("repair directory data marks") {
    // DIR/SYS has 18 records on a single sided disk, 34 of 36 on a double sided one
    for (sides, records) in [(1, 18), (2, 34)] {
        var v = try LSDOSVolume.format(cylinders: 40, sides: sides, name: "T")
        try v.addFile(named: "A/TXT", data: bytes(5000))
        guard case .dmk(var d) = v.image else { return expect(false) }
        // a disk as the old DiskKit formatted it: FB on the directory cylinder
        for a in d.addresses where a.cylinder == 20 { try d.setDataMark(a, 0xFB) }
        expect(d.addresses.allSatisfy { d.dataCRCIsValid($0) })
        var old = try LSDOSVolume(image: .dmk(d))
        expect(old.check().contains { $0.contains("F8") }, "\(old.check())")
        expect(try old.repairDirectoryMarks() == records, "\(sides) side(s)")
        expect(old.check().isEmpty, "\(old.check())")
        if sides == 1 { expect(old.image.data == v.image.data) }
        expect(try old.repairDirectoryMarks() == 0)
    }
}

// MARK: 8" disks (Model II)

for sides in [1, 2] {
    test("8 inch format, \(sides) side(s)") {
        var v = try LSDOSVolume.format(cylinders: 77, sides: sides, name: "M2", size: .eightInch)
        let g = v.geometry
        expect(g.cylinders == 77 && g.sides == sides && g.sectorsPerTrack == 30)
        expect(g.directoryCylinder == 38 && g.granulesPerTrack == 3 && g.sectorsPerGranule == 10)
        expect(v.entries.map(\.fileName) == ["BOOT/SYS", "DIR/SYS"])
        expect(v.entrySectors == (sides == 1 ? 28 : 32))
        // everything free except the boot granule and the directory cylinder
        expect(v.freeBytes == ((77 - 1) * 3 * sides - 1) * 2560)
        expect(v.check().isEmpty, "\(v.check())")
        guard case .dmk(let d) = v.image else { return expect(false) }
        expect(d.trackLength == 0x2930 && d.trackCount == 77)
        let f8 = d.addresses.filter { d.dataMark($0) == 0xF8 }
        expect(f8.count == (sides == 1 ? 30 : 34) && f8.allSatisfy { $0.cylinder == 38 })
        let data = bytes(200_000)
        let e = try v.addFile(named: "BIG/DAT", data: data)
        expect(v.read(e) == data && v.check().isEmpty)
    }
}

test("8 inch sector skew") {
    expect(LSDOSVolume.dd8Order(cylinder: 0, head: 0, sides: 1).prefix(4) == [0, 10, 20, 1])
    // as measured on disks that trs80gp's LS-DOS 6.3.1 FORMAT made
    for (c, h, sides, first) in [(1, 0, 1, 4), (2, 0, 1, 8), (38, 0, 1, 2), (76, 0, 1, 4),
                                 (0, 1, 2, 10), (1, 0, 2, 14), (38, 0, 2, 24), (76, 1, 2, 29)] {
        expect(LSDOSVolume.dd8Order(cylinder: c, head: h, sides: sides).first == first, "\(c)/\(h)")
    }
}

// Reference disks formatted by FORMAT in trs80gp (Model II, LS-DOS 6.3.1A,
// date 10/10/88): TRSDISK_M2REF=folder with trs80-disk1-0.dsk (NAME="DATA8",
// drive 1) and trs80-disk2-1.dsk (NAME="DATA8DS",SIDES=2, drive 2)
if let ref = ProcessInfo.processInfo.environment["TRSDISK_M2REF"] {
    for (file, sides, name, drive) in [("trs80-disk1-0.dsk", 1, "DATA8", 1), ("trs80-disk2-1.dsk", 2, "DATA8DS", 2)] {
        test("8 inch format as FORMAT: \(file)") {
            let real = [UInt8](try Data(contentsOf: URL(fileURLWithPath: ref).appendingPathComponent(file)))
            let v = try LSDOSVolume.format(cylinders: 77, sides: sides, name: name, size: .eightInch,
                                           date: FileDate(year: 1988, month: 10, day: 10))
            guard case .dmk(var mine) = v.image else { return expect(false) }
            // the drive FORMAT ran in is in the media data block (DCT+4): 1 here
            if drive != 1 {
                for a in [SectorAddress(cylinder: 0, head: 0, sector: 3), SectorAddress(cylinder: 38, head: 0, sector: 0)] {
                    var gat = mine.read(a)!
                    gat[0xFA] = gat[0xFA] & 0xF0 | UInt8(1 << drive)
                    try mine.write(a, gat)
                }
            }
            expect(mine.bytes.count == real.count, "size \(mine.bytes.count) vs \(real.count)")
            let diff = zip(mine.bytes, real).enumerated().filter { $0.element.0 != $0.element.1 }.map(\.offset)
            expect(diff.isEmpty, "\(diff.count) bytes differ, first at \(diff.first ?? 0)")
        }
    }
}

if haveImages {
    test("distribution disks pass the data mark check") {
        for name in ["LD4-631L.DSK", "L631BIN.DSK", "L631NEW.DSK"] {
            expect(try loadImage(name).check().isEmpty, name)
        }
    }
}

test("add, read, remove") {
    var v = try LSDOSVolume.format(cylinders: 40, sides: 1, name: "T")
    let free = v.freeGranules
    let data = bytes(10_000)
    let date = FileDate(year: 2026, month: 10, day: 27, hour: 21, minute: 5)
    let e = try v.addFile(named: "DATA/BIN", data: data, date: date)
    expect(e.size == 10_000 && v.read(e) == data)
    expect(e.date == date)
    expect(v.freeGranules == free - 7)            // 40 sectors = 7 granules
    expect(v.check().isEmpty)
    expectError(LSDOSError.fileExists("DATA/BIN")) { try v.addFile(named: "data.bin", data: [1]) }
    try v.remove(e)
    expect(v.entry(named: "DATA/BIN") == nil)
    expect(v.freeGranules == free)
    expect(v.check().isEmpty)
}

test("replace keeps attributes") {
    var v = try LSDOSVolume.format(cylinders: 40, sides: 1, name: "T")
    var e = try v.addFile(named: "REC/DAT", data: bytes(3000))
    try v.setAttributes(e, system: false, invisible: true, protection: 5)
    e = v.entry(named: "REC/DAT")!
    let free = v.freeGranules
    let r = try v.replaceFile(e, data: bytes(9000, seed: 7))
    expect(r.fileName == "REC/DAT" && v.read(r) == bytes(9000, seed: 7))
    expect(r.isInvisible && r.protection == 5)
    expect(v.freeGranules == free - 4)            // 12 sectors -> 36 sectors
    expect(v.check().isEmpty, "\(v.check())")
    // too big: the disk stays as it was
    let before = v.image.data
    expectError(LSDOSError.diskFull) { try v.replaceFile(r, data: bytes(400_000)) }
    expect(v.image.data == before)
}

test("empty and boundary sizes") {
    var v = try LSDOSVolume.format(cylinders: 40, sides: 1, name: "T")
    for n in [0, 1, 255, 256, 257, 1536, 1537] {
        let d = bytes(n, seed: UInt8(n & 0xFF))
        let e = try v.addFile(named: "F\(n)", data: d)
        expect(v.read(e) == d && e.size == n, "size \(n)")
    }
    expect(v.check().isEmpty)
}

test("fragmented file uses extension entries") {
    var v = try LSDOSVolume.format(cylinders: 40, sides: 1, name: "T")
    // fill the disk with two-granule files, then remove every other one
    var n = 0
    while v.freeGranules >= 2 {
        try v.addFile(named: "F\(n)", data: bytes(3000, seed: UInt8(n & 0xFF)))
        n += 1
    }
    for i in stride(from: 0, to: n, by: 2) { try v.remove(v.entry(named: "F\(i)")!) }
    let big = bytes(12 * 1536)                    // 12 granules in 2-granule holes
    let e = try v.addFile(named: "BIG/DAT", data: big)
    expect(e.extents.count == 6, "\(e.extents.count) extents")
    expect(v.read(e) == big)
    expect(v.check().isEmpty, "\(v.check())")
    let before = v.freeGranules
    try v.remove(e)
    expect(v.freeGranules == before + 12)
    expect(v.check().isEmpty)
    expect(v.hit.filter { $0 != 0 }.count == 2 + n / 2, "FXDE HIT byte left behind")
}

test("disk full") {
    var v = try LSDOSVolume.format(cylinders: 35, sides: 1, name: "T")
    expectError(LSDOSError.diskFull) { try v.addFile(named: "HUGE", data: bytes(v.freeBytes + 1)) }
    try v.addFile(named: "FITS", data: bytes(v.freeBytes))
    expect(v.freeGranules == 0)
    expect(v.check().isEmpty)
}

test("rename and attributes") {
    var v = try LSDOSVolume.format(cylinders: 40, sides: 1, name: "T")
    let e = try v.addFile(named: "OLD/TXT", data: bytes(300))
    try v.addFile(named: "OTHER", data: [])
    expectError(LSDOSError.fileExists("OTHER")) { try v.rename(e, to: "OTHER") }
    try v.rename(e, to: "NEW/TXT")
    guard let n = v.entry(named: "NEW/TXT") else { return expect(false, "renamed file missing") }
    expect(v.read(n) == bytes(300))
    try v.setAttributes(n, system: true, invisible: true, protection: 5)
    let a = v.entry(named: "NEW/TXT")
    expect(a?.isSystem == true && a?.isInvisible == true && a?.protectionName == "READ")
    expect(v.check().isEmpty)
}

test("years 1980-2079") {
    var v = try LSDOSVolume.format(cylinders: 40, sides: 1, name: "T")
    for year in [1980, 1999, 2011, 2012, 2024, 2079] {
        let d = FileDate(year: year, month: 2, day: 29, hour: 23, minute: 59)
        let e = try v.addFile(named: "Y\(year)", data: [0], date: d)
        expect(e.date == d, "\(year): \(String(describing: e.date))")
    }
}

if haveImages {
    test("full distribution disk") {
        var v = try loadImage("LD4-631L.DSK")    // its GAT has one granule left
        expect(v.freeGranules == 1)
        expectError(LSDOSError.diskFull) { try v.addFile(named: "X", data: bytes(2000)) }
    }
    test("writing leaves other files alone") {
        var v = try loadImage("L631BIN.DSK")
        let others = v.entries.filter { $0.fileName != "DIR/SYS" }.map { ($0.fileName, v.read($0)) }
        try v.addFile(named: "NEW/BIN", data: bytes(5000))
        expect(v.check().isEmpty)
        for (name, data) in others { expect(v.entry(named: name).map(v.read) == data, name) }
    }
} else {
    print("note: disk images not found in \(imageDir.path); skipped those tests")
}

// MARK: hard disks

/// A partition for `makeHardDisk`: where it is, in physical cylinders and
/// heads, and how LS-DOS sees it
struct TestPartition {
    var cylinder: Int, head: Int, cylinders: Int, heads: Int
    var double = false
    var name: String
    var sides: Int { double ? 2 : 1 }
    var spt: Int { heads * 32 }
    var gpt: Int { double ? 4 : min(8, heads * 2) }
    var spg: Int { spt / gpt }
    var dircyl: Int { cylinders / 2 }

    /// physical cylinder, head, sector of logical sector n of logical cylinder c
    func physical(_ c: Int, _ n: Int) -> (Int, Int, Int) {
        let side = n / spt, k = n % spt
        return (cylinder + c * sides + side, head + k / 32, k % 32)
    }
}

/// An HDV image with freshly formatted LS-DOS partitions, built byte by
/// byte (not with DiskKit) the way the FreHD and trs80gp images look.
func makeHardDisk(cylinders: Int, heads: Int, _ parts: [TestPartition], mediaBlock: Bool) -> [UInt8] {
    var hdv = [UInt8](repeating: 0, count: 256 + cylinders * heads * 32 * 256)
    hdv[0] = 0x56; hdv[1] = 0xCB; hdv[2] = 0x10; hdv[4] = 1; hdv[5] = 4
    hdv[28] = UInt8(cylinders & 0xFF); hdv[29] = UInt8(heads * 32 & 0xFF); hdv[30] = 8
    func put(_ p: TestPartition, _ c: Int, _ n: Int, _ data: [UInt8]) {
        let (pc, h, s) = p.physical(c, n)
        let o = 256 + ((pc * heads + h) * 32 + s) * 256
        hdv.replaceSubrange(o..<o + 256, with: data + [UInt8](repeating: 0, count: 256 - data.count))
    }
    for p in parts {
        put(p, 0, 0, [0x00, 0xFE, UInt8(p.dircyl)])
        let gpc = p.gpt * p.sides
        var gat = [UInt8](repeating: 0xFF, count: 256)
        for c in 0..<p.cylinders { gat[c] = UInt8((0xFF << gpc) & 0xFF) }
        gat[0] |= 1
        gat[p.dircyl] = 0xFF
        gat[0xCB] = 0x63
        gat[0xCC] = UInt8(p.cylinders - 35)
        gat[0xCD] = 0x80 | (p.double ? 0x20 : 0) | UInt8(p.gpt - 1)
        gat.replaceSubrange(0xD0..<0xE0, with: Array((p.name.padding(toLength: 8, withPad: " ", startingAt: 0) + "10/28/26").utf8))
        if mediaBlock {
            let start = p.cylinder / p.sides
            gat.replaceSubrange(0xF5..<0x100, with: [0x03, 0x52, 0x53, 0x48,
                UInt8(0x0C | start >> 8), UInt8(0x10 | (p.double ? 0x20 : 0) | p.head), UInt8(start & 0xFF),
                UInt8(p.cylinders - 1), UInt8((p.heads - 1) << 5 | 31),
                UInt8((p.gpt - 1) << 5 | (p.spg - 1)), UInt8(p.dircyl)])
        }
        put(p, p.dircyl, 0, gat)
        var hit = [UInt8](repeating: 0, count: 256)
        hit[0] = LSDOSVolume.hash(Array("BOOT    SYS".utf8))
        hit[1] = LSDOSVolume.hash(Array("DIR     SYS".utf8))
        put(p, p.dircyl, 1, hit)
        func entry(_ name: String, sectors: Int, cyl: Int, granules: Int) -> [UInt8] {
            var e = [UInt8](repeating: 0, count: 32)
            e[0] = 0x5D
            e.replaceSubrange(5..<16, with: Array(name.utf8))
            e[16] = 0x96; e[17] = 0x42
            e[20] = UInt8(sectors)
            e.replaceSubrange(22..<32, with: [UInt8(cyl), UInt8(granules - 1), 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF])
            return e
        }
        put(p, p.dircyl, 2, entry("BOOT    SYS", sectors: 1, cyl: 0, granules: 1))
        put(p, p.dircyl, 3, entry("DIR     SYS", sectors: 18, cyl: p.dircyl, granules: gpc))
    }
    return hdv
}

let hdParts = [
    TestPartition(cylinder: 0, head: 0, cylinders: 40, heads: 4, name: "HARDA"),
    TestPartition(cylinder: 40, head: 0, cylinders: 40, heads: 1, name: "HARDB"),
    TestPartition(cylinder: 40, head: 1, cylinders: 40, heads: 3, name: "HARDC"),
    TestPartition(cylinder: 80, head: 0, cylinders: 36, heads: 2, double: true, name: "HARDD"),
]

// MARK: TRSDOS 1.3

/// A Model III TRSDOS 1.3 data disk as JV3: 40 tracks of 18 double density
/// sectors numbered from 1, directory on track 17, two files
func makeTRSDOS13() -> [UInt8] {
    var sectors: [[Int]: [UInt8]] = [:]
    let fill = [UInt8](repeating: 0xE5, count: 240) + Array("(c) 1980 Tandy  ".utf8)
    for t in 0..<40 { for s in 1...18 { sectors[[t, s]] = fill } }
    var boot = [UInt8](repeating: 0, count: 256)
    boot[0] = 0xFE; boot[1] = 17
    sectors[[0, 1]] = boot
    var gat = [UInt8](repeating: 0, count: 256)
    gat[0] = 0x3F; gat[17] = 0x3F; gat[2] = 0x3F; gat[3] = 0x3F; gat[4] = 0x07; gat[10] = 0x03
    gat.replaceSubrange(0xD0..<0xE0, with: Array("DATA13  08/25/82".utf8))
    sectors[[17, 1]] = gat
    var hit = [UInt8](repeating: 0, count: 256)
    hit[0] = LSDOSVolume.hash(Array("BIG     DAT".utf8))
    hit[1] = LSDOSVolume.hash(Array("SMALL   TXT".utf8))
    sectors[[17, 2]] = hit
    var dir = [UInt8](repeating: 0, count: 240) + Array("(c) 1980 Tandy  ".utf8)
    func entry(_ k: Int, _ name: String, eof: Int, sectors ern: Int, _ ext: [UInt8], month: UInt8, year: UInt8) {
        var e = [UInt8](repeating: 0xFF, count: 48)
        e.replaceSubrange(0..<5, with: [0x10, month, year, UInt8(eof), 0])
        e.replaceSubrange(5..<16, with: Array(name.utf8))
        e.replaceSubrange(16..<20, with: [0xEF, 0x5C, 0xEF, 0x5C])
        e.replaceSubrange(20..<22, with: [UInt8(ern & 0xFF), UInt8(ern >> 8)])
        e.replaceSubrange(22..<22 + ext.count, with: ext)
        dir.replaceSubrange(k * 48..<k * 48 + 48, with: e)
    }
    // BIG/DAT: 15 granules from track 2 granule 0 on into track 4, then track 10
    entry(0, "BIG     DAT", eof: 0x10, sectors: 45, [2, 0x0F, 10, 0x01], month: 4, year: 82)
    entry(1, "SMALL   TXT", eof: 0x05, sectors: 0, [10, 0x21], month: 8, year: 82)
    sectors[[17, 3]] = dir
    for k in 4...18 { sectors[[17, k]] = [UInt8](repeating: 0, count: 240) + Array("(c) 1980 Tandy  ".utf8) }
    // BIG/DAT's sectors hold their own number in the file, from 0
    var n = 0
    for t in [2, 3] { for s in 1...18 { sectors[[t, s]] = [UInt8](repeating: UInt8(n), count: 256); n += 1 } }
    for s in 1...9 { sectors[[4, s]] = [UInt8](repeating: UInt8(n), count: 256); n += 1 }
    for s in 1...3 { sectors[[10, s]] = [UInt8](repeating: UInt8(n), count: 256); n += 1 }
    var header = [UInt8](repeating: 0xFF, count: 2901 * 3 + 1)
    var data: [UInt8] = []
    var i = 0
    for t in 0..<40 {
        for s in 1...18 {
            header.replaceSubrange(3 * i..<3 * i + 3, with: [UInt8(t), UInt8(s), 0x80])
            data += sectors[[t, s]]!
            i += 1
        }
    }
    return header + data
}

test("TRSDOS 1.3 disk") {
    let image = try DiskImage(data: Data(makeTRSDOS13()))
    var v = try LSDOSVolume(image: image)
    expect(v.dos == .trsdos13 && v.diskName == "DATA13")
    expect(v.geometry.granulesPerTrack == 6 && v.geometry.firstSector == 1 && v.geometry.directoryCylinder == 17)
    expect(v.entries.map(\.fileName) == ["BIG/DAT", "SMALL/TXT"], "\(v.entries.map(\.fileName))")
    let big = v.entries[0]
    expect(big.size == 45 * 256 + 0x10 && big.granules == 16, "\(big.size) \(big.granules)")
    expect(big.date == FileDate(year: 1982, month: 4, day: 0))
    let data = v.read(big)
    expect(data.count == big.size && (0..<46).allSatisfy { data[$0 * 256] == UInt8($0) })
    expect(v.check().isEmpty, "\(v.check())")
}

test("TRSDOS 1.3 write, rename, remove") {
    var v = try LSDOSVolume(image: try DiskImage(data: Data(makeTRSDOS13())))
    let free = v.freeGranules
    // 100 granules: runs on over track boundaries, skips the directory track
    let text = (0..<(100 * 768 - 7)).map { UInt8($0 % 251) }
    let e = try v.addFile(named: "LONG/TXT", data: text, date: FileDate(year: 1983, month: 2, day: 9))
    expect(e.dec == 2 && e.size == text.count && e.granules == 100 && e.model3, "\(e.dec) \(e.size) \(e.granules)")
    expect(e.extents.allSatisfy { $0.count <= 31 } && e.extents.count <= 13)
    // no extent covers the directory track
    expect(!e.extents.contains { $0.cylinder * 6 + $0.startGranule <= 17 * 6 + 5
                                 && $0.cylinder * 6 + $0.startGranule + $0.count > 17 * 6 }, "\(e.extents)")
    expect(e.date == FileDate(year: 1983, month: 2, day: 0) && e.raw[3] == UInt8(text.count & 0xFF)
           && Int(e.raw[20]) | Int(e.raw[21]) << 8 == text.count / 256)
    expect(v.read(e) == text && v.freeGranules == free - 100 && v.check().isEmpty, "\(v.check())")
    // what TRSDOS 1.3 reads back: the image, decoded afresh
    var w = try LSDOSVolume(image: try DiskImage(data: v.image.data))
    expect(w.dos == .trsdos13 && w.entry(named: "LONG/TXT").map { w.read($0) } == text)
    try w.rename(w.entry(named: "LONG/TXT")!, to: "SHORT/DOC")
    try w.setAttributes(w.entry(named: "SHORT/DOC")!, system: false, invisible: true, protection: 5)
    let r = w.entry(named: "SHORT/DOC")!
    expect(r.isInvisible && r.protection == 5 && w.check().isEmpty, "\(w.check())")
    try w.remove(r)
    expect(w.entries.map(\.fileName) == ["BIG/DAT", "SMALL/TXT"] && w.freeGranules == free && w.check().isEmpty)
    let again = try w.replaceFile(w.entry(named: "SMALL/TXT")!, data: Array("HELLO".utf8))
    expect(w.read(again) == Array("HELLO".utf8) && w.check().isEmpty, "\(w.check())")
    try w.setDiskName("NEWNAME")
    expect(w.diskName == "NEWNAME")
}

test("TRSDOS 1.3 format") {
    var v = try LSDOSVolume.formatTRSDOS13(name: "fresh", date: FileDate(year: 1982, month: 8, day: 25))
    expect(v.dos == .trsdos13 && v.diskName == "FRESH" && v.diskDate == "08/25/82")
    expect(v.geometry.cylinders == 40 && v.geometry.granulesPerTrack == 6 && v.geometry.firstSector == 1)
    expect(v.entries.isEmpty && v.freeGranules == 39 * 6 - 1 && v.check().isEmpty, "\(v.freeGranules) \(v.check())")
    let text = Array(repeating: Array("A LINE\r".utf8), count: 500).flatMap { $0 }
    let e = try v.addFile(named: "TEXT/TXT", data: text, date: FileDate(year: 2026, month: 11, day: 11))
    expect(v.read(e) == text && v.check().isEmpty)
    // file data gets F8, which TRSDOS 1.3 writes and expects; years have two digits
    let x = e.extents[0]
    if case .dmk(let d) = v.image {
        expect(d.dataMark(SectorAddress(cylinder: x.cylinder, head: 0, sector: x.startGranule * 3 + 1)) == 0xF8)
    }
    expect(e.raw[2] == 26 && e.date == FileDate(year: 2026, month: 11, day: 0))
    let w = try LSDOSVolume(image: try DiskImage(data: v.image.data))
    expect(w.dos == .trsdos13 && w.entries.map(\.fileName) == ["TEXT/TXT"])
}

// The same disk formatted by TRSDOS 1.3 in trs80gp (FORMAT :1, name DATA13,
// password PASSWORD, 11/11/26): TRSDISK_M3REF=path/to/trs80-disk1-0.dsk.
// Only the boot loader (track 0, sectors 1 and 2) is ours, not Tandy's.
if let ref = ProcessInfo.processInfo.environment["TRSDISK_M3REF"] {
    test("TRSDOS 1.3 format matches FORMAT") {
        guard case .dmk(var theirs) = try DiskImage(data: Data(contentsOf: URL(fileURLWithPath: ref))),
              case .dmk(var ours) = try LSDOSVolume.formatTRSDOS13(
                  name: "DATA13", date: FileDate(year: 2026, month: 11, day: 11)).image
        else { expect(false, "not DMK"); return }
        for s in [1, 2] {
            let a = SectorAddress(cylinder: 0, head: 0, sector: s)
            try theirs.write(a, [UInt8](repeating: 0, count: 256))
            try ours.write(a, [UInt8](repeating: 0, count: 256))
        }
        let diff = zip(ours.bytes, theirs.bytes).enumerated().filter { $1.0 != $1.1 }.map(\.offset)
        expect(ours.bytes.count == theirs.bytes.count && diff.isEmpty,
               "\(ours.bytes.count) vs \(theirs.bytes.count), \(diff.count) bytes differ, first at \(diff.first ?? -1)")
    }
}

// MARK: NEWDOS/80

/// A NEWDOS/80 version 2 data disk as FORMAT lays one out with
/// TI=A,TD=E,TC=40,SPT=18,GPL=2,DDSL=31,DDGA=2: 72 lumps of 10 sectors, the
/// directory in lump 31, which is cylinder 17 sector 4 (mid-track)
func makeNewdos80() throws -> DiskImage {
    let blank = DMKImage.blank(cylinders: 40, sides: 1, layout: .fiveInch, sectorOrder: { _, _ in Array(0..<18) },
                               dataMark: { c, _, s in c == 17 && (4..<14).contains(s) ? 0xF8 : 0xFB })
    var image = DiskImage.dmk(blank)
    func put(_ linear: Int, _ data: [UInt8]) throws {
        try image.write(SectorAddress(cylinder: linear / 18, head: 0, sector: linear % 18),
                        data + [UInt8](repeating: 0, count: 256 - data.count))
    }
    try put(0, [0x00, 0xFE, 31])
    var gat = [UInt8](repeating: 0xFF, count: 256)
    for l in 0..<72 { gat[l] = 0xFC; gat[0x60 + l] = 0xFC }
    gat[0] = 0xFD; gat[31] = 0xFF
    gat[0xCB] = 0x82; gat[0xCC] = 0; gat[0xCD] = 0; gat[0xCE] = 0xE0; gat[0xCF] = 0x42
    gat.replaceSubrange(0xD0..<0xE0, with: Array("NDTEST  11/15/26".utf8))
    gat.replaceSubrange(0xE0..<0xE1, with: [0x0D])
    try put(310, gat)
    var hit = [UInt8](repeating: 0, count: 256)
    hit[0] = LSDOSVolume.hash(Array("BOOT    SYS".utf8)); hit[1] = LSDOSVolume.hash(Array("DIR     SYS".utf8))
    try put(311, hit)
    func entry(_ name: String, _ sectors: Int, _ lump: Int, _ granules: Int) -> [UInt8] {
        [0x5E, 0x20, 0, 0, 0] + Array(name.utf8) + [0x96, 0x42, 0x96, 0x42, UInt8(sectors), 0,
            UInt8(lump), UInt8(granules - 1)] + [UInt8](repeating: 0xFF, count: 8)
    }
    var first = entry("BOOT    SYS", 5, 0, 1)
    first += [UInt8](repeating: 0, count: 224)
    try put(312, first)                                        // DEC 00
    var second = entry("DIR     SYS", 10, 31, 2)
    second[0] = 0x5D
    try put(313, second)                                       // DEC 01
    for k in 314..<320 { try put(k, []) }
    return image
}

test("NEWDOS/80 layout and PDRIVE") {
    // a lump runs on over tracks and sides; cylinder 0 skipped (TI=..K)
    let l = Newdos80Layout(firstDataCylinder: 1, sectorsPerTrack: 18, sides: 2, firstSector: 0, granulesPerLump: 6,
                           imageLumps: 0, lumpCount: 0, dirLump: 0, version: 0x82, pdrive: nil)
    expect(l.physical(linear: 0) == SectorAddress(cylinder: 1, head: 0, sector: 0))
    expect(l.physical(linear: 20) == SectorAddress(cylinder: 1, head: 1, sector: 2))
    expect(l.physical(linear: 36 + 17) == SectorAddress(cylinder: 2, head: 0, sector: 17))
    let p = Pdrive(interface: "C", track0OtherDensity: true, driveType: "E", tracks: 43, sectorsPerTrack: 18, stepRate: 0,
                   granulesPerLump: 2, dirLump: 17, dirGranules: 2, lumps: 77, fromTable: true)
    expect(p.description == "TI=CK,TD=E,TC=43,SPT=18,TSR=0,GPL=2,DDSL=17,DDGA=2", p.description)
}

test("NEWDOS/80 read, write, remove") {
    var v = try LSDOSVolume(image: makeNewdos80())
    guard let nd = v.newdos else { expect(false, "not NEWDOS/80: \(v.dos)"); return }
    expect(v.dos == .newdos80 && nd.granulesPerLump == 2 && nd.lumpCount == 72 && nd.dirLump == 31 && nd.sides == 1)
    expect(v.diskName == "NDTEST" && v.entries.map(\.fileName) == ["BOOT/SYS", "DIR/SYS"], "\(v.entries.map(\.fileName))")
    expect(nd.pdrive?.description == "TI=A,TD=E,TC=40,SPT=18,GPL=2,DDSL=31,DDGA=2", nd.pdrive?.description ?? "-")
    expect(v.check().isEmpty && v.writeRefusal == nil, "\(v.check()) \(v.writeRefusal ?? "")")
    let free = v.freeGranules
    expect(free == 72 * 2 - 1 - 2, "\(free) free")
    // 30 granules: runs over track boundaries and around the directory lump
    let data = (0..<(30 * 1280 - 100)).map { UInt8($0 % 253) }
    let e = try v.addFile(named: "BIG/DAT", data: data)
    expect(e.date == nil && e.raw[1] == 0x20 && e.raw[18] == 0x96 && e.raw[19] == 0x42)
    expect(e.dec & 0x1F == Int(LSDOSVolume.hash(Array("BIG     DAT".utf8)) & 0x1F) % 8, "DEC \(e.dec)")
    expect(!e.extents.contains { $0.cylinder == 31 } && v.freeGranules == free - 30 && v.check().isEmpty, "\(v.check())")
    // what NEWDOS/80 reads back: the image, decoded afresh
    var w = try LSDOSVolume(image: try DiskImage(data: v.image.data))
    expect(w.dos == .newdos80 && w.entry(named: "BIG/DAT").map { w.read($0) } == data)
    try w.rename(w.entry(named: "BIG/DAT")!, to: "OTHER/DAT")
    try w.remove(w.entry(named: "OTHER/DAT")!)
    expect(w.entries.map(\.fileName) == ["BOOT/SYS", "DIR/SYS"] && w.freeGranules == free && w.check().isEmpty)
}

// Real NEWDOS/80 disks: TRSDISK_NEWDOS=path:path. Every file reads, Check
// Disk is clean, and a disk TRSDisk may write takes a file and gives it back.
for path in (ProcessInfo.processInfo.environment["TRSDISK_NEWDOS"] ?? "").split(separator: ":") {
    let url = URL(fileURLWithPath: String(path))
    test("NEWDOS/80 \(url.lastPathComponent)") {
        var v = try LSDOSVolume(image: try DiskImage(data: Data(contentsOf: url)))
        expect(v.dos == .newdos80, "\(v.dos)")
        expect(v.check().isEmpty, "\(v.check())")
        for e in v.entries { expect(v.read(e).count == e.size, e.fileName) }
        print("     \(v.diskName): \(v.entries.count) files, \(v.newdos?.pdrive?.description ?? "")"
              + (v.writeRefusal.map { " - not written: \($0)" } ?? ""))
        if v.writeRefusal == nil, v.freeGranules > 0 {
            let text = Array("HELLO FROM TRSDISK\r".utf8)
            try v.addFile(named: "TRSDISK/TST", data: text)
            let w = try LSDOSVolume(image: try DiskImage(data: v.image.data))
            expect(w.entry(named: "TRSDISK/TST").map { w.read($0) } == text && w.check().isEmpty, "\(w.check())")
        }
    }
}

test("hard disk partitions") {
    let hdv = try HDVImage(bytes: makeHardDisk(cylinders: 160, heads: 4, hdParts, mediaBlock: true))
    expect(hdv.heads == 4 && hdv.cylinders == 160)
    let found = HardDiskPartition.find(in: hdv)
    expect(found.map(\.name) == ["HARDA", "HARDB", "HARDC", "HARDD"], "\(found.map(\.name))")
    for (p, t) in zip(found, hdParts) {
        expect(p.cylinderOffset == t.cylinder && p.headOffset == t.head && p.heads == t.heads
               && p.cylinders == t.cylinders && p.doubleCylinders == t.double, t.name)
        let v = try LSDOSVolume(image: .hdv(hdv), partition: p)
        expect(v.diskName == t.name && v.entries.map(\.fileName) == ["BOOT/SYS", "DIR/SYS"], t.name)
        expect(v.entrySectors == 16)
        expect(v.check().isEmpty, "\(t.name): \(v.check())")
    }
    // the double cylinder partition: sector n of side 1 is on the odd cylinder
    let d = found[3]
    expect(d.physical(cylinder: 3, sector: 64 + 33) == SectorAddress(cylinder: 80 + 7, head: 1, sector: 1))
}

test("hard disk without media data block") {
    let one = [TestPartition(cylinder: 0, head: 0, cylinders: 60, heads: 4, name: "ONLY")]
    let hdv = try HDVImage(bytes: makeHardDisk(cylinders: 60, heads: 4, one, mediaBlock: false))
    let found = HardDiskPartition.find(in: hdv)
    expect(found.count == 1 && found.first?.heads == 4 && found.first?.cylinders == 60)
    let v = try LSDOSVolume(image: .hdv(hdv))          // opens the first partition
    expect(v.diskName == "ONLY" && v.partition != nil)
}

/// The same disk the way trs80gp keeps a Model II hard disk: 512 byte
/// sectors holding 256 bytes each, no heads in the header, no boot sector
/// and the 6.3.1 media data block (03 '631').
func modelIIHardDisk(_ hdv: [UInt8]) -> [UInt8] {
    var m2 = Array(hdv[0..<256])
    m2[8] = 0x0A; m2[26] = 0; m2[29] = 0
    for i in 0..<(hdv.count - 256) / 256 {
        var s = Array(hdv[256 + i * 256..<512 + i * 256])
        if s[1] == 0xFE { s = [UInt8](repeating: 0, count: 256) }
        if s[0xF5..<0xF9] == [0x03, 0x52, 0x53, 0x48] { s.replaceSubrange(0xF6..<0xF9, with: Array("631".utf8)) }
        m2 += s + [UInt8](repeating: 0, count: 256)
    }
    return m2
}

test("Model II hard disk with 512 byte sectors") {
    let parts = Array(hdParts[0..<1])
    let bytes = modelIIHardDisk(makeHardDisk(cylinders: 40, heads: 4, parts, mediaBlock: true))
    var hdv = try HDVImage(bytes: bytes)
    expect(hdv.slotSize == 512 && hdv.heads == 4 && hdv.cylinders == 40, "\(hdv.heads) \(hdv.cylinders)")
    let found = HardDiskPartition.find(in: hdv)
    expect(found.map(\.name) == ["HARDA"] && found.first?.cylinders == 40, "\(found.map(\.name))")
    // a write fills the first half of the sector only
    let a = SectorAddress(cylinder: 3, head: 2, sector: 5)
    try hdv.write(a, [UInt8](repeating: 0xA5, count: 256))
    let o = 256 + ((3 * 4 + 2) * 32 + 5) * 512
    expect(hdv.read(a) == [UInt8](repeating: 0xA5, count: 256) && hdv.bytes[o + 255] == 0xA5
           && hdv.bytes[o + 256] == 0 && hdv.bytes.count == bytes.count)
    var v = try LSDOSVolume(image: .hdv(hdv))
    try v.addFile(named: "TEST/TXT", data: Array(repeating: 0x41, count: 1000))
    expect(v.check().isEmpty && v.entries.contains { $0.fileName == "TEST/TXT" }, "\(v.check())")
}

test("hard disk whose header says 256 sectors per cylinder") {
    // 4 heads formatted, but byte 29 = 0 (256 sectors, 8 heads), as some
    // emulators write it; the GAT's media data block tells
    var bytes = makeHardDisk(cylinders: 40, heads: 4, Array(hdParts[0..<1]), mediaBlock: true)
    bytes[29] = 0
    let hdv = try HDVImage(bytes: bytes)
    expect(hdv.heads == 4, "\(hdv.heads) heads")
    expect(HardDiskPartition.find(in: hdv).map(\.name) == ["HARDA"])
}

test("hard disk write, read, remove") {
    let image = try DiskImage(data: Data(makeHardDisk(cylinders: 160, heads: 4, hdParts, mediaBlock: true)))
    guard case .hdv(let hdv) = image else { return expect(false, "not HDV") }
    let found = HardDiskPartition.find(in: hdv)
    for p in found {
        var v = try LSDOSVolume(image: image, partition: p)
        let free = v.freeGranules
        let data = bytes(70_000, seed: UInt8(p.headOffset + 3))
        let e = try v.addFile(named: "BIG/DAT", data: data)
        expect(v.read(e) == data, p.name)
        expect(v.check().isEmpty, "\(p.name): \(v.check())")
        // reopened from the bytes, and the other partitions are untouched
        let again = try DiskImage(data: v.image.data)
        guard case .hdv(let h2) = again else { return expect(false) }
        for q in HardDiskPartition.find(in: h2) {
            let w = try LSDOSVolume(image: again, partition: q)
            expect((w.entry(named: "BIG/DAT") != nil) == (q == p), "\(p.name) -> \(q.name)")
            if q == p { expect(w.entry(named: "BIG/DAT").map(w.read) == data) }
        }
        try v.remove(v.entry(named: "BIG/DAT")!)
        expect(v.freeGranules == free && v.check().isEmpty)
    }
}

test("truncated hard disk image grows when written") {
    var full = makeHardDisk(cylinders: 160, heads: 4, hdParts, mediaBlock: true)
    full.removeLast(full.count - (256 + 120 * 4 * 32 * 256))     // HARDD's GAT is on 116
    let image = try DiskImage(data: Data(full))
    guard case .hdv(let hdv) = image else { return expect(false) }
    expect(hdv.cylinders == 120)
    let found = HardDiskPartition.find(in: hdv)
    guard found.count == 4 else { return expect(false, "\(found.map(\.name))") }
    let p = found[3]
    var v = try LSDOSVolume(image: image, partition: p)
    let data = bytes(900_000)
    let e = try v.addFile(named: "FILL/DAT", data: data)
    expect(v.read(e) == data)
    guard case .hdv(let grown) = v.image else { return expect(false) }
    expect(grown.cylinders > 120)
    let w = try LSDOSVolume(image: .hdv(try HDVImage(bytes: grown.bytes)), partition: p)
    expect(w.entry(named: "FILL/DAT").map(w.read) == data)
}

// Real hard disk images, if given: TRSDISK_HARDDISKS=path:path swift run diskkit-tests
for path in (ProcessInfo.processInfo.environment["TRSDISK_HARDDISKS"] ?? "").split(separator: ":") {
    test("hard disk \(URL(fileURLWithPath: String(path)).lastPathComponent)") {
        let image = try DiskImage(data: Data(contentsOf: URL(fileURLWithPath: String(path))))
        guard case .hdv(let hdv) = image else { return expect(false, "not HDV") }
        let found = HardDiskPartition.find(in: hdv)
        expect(!found.isEmpty, "no partitions")
        for p in found {
            let v = try LSDOSVolume(image: image, partition: p)
            print("     \(p.name.isEmpty ? "-" : p.name) (\(p.location)): \(v.entries.count) files, \(v.freeBytes / 1024)K free")
            expect(v.check().isEmpty, "\(p.name): \(v.check())")
        }
    }
}

// MyDOS/80 MNFS disks and hard disks: TRSDISK_MNFS=path:path. Every volume
// is found, every folder lists, every file reads to its size, and Check is
// clean - except on disks whose name says Damaged, where it must not be.
for path in (ProcessInfo.processInfo.environment["TRSDISK_MNFS"] ?? "").split(separator: ":") {
    let url = URL(fileURLWithPath: String(path))
    test("MNFS \(url.lastPathComponent)") {
        let image = try DiskImage(data: Data(contentsOf: url))
        let vols = MNFSVolume.find(in: image)
        expect(!vols.isEmpty, "no volumes")
        let damaged = url.lastPathComponent.contains("Damaged")
        for loc in vols {
            let v = try MNFSVolume(image: image, location: loc)
            var files = 0, folders = 0, longNames = 0, unreadable = 0
            func walk(_ folder: Int) throws {
                for e in try v.entries(in: folder) {
                    if e.hasLongName { longNames += 1 }
                    if e.isDirectory {
                        folders += 1
                        try walk(e.inode)
                    } else if let data = try? v.read(e) {
                        expect(data.count == e.size, e.name)
                        files += 1
                    } else {
                        unreadable += 1
                    }
                }
            }
            try walk(MNFSVolume.rootInode)
            let problems = v.check()
            expect(damaged ? !problems.isEmpty : problems.isEmpty && unreadable == 0, "\(problems)")
            print("     \(v.label): \(files) files, \(folders) folders, \(longNames) long names"
                  + (unreadable > 0 ? ", \(unreadable) unreadable" : "")
                  + ", \((v.freeBytes ?? 0) / 1024)K free" + (problems.isEmpty ? "" : " - \(problems.first!)"))
        }
    }
}

test("not MNFS") {
    // an LS-DOS disk has no MNFS volume
    let v = try LSDOSVolume.format(cylinders: 40, sides: 1, name: "DATA")
    expect(MNFSVolume.find(in: v.image).isEmpty)
    expect((try? MNFSVolume(image: v.image)) == nil)
}

print(failures == 0 ? "\nall tests passed" : "\n\(failures) failure(s)")
exit(failures == 0 ? 0 : 1)
