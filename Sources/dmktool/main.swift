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
//   dmktool mnfs IMAGE [VOLUME]              MyDOS/80 MNFS: the volumes, the tree
//   dmktool mnfs-get IMAGE VOLUME PATH OUTPUT   (VOLUME: 1, 2 ... in disk order)
//   dmktool mnfs-check IMAGE [VOLUME]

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
    fail("usage: dmktool ls|get|put|rm|new|new13|check|fix|mnfs|mnfs-get|mnfs-check IMAGE ...")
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
    case "mnfs", "mnfs-get", "mnfs-check":
        let image = try DiskImage(data: Data(contentsOf: URL(fileURLWithPath: path)))
        let vols = MNFSVolume.find(in: image)
        guard !vols.isEmpty else { fail("\(path): no MNFS volumes") }
        let pick = args.first.flatMap(Int.init)
        if let n = pick, !(1...vols.count).contains(n) { fail("there are \(vols.count) volume(s)") }
        let chosen = pick.map { [vols[$0 - 1]] } ?? vols
        if cmd == "mnfs-get" {
            guard args.count == 3, let loc = chosen.first else { fail("usage: dmktool mnfs-get IMAGE VOLUME PATH OUTPUT") }
            let v = try MNFSVolume(image: image, location: loc)
            var folder = MNFSVolume.rootInode
            let parts = args[1].split(separator: "/").map(String.init)
            for (i, part) in parts.enumerated() {
                guard let e = try v.entries(in: folder).first(where: {
                    $0.name.caseInsensitiveCompare(part) == .orderedSame
                        || $0.alias.caseInsensitiveCompare(part.replacingOccurrences(of: ".", with: "/")) == .orderedSame
                }) else { fail("\(part) not found") }
                if i == parts.count - 1 {
                    try Data(try v.read(e)).write(to: URL(fileURLWithPath: args[2]))
                } else {
                    folder = e.inode
                }
            }
            break
        }
        var bad = false
        for loc in chosen {
            let v = try MNFSVolume(image: image, location: loc)
            let used = v.usedClusters.map { "\($0)" } ?? "?"
            print("volume \((vols.firstIndex(of: loc) ?? 0) + 1): \"\(v.label)\" at block \(loc.firstBlock), \(v.blocks) blocks, "
                  + "cluster \(1 << v.clusterShift), data from \(v.firstDataBlock), \(used) of \(v.clusterCount) clusters used"
                  + (v.isBootable ? ", bootable (MYDOS.SYS at \(v.bootPointer.block)+\(v.bootPointer.count))" : ""))
            if cmd == "mnfs-check" {
                let problems = v.check()
                print(problems.isEmpty ? "  OK" : problems.map { "  " + $0 }.joined(separator: "\n"))
                bad = bad || !problems.isEmpty
                continue
            }
            let f = DateFormatter()
            f.dateFormat = "yyyy-MM-dd HH:mm:ss"
            f.timeZone = TimeZone(identifier: "UTC")
            func walk(_ folder: Int, _ depth: Int) throws {
                for e in try v.entries(in: folder) {
                    let pad = String(repeating: "  ", count: depth)
                    let name = e.isDirectory ? e.name + "/" : e.name
                    let alias = e.hasLongName ? "[\(e.alias)]" : ""
                    let date = e.modified.map { f.string(from: $0) + "Z" } ?? ""
                    print(String(format: "  %@%-36@ %-14@ %8@ %-5@ ino %4d  %@", pad, name as NSString, alias as NSString,
                                 (e.isDirectory ? "<DIR>" : "\(e.size)") as NSString, e.attributeString as NSString,
                                 e.inode, date as NSString))
                    if e.isDirectory { try walk(e.inode, depth + 1) }
                }
            }
            try walk(MNFSVolume.rootInode, 0)
        }
        exit(bad ? 1 : 0)
    default:
        fail("unknown command \(cmd)")
    }
} catch {
    fail(error.localizedDescription)
}
