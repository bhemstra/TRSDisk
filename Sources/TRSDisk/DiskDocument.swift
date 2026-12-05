import DiskKit
import SwiftUI
import UniformTypeIdentifiers

extension UTType {
    /// TRS-80 virtual floppy or hard disk (.dsk, .dmk, .jv3, .hdv); declared in Info.plist
    static let trsDisk = UTType(exportedAs: "local.trsdisk.disk-image", conformingTo: .data)
    /// A file dragged from one TRSDisk window to another; declared in Info.plist
    static let trsFile = UTType(exportedAs: "local.trsdisk.file", conformingTo: .data)
}

/// A file on its way from one window to another, with what the Finder
/// would lose: its LS-DOS name, date and attributes. (A dragged file
/// reaches the Finder as a file promise, which a drop in a window can't
/// open, so the file itself travels along.)
struct DraggedFile: Codable {
    var source: UUID
    var name: String
    var data: [UInt8]
    var system: Bool
    var invisible: Bool
    var protection: Int
    var date: [Int?]?        // year, month, day, hour, minute
}

/// A logical drive of a hard disk: an LS-DOS partition or an MNFS volume
enum VolumeChoice: Hashable, Identifiable {
    case lsdos(HardDiskPartition)
    case mnfs(MNFSLocation)

    var id: String {
        switch self {
        case .lsdos(let p): "lsdos " + p.id
        case .mnfs(let m): "mnfs \(m.firstBlock)"
        }
    }

    /// Linear position on the hard disk, in 256 byte blocks
    func start(heads: Int) -> Int {
        switch self {
        case .lsdos(let p): (p.cylinderOffset * heads + p.headOffset) * HDVImage.sectorsPerTrack
        case .mnfs(let m): m.firstBlock
        }
    }
}

/// One open disk image. Every change replaces the whole image and registers
/// the previous one for undo, so undo/redo and "edited" work for free.
final class DiskDocument: ReferenceFileDocument, ObservableObject {
    static var readableContentTypes: [UTType] { [.trsDisk, .data] }
    // .data too, so that FreHD's hard4-0 (no extension) is saved as it is
    static var writableContentTypes: [UTType] { [.trsDisk, .data] }

    @Published private(set) var image: DiskImage
    @Published private(set) var volume: LSDOSVolume?
    /// A MyDOS/80 MNFS volume, read-only (instead of `volume`)
    @Published private(set) var mnfs: MNFSVolume?
    @Published private(set) var volumeError: String?
    /// The LS-DOS partitions (logical drives) of a hard disk; empty for a floppy
    @Published private(set) var partitions: [HardDiskPartition] = []
    /// The MNFS volumes of a hard disk
    @Published private(set) var mnfsVolumes: [MNFSLocation] = []
    /// All logical drives of a hard disk, in disk order
    @Published private(set) var choices: [VolumeChoice] = []
    /// The logical drive shown, on a hard disk
    @Published var choice: VolumeChoice? {
        didSet { if choice != oldValue { reload() } }
    }
    /// The LS-DOS partition shown
    var partition: HardDiskPartition? {
        if case .lsdos(let p) = choice { return p }
        return nil
    }
    /// Goes up with every change to the image (cheaper to watch than the
    /// image itself, which can be 40MB)
    @Published private(set) var version = 0
    /// A new, untitled document: the window asks which disk to create
    @Published var needsSetup: Bool
    /// Tells a drop on this window from a drop from elsewhere
    let id = UUID()

