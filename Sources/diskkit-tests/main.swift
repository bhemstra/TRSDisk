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
    do { try body() } catch {
        failures += 1
        print("  FAIL \(name) threw \(error)")
    }
    print(failures == before ? "ok   \(name)" : "FAIL \(name)")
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

print(failures == 0 ? "\nall tests passed" : "\n\(failures) failure(s)")
exit(failures == 0 ? 0 : 1)
