import DiskKit
import Foundation

// dmktool - command line access to LS-DOS disk images
//
//   dmktool ls  IMAGE
//   dmktool get IMAGE FILE/EXT [OUTPUT]
//   dmktool put IMAGE HOSTFILE [FILE/EXT]
//   dmktool rm  IMAGE FILE/EXT
//   dmktool new IMAGE CYLINDERS SIDES [NAME]   (77 cylinders: an 8" Model II disk)
//   dmktool check IMAGE
//   dmktool fix IMAGE      (directory data marks, see LSDOSVolume.repairDirectoryMarks)

func fail(_ msg: String) -> Never {
    FileHandle.standardError.write(Data((msg + "\n").utf8))
    exit(1)
}

func open(_ path: String) -> LSDOSVolume {
    do {
        return try LSDOSVolume(image: DiskImage(data: Data(contentsOf: URL(fileURLWithPath: path))))
    } catch {
        fail("\(path): \(error.localizedDescription)")
    }
}

func save(_ v: LSDOSVolume, _ path: String) {
    do { try v.image.data.write(to: URL(fileURLWithPath: path)) } catch { fail(error.localizedDescription) }
}

func file(_ v: LSDOSVolume, _ name: String) -> DirectoryEntry {
    guard let e = v.entry(named: name.replacingOccurrences(of: ".", with: "/")) else {
        fail("\(name) not found")
    }
    return e
}

var args = Array(CommandLine.arguments.dropFirst())
guard args.count >= 2 else {
    fail("usage: dmktool ls|get|put|rm|new|new13|check|fix IMAGE ...")
}
let cmd = args.removeFirst(), path = args.removeFirst()

do {
    switch cmd {
    case "ls":
        let v = open(path)
        let g = v.geometry
        if let nd = v.newdos {
            print("\(v.diskName)  NEWDOS/80  \(nd.pdrive?.description ?? ""), \(nd.lumpCount) lumps, dir in lump \(nd.dirLump)")
        } else {
            print("\(v.diskName)  \(v.diskDate)  \(g.cylinders) cyl, \(g.sides) side(s), dir on \(g.directoryCylinder)")
        }
        for e in v.entries {
            let d = e.date.map { $0.day == 0 ? String(format: "%02d-%04d", $0.month, $0.year)
                                                   : String(format: "%02d-%02d-%04d", $0.day, $0.month, $0.year) } ?? ""
            print(String(format: "%-13@ %7d  %-4@ %-6@ %@", e.fileName as NSString, e.size,
                         e.attributeString as NSString, e.protectionName as NSString, d as NSString))
        }
        print("\(v.freeBytes / 1024)K free")
    case "get":
        let v = open(path)
        let e = file(v, args[0])
        let out = args.count > 1 ? args[1] : e.hostName
        try Data(v.read(e)).write(to: URL(fileURLWithPath: out))
    case "put":
        var v = open(path)
        let host = URL(fileURLWithPath: args[0])
        let name = args.count > 1 ? args[1] : LSDOSVolume.suggestedName(for: host.lastPathComponent)
        if let old = v.entry(named: name.replacingOccurrences(of: ".", with: "/")) { try v.remove(old) }
        try v.addFile(named: name, data: [UInt8](Data(contentsOf: host)))
        save(v, path)
    case "rm":
        var v = open(path)
        try v.remove(file(v, args[0]))
        save(v, path)
    case "new":
        guard args.count >= 2, let c = Int(args[0]), let s = Int(args[1]) else {
            fail("usage: dmktool new IMAGE CYLINDERS SIDES [NAME]")
        }
        save(try LSDOSVolume.format(cylinders: c, sides: s, name: args.count > 2 ? args[2] : "DATA",
                                    size: c == 77 ? .eightInch : .fiveInch), path)
    case "new13":
        save(try LSDOSVolume.formatTRSDOS13(name: args.first ?? "DATA"), path)
    case "check":
        let v = open(path)
        let problems = v.check()
        problems.forEach { print($0) }
        print(problems.isEmpty ? "OK" : "\(problems.count) problem(s)")
        exit(problems.isEmpty ? 0 : 1)
    case "fix":
        var v = open(path)
        let n = try v.repairDirectoryMarks()
        if n > 0 { save(v, path) }
        print(n == 0 ? "nothing to fix" : "gave \(n) directory sector(s) the F8 data mark")
    default:
        fail("unknown command \(cmd)")
    }
} catch {
    fail(error.localizedDescription)
}