    init() {
        let v = try! LSDOSVolume.format(cylinders: 40, sides: 1, name: "DATA")
        image = v.image
        volume = v
        needsSetup = true
    }

    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else {
            throw CocoaError(.fileReadCorruptFile)
        }
        image = try DiskImage(data: data)
        needsSetup = false
        reload()
    }

    func snapshot(contentType: UTType) throws -> DiskImage { image }

    func fileWrapper(snapshot: DiskImage, configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: snapshot.data)
    }

    private func reload() {
        version += 1
        if case .hdv(let h) = image {
            partitions = HardDiskPartition.find(in: h)
            mnfsVolumes = MNFSVolume.find(in: image)
            choices = (partitions.map(VolumeChoice.lsdos) + mnfsVolumes.map(VolumeChoice.mnfs))
                .sorted { $0.start(heads: h.heads) < $1.start(heads: h.heads) }
            // keep the drive shown; its name may have changed
            let current = choices.first { $0.id == choice?.id } ?? choices.first
            if current != choice { choice = current; return }
            volume = nil
            mnfs = nil
            switch current {
            case nil:
                volumeError = "No LS-DOS, LDOS or MNFS volumes found on this hard disk."
            case .lsdos(let p):
                do {
                    volume = try LSDOSVolume(image: image, partition: p)
                    volumeError = nil
                } catch {
                    volumeError = error.localizedDescription
                }
            case .mnfs(let m):
                do {
                    mnfs = try MNFSVolume(image: image, location: m)
                    volumeError = nil
                } catch {
                    volumeError = error.localizedDescription
                }
            }
            return
        }
        partitions = []
        mnfsVolumes = []
        choices = []
        // an MNFS superblock (magic and CRC) is unmistakable; look for it first
        if let m = MNFSVolume.find(in: image).first, let v = try? MNFSVolume(image: image, location: m) {
            mnfs = v
            volume = nil
            volumeError = nil
            return
        }
        mnfs = nil
        do {
            volume = try LSDOSVolume(image: image)
            volumeError = nil
        } catch {
            volume = nil
            volumeError = error.localizedDescription
        }
    }

    private func setImage(_ new: DiskImage, old: DiskImage, action: String, undo: UndoManager?) {
        image = new
        reload()
        undo?.registerUndo(withTarget: self) { doc in
            doc.setImage(old, old: new, action: action, undo: undo)
        }
        undo?.setActionName(action)
    }

    /// Applies a change to the file system as one undoable step.
    func modify(_ action: String, undo: UndoManager?, _ change: (inout LSDOSVolume) throws -> Void) throws {
        guard var v = volume else { throw LSDOSError.notLSDOS }
        try change(&v)
        setImage(v.image, old: image, action: action, undo: undo)
    }

    /// Replaces the disk with a freshly formatted one.
    func format(cylinders: Int, sides: Int, name: String, size: DiskSize = .fiveInch,
                dos: LSDOSVolume.DOS = .lsdos, undo: UndoManager?) throws {
        let v = dos == .trsdos13 ? try LSDOSVolume.formatTRSDOS13(name: name)
                                 : try LSDOSVolume.format(cylinders: cylinders, sides: sides, name: name, size: size)
        setImage(v.image, old: image, action: "Format Disk", undo: undo)
    }

    // MARK: files

    struct ImportItem {
        var label: String
        var name: String
        var data: [UInt8]
        /// Dragged from another window: its date and attributes come along
        var origin: DraggedFile?
    }

    func dragged(_ e: DirectoryEntry) -> DraggedFile {
        DraggedFile(source: id, name: e.fileName, data: contents(of: e), system: e.isSystem,
                    invisible: e.isInvisible, protection: e.protection,
                    date: e.date.map { [$0.year, $0.month, $0.day, $0.hour, $0.minute] })
    }

    /// Files dragged in from other windows; those from this one are left out.
    func prepareImport(_ files: [DraggedFile]) -> [ImportItem] {
        files.filter { $0.source != id }
            .map { ImportItem(label: $0.name, name: $0.name, data: $0.data, origin: $0) }
    }

    /// Reads Mac files for import and works out their LS-DOS names.
    func prepareImport(_ urls: [URL], asText: Bool) -> (items: [ImportItem], errors: [String]) {
        var items: [ImportItem] = []
        var errors: [String] = []
        for url in urls {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue {
                errors.append("\(url.lastPathComponent): folders can't be copied to the disk")
                continue
            }
            do {
                var data = [UInt8](try Data(contentsOf: url))
                if asText { data = TextConversion.toTRS(data) }
                items.append(ImportItem(label: url.lastPathComponent,
                                        name: LSDOSVolume.suggestedName(for: url.lastPathComponent), data: data))
            } catch {
                errors.append("\(url.lastPathComponent): \(error.localizedDescription)")
            }
        }
        return (items, errors)
    }

    /// Adds files; existing names are replaced when `replace` is set and
    /// skipped otherwise. Returns a message for every file that failed.
    func add(_ items: [ImportItem], replace: Bool, undo: UndoManager?) -> [String] {
        var errors: [String] = []
        do {
            try modify(items.count == 1 ? "Add \(items[0].name)" : "Add Files", undo: undo) { v in
                for item in items {
                    do {
                        if let old = v.entry(named: item.name) {
                            guard replace else { continue }
                            try v.remove(old)
                        }
                        if let o = item.origin {
                            var date = FileDate(Date())
                            if let d = o.date, d.count == 5, let y = d[0], let m = d[1], let day = d[2] {
                                date = FileDate(year: y, month: m, day: max(day, 1), hour: d[3], minute: d[4])
                            }
                            let new = try v.addFile(named: item.name, data: item.data, date: date)
                            try v.setAttributes(new, system: o.system, invisible: o.invisible,
                                                protection: o.protection)
                        } else {
                            try v.addFile(named: item.name, data: item.data)
                        }
                    } catch {
                        errors.append("\(item.label): \(error.localizedDescription)")
                    }
                }
            }
        } catch {
            errors.append(error.localizedDescription)
        }
        return errors
    }

    func remove(_ entries: [DirectoryEntry], undo: UndoManager?) throws {
        try modify(entries.count == 1 ? "Delete \(entries[0].fileName)" : "Delete Files", undo: undo) { v in
            for e in entries { try v.remove(e) }
        }
    }

    func contents(of e: DirectoryEntry) -> [UInt8] { volume?.read(e) ?? [] }

    // MARK: MNFS (read-only)

    func contents(of e: MNFSEntry) throws -> [UInt8] {
        guard let v = mnfs else { throw MNFSError.notMNFS }
        return try v.read(e)
    }

    /// Writes a file to a temporary folder, for dragging to the Finder.
    func temporaryCopy(of e: MNFSEntry) -> URL? {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("TRSDisk-\(UUID().uuidString)", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let url = dir.appendingPathComponent(e.hostName)
            if e.isDirectory {
                _ = export([e], to: dir, asText: false)
            } else {
                try Data(contents(of: e)).write(to: url)
            }
            return url
        } catch {
            return nil
        }
    }

    /// Exports files, and folders with everything in them, into a folder
    /// without overwriting anything there.
    func export(_ entries: [MNFSEntry], to folder: URL, asText: Bool) -> [String] {
        var errors: [String] = []
        for e in entries {
            let base = e.isDirectory || !asText ? e.hostName : e.hostName + ".txt"
            var url = folder.appendingPathComponent(base)
            var n = 2
            while FileManager.default.fileExists(atPath: url.path) {
                let u = URL(fileURLWithPath: base)
                let ext = e.isDirectory ? "" : u.pathExtension
                let stem = e.isDirectory ? base : u.deletingPathExtension().lastPathComponent
                url = folder.appendingPathComponent(ext.isEmpty ? "\(stem) \(n)" : "\(stem) \(n).\(ext)")
                n += 1
            }
            do {
                if e.isDirectory {
                    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
                    let inside = try mnfs?.entries(in: e.inode) ?? []
                    errors += export(inside, to: url, asText: asText)
                } else {
                    var data = try contents(of: e)
                    if asText { data = TextConversion.toMac(data) }
                    try Data(data).write(to: url)
                }
            } catch {
                errors.append("\(e.name): \(error.localizedDescription)")
            }
        }
        return errors
    }

    /// Writes a file to a temporary folder, for dragging to the Finder.
    func temporaryCopy(of e: DirectoryEntry) -> URL? {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("TRSDisk-\(UUID().uuidString)", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let url = dir.appendingPathComponent(e.hostName)
            try Data(contents(of: e)).write(to: url)
            return url
        } catch {
            return nil
        }
    }

    /// Exports files into a folder without overwriting anything there.
    func export(_ entries: [DirectoryEntry], to folder: URL, asText: Bool) -> [String] {
        var errors: [String] = []
        for e in entries {
            var data = contents(of: e)
            if asText { data = TextConversion.toMac(data) }
            let base = asText ? e.hostName + ".txt" : e.hostName
            var url = folder.appendingPathComponent(base)
            var n = 2
            while FileManager.default.fileExists(atPath: url.path) {
                let u = URL(fileURLWithPath: base)
                let ext = u.pathExtension
                let stem = u.deletingPathExtension().lastPathComponent
                url = folder.appendingPathComponent(ext.isEmpty ? "\(stem) \(n)" : "\(stem) \(n).\(ext)")
                n += 1
            }
            do { try Data(data).write(to: url) } catch {
                errors.append("\(e.fileName): \(error.localizedDescription)")
            }
        }
        return errors
    }
}

/// TRS-80 text uses CR line ends and may end in a ^Z or NUL padding.
enum TextConversion {
    static func toMac(_ d: [UInt8]) -> [UInt8] {
        var d = d
        if let end = d.firstIndex(where: { $0 == 0x1A }) { d = Array(d[..<end]) }
        while d.last == 0 { d.removeLast() }
        return d.map { $0 == 0x0D ? 0x0A : $0 }
    }

    static func toTRS(_ d: [UInt8]) -> [UInt8] {
        var out: [UInt8] = []
        var i = 0
        while i < d.count {
            if d[i] == 0x0D, i + 1 < d.count, d[i + 1] == 0x0A { i += 1 }   // CRLF
            out.append(d[i] == 0x0A ? 0x0D : d[i])
            i += 1
        }
        return out
    }

    /// True when the data looks like text (for the preview)
    static func isText(_ d: [UInt8]) -> Bool {
        let sample = d.prefix(2048)
        guard !sample.isEmpty else { return false }
        let printable = sample.filter { (0x20..<0x7F).contains($0) || [0x0D, 0x0A, 0x09, 0x1A].contains($0) }
        return printable.count * 100 / sample.count > 95
    }
}
