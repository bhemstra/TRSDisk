import CFuseT
import DiskKit
import Foundation

// dmkfs - mounts an LS-DOS 6 / LDOS disk image (DMK or JV3) as a volume,
// through FUSE-T.
//
//   dmkfs [-r] [-f] [-d] IMAGE MOUNTPOINT
//
//   -r  read only (write protected DMK images are always mounted read only)
//   -f  stay in the foreground
//   -d  FUSE debug output (implies -f)
//
// Files appear as NAME.EXT in the root of the volume; names are matched
// without regard to case. A file is written to the image when it is
// closed. System files (BOOT/SYS, DIR/SYS, SYS0-SYS13, ...) are read only.
//
// A new file goes on the disk once it has data: the Finder creates the
// file before it finds out that it does not fit, and leaves it behind. When
// a write does not fit, a file created while mounted disappears again and
// an existing one gets back what it had, so no half file stays on the disk.
//
// Names starting with a dot (.DS_Store, ._ AppleDouble files) are kept in
// memory only, so the Finder can work with the volume; they are gone after
// unmounting, as are new files that never got any data.

func fail(_ msg: String) -> Never {
    FileHandle.standardError.write(Data(("dmkfs: " + msg + "\n").utf8))
    exit(1)
}

// MARK: state

struct OpenFile {
    var data: [UInt8]
    var dirty = false
    var refs = 0
    var onDisk = true           // false: created, no data written yet
    var created = false         // created while mounted
    var original: [UInt8]?      // contents when first opened
}

var volume: LSDOSVolume!
var entries: [DirectoryEntry] = []
var imageURL: URL!
var imageDate = Date()
var readOnly = false
var openFiles: [String: OpenFile] = [:]     // by host name (NAME.EXT)
var shadow: [String: [UInt8]] = [:]         // dot files, in memory only
// New files given up because they did not fit: until they are closed they
// answer "disk full" (not "no such file") to the program still writing.
var failed: Set<String> = []
// When files were changed while mounted: LS-DOS dates only go down to the
// minute, too coarse for the NFS client to notice a change.
var changed: [String: Date] = [:]
let lock = NSLock()

func setVolume(_ v: LSDOSVolume) {
    volume = v
    entries = v.entries
}

func entry(_ key: String) -> DirectoryEntry? {
    entries.first { $0.hostName == key }
}

/// New files that are not on the disk yet
var pending: [String] {
    openFiles.filter { !$0.value.onDisk }.keys.sorted()
}

enum Node {
    case root
    case disk(DirectoryEntry)
    case new(String)            // created, not on the disk yet
    case failed(String)         // did not fit, not listed
    case dot(String)
    case missing(String)
}

func node(_ path: UnsafePointer<CChar>?) -> Node {
    guard let path else { return .missing("") }
    let p = String(cString: path)
    if p == "/" { return .root }
    let name = String(p.drop { $0 == "/" })
    if name.hasPrefix(".") {
        let n = name.lowercased()
        return shadow.keys.first { $0.lowercased() == n }.map { .dot($0) } ?? .missing(name)
    }
    let key = name.uppercased()
    if let e = entry(key) { return .disk(e) }
    if let f = openFiles[key], !f.onDisk { return .new(key) }
    if failed.contains(key) { return .failed(key) }
    return .missing(name)
}

/// NAME.EXT for a valid LS-DOS name given as it will be looked up later
func hostName(_ name: String) -> String? {
    guard let n11 = try? LSDOSVolume.encodeName(name) else { return nil }
    func part(_ r: Range<Int>) -> String {
        String(decoding: n11[r], as: UTF8.self).trimmingCharacters(in: .whitespaces)
    }
    let key = part(8..<11).isEmpty ? part(0..<8) : part(0..<8) + "." + part(8..<11)
    return key == name.uppercased() ? key : nil
}

func code(for error: Error) -> Int32 {
    switch error {
    case LSDOSError.diskFull, LSDOSError.directoryFull: -ENOSPC
    case LSDOSError.invalidName: -EINVAL
    case LSDOSError.fileExists: -EEXIST
    case LSDOSError.notFound: -ENOENT
    default: -EIO
    }
}

/// 0 when the file may be changed, else the error to return
func writable(_ e: DirectoryEntry) -> Int32 {
    if readOnly { return -EROFS }
    if e.isSystem { return -EPERM }
    return 0
}

/// Runs a change to the volume and writes the image; on failure the
/// volume stays as it was.
func change(_ body: (inout LSDOSVolume) throws -> Void) -> Int32 {
    if readOnly { return -EROFS }
    var v: LSDOSVolume = volume
    do {
        try body(&v)
        try v.image.data.write(to: imageURL, options: .atomic)
    } catch {
        return code(for: error)
    }
    let before = Dictionary(entries.map { ($0.dec, $0.raw) }, uniquingKeysWith: { a, _ in a })
    setVolume(v)
    let now = Date()
    for e in entries where before[e.dec] != e.raw { changed[e.hostName] = now }
    imageDate = now
    return 0
}

/// The buffer of a disk file, read when the file is first used
func load(_ e: DirectoryEntry) {
    if openFiles[e.hostName] == nil {
        let data = volume.read(e)
        openFiles[e.hostName] = OpenFile(data: data, original: data)
    }
}

/// Starts overwriting a file: what is on the disk now is what a write that
/// does not fit returns to (FUSE-T may not have released the last writer).
func overwrite(_ key: String) {
    openFiles[key]!.data = []
    openFiles[key]!.dirty = true
    if let e = entry(key) {
        openFiles[key]!.original = volume.read(e)
        openFiles[key]!.created = false
    }
}

/// After a write that does not fit: a file created while mounted
/// disappears, an existing one gets back the contents it had when it was
/// first opened.
func abandon(_ key: String) {
    guard let f = openFiles.removeValue(forKey: key), f.onDisk, let e = entry(key) else { return }
    if f.created {
        _ = change { try $0.remove(e) }
    } else if let o = f.original, volume.read(e) != o {
        _ = change { try $0.replaceFile(e, data: o) }
    }
}

/// Writes the buffer of an open file to the disk when it has changed.
func commit(_ key: String) -> Int32 {
    guard let f = openFiles[key], f.dirty else { return 0 }
    let r: Int32
    if !f.onDisk {
        if f.data.isEmpty { return 0 }
        r = change { try $0.addFile(named: key, data: f.data) }
        if r == 0 { openFiles[key]?.onDisk = true }
    } else {
        guard let e = entry(key) else { return -ENOENT }
        r = change { try $0.replaceFile(e, data: f.data) }
    }
    if r == 0 {
        openFiles[key]?.dirty = false
        changed[key] = Date()
    } else if r == -ENOSPC {
        if f.created { failed.insert(key) }
        abandon(key)
    }
    return r
}

/// Whether a file of this size fits, in place of the given one
func fits(_ size: Int, replacing e: DirectoryEntry?) -> Bool {
    let g = volume.geometry
    let needed = ((size + 255) / 256 + g.sectorsPerGranule - 1) / g.sectorsPerGranule
    return needed <= volume.freeGranules + (e?.granules ?? 0)
}

/// ENOSPC, after giving up the file, when `size` bytes do not fit
func reserve(_ key: String, _ size: Int) -> Int32 {
    if fits(size, replacing: entry(key)) { return 0 }
    if openFiles[key]?.created ?? false { failed.insert(key) }
    abandon(key)
    openFiles[key] = nil
    return -ENOSPC
}

func resize(_ data: inout [UInt8], _ size: Int) {
    if size < data.count { data.removeLast(data.count - size) }
    else { data += [UInt8](repeating: 0, count: size - data.count) }
}

/// The open file behind a path, read from the disk if needed; nil with the
/// error to return otherwise
func file(_ n: Node, forWriting: Bool) -> (String?, Int32) {
    switch n {
    case .disk(let e):
        if forWriting {
            let w = writable(e)
            if w != 0 { return (nil, w) }
        }
        load(e)
        return (e.hostName, 0)
    case .new(let key): return (key, 0)
    case .failed: return (nil, -ENOSPC)
    case .root: return (nil, -EISDIR)
    case .dot, .missing: return (nil, -ENOENT)
    }
}

// MARK: operations

var ops = fuse_operations()

ops.getattr = { path, st in
    lock.lock(); defer { lock.unlock() }
    guard let st else { return -EINVAL }
    st.pointee = stat()
    st.pointee.st_uid = getuid()
    st.pointee.st_gid = getgid()
    st.pointee.st_nlink = 1
    var mtime = imageDate
    switch node(path) {
    case .root:
        st.pointee.st_mode = S_IFDIR | (readOnly ? 0o555 : 0o755)
        st.pointee.st_nlink = 2
    case .dot(let n):
        st.pointee.st_mode = S_IFREG | 0o644
        st.pointee.st_size = off_t(shadow[n]!.count)
    case .disk(let e):
        st.pointee.st_mode = S_IFREG | (writable(e) == 0 ? 0o644 : 0o444)
        st.pointee.st_size = off_t(openFiles[e.hostName]?.data.count ?? e.size)
        st.pointee.st_blocks = blkcnt_t(e.granules * volume.geometry.bytesPerGranule / 512)
        mtime = changed[e.hostName] ?? e.date?.date ?? imageDate
    case .new(let key):
        st.pointee.st_mode = S_IFREG | 0o644
        st.pointee.st_size = off_t(openFiles[key]!.data.count)
        mtime = changed[key] ?? imageDate
    case .failed:
        st.pointee.st_mode = S_IFREG | 0o644
    case .missing:
        return -ENOENT
    }
    st.pointee.st_blksize = blksize_t(volume.geometry.bytesPerGranule)
    let secs = mtime.timeIntervalSince1970
    let t = timespec(tv_sec: Int(secs), tv_nsec: Int((secs - secs.rounded(.down)) * 1e9))
    st.pointee.st_mtimespec = t
    st.pointee.st_ctimespec = t
    st.pointee.st_atimespec = t
    st.pointee.st_birthtimespec = t
    return 0
}

ops.readdir = { path, buf, filler, _, _ in
    lock.lock(); defer { lock.unlock() }
    guard case .root = node(path), let filler else { return -ENOTDIR }
    for n in [".", ".."] + entries.map(\.hostName) + pending + shadow.keys.sorted() {
        _ = filler(buf, n, nil, 0)
    }
    return 0
}

ops.open = { path, fi in
    lock.lock(); defer { lock.unlock() }
    guard let fi else { return -EINVAL }
    let n = node(path)
    switch n {
    case .dot, .failed: return 0
    default: break
    }
    let flags = fi.pointee.flags
    let (key, r) = file(n, forWriting: flags & O_ACCMODE != O_RDONLY)
    guard let key else { return r == -EPERM ? -EACCES : r }
    openFiles[key]!.refs += 1
    if flags & O_TRUNC != 0 { overwrite(key) }
    return 0
}

ops.create = { path, _, _ in
    lock.lock(); defer { lock.unlock() }
    switch node(path) {
    case .missing(let n) where n.hasPrefix("."):
        shadow[n] = []
        return 0
    case .dot(let n):
        shadow[n] = []
        return 0
    case .failed(let key):
        failed.remove(key)
        if volume.freeEntries <= pending.count { return -ENOSPC }
        openFiles[key] = OpenFile(data: [], dirty: true, refs: 1, onDisk: false, created: true)
        return 0
    case .missing(let n):
        if readOnly { return -EROFS }
        guard let key = hostName(n) else { return -EINVAL }
        if volume.freeEntries <= pending.count { return -ENOSPC }
        openFiles[key] = OpenFile(data: [], dirty: true, refs: 1, onDisk: false, created: true)
        return 0
    case let n:
        let (key, r) = file(n, forWriting: true)
        guard let key else { return r }
        openFiles[key]!.refs += 1
        overwrite(key)
        return 0
    }
}

ops.read = { path, buf, size, off, _ in
    lock.lock(); defer { lock.unlock() }
    let data: [UInt8]
    switch node(path) {
    case .dot(let n): data = shadow[n]!
    case .disk(let e): data = openFiles[e.hostName]?.data ?? volume.read(e)
    case .new(let key): data = openFiles[key]!.data
    case .failed: return 0
    case .root: return -EISDIR
    case .missing: return -ENOENT
    }
    guard let buf, off < data.count else { return 0 }
    let n = min(size, data.count - Int(off))
    data.withUnsafeBytes { src in
        UnsafeMutableRawPointer(buf).copyMemory(from: src.baseAddress! + Int(off), byteCount: n)
    }
    return Int32(n)
}

ops.write = { path, buf, size, off, _ in
    lock.lock(); defer { lock.unlock() }
    guard let buf else { return -EINVAL }
    let bytes = UnsafeRawBufferPointer(start: buf, count: size)
    let end = Int(off) + size
    func put(_ data: inout [UInt8]) {
        if data.count < end { resize(&data, end) }
        data.replaceSubrange(Int(off)..<end, with: bytes)
    }
    let n = node(path)
    if case .dot(let name) = n {
        put(&shadow[name]!)
        return Int32(size)
    }
    let (key, r) = file(n, forWriting: true)
    guard let key else { return r }
    if end > openFiles[key]!.data.count {
        let s = reserve(key, end)
        if s != 0 { return s }
    }
    put(&openFiles[key]!.data)
    openFiles[key]!.dirty = true
    return Int32(size)
}

func truncateFile(_ path: UnsafePointer<CChar>?, _ size: off_t) -> Int32 {
    lock.lock(); defer { lock.unlock() }
    let n = node(path)
    if case .dot(let name) = n {
        resize(&shadow[name]!, Int(size))
        return 0
    }
    if case .failed = n { return size == 0 ? 0 : -ENOSPC }
    let (key, r) = file(n, forWriting: true)
    guard let key else { return r }
    // a file that is not open was only read for this
    defer { if openFiles[key]?.refs == 0, openFiles[key]?.onDisk == true { openFiles[key] = nil } }
    if openFiles[key]!.data.count == Int(size) { return 0 }
    let s = reserve(key, Int(size))
    if s != 0 { return s }
    // FUSE-T (NFS) may release a file long after its last use, so a size
    // change is written right away
    resize(&openFiles[key]!.data, Int(size))
    openFiles[key]!.dirty = true
    return commit(key)
}

ops.truncate = { path, size in truncateFile(path, size) }
ops.ftruncate = { path, size, _ in truncateFile(path, size) }

/// The key of an open (or new) file, for flush, fsync and release
func openKey(_ path: UnsafePointer<CChar>?) -> String? {
    switch node(path) {
    case .disk(let e): e.hostName
    case .new(let key): key
    default: nil
    }
}

ops.flush = { path, _ in
    lock.lock(); defer { lock.unlock() }
    return openKey(path).map(commit) ?? 0
}

ops.fsync = { path, _, _ in
    lock.lock(); defer { lock.unlock() }
    return openKey(path).map(commit) ?? 0
}

ops.release = { path, _ in
    lock.lock(); defer { lock.unlock() }
    if case .failed(let key) = node(path) { failed.remove(key) }
    guard let key = openKey(path), openFiles[key] != nil else { return 0 }
    let r = commit(key)
    guard var f = openFiles[key] else { return r }
    f.refs -= 1
    // a new file without data stays in memory
    openFiles[key] = f.refs <= 0 && f.onDisk ? nil : f
    return r
}

ops.unlink = { path in
    lock.lock(); defer { lock.unlock() }
    switch node(path) {
    case .dot(let n):
        shadow[n] = nil
        return 0
    case .new(let key):
        openFiles[key] = nil
        return 0
    case .failed(let key):
        failed.remove(key)
        return 0
    case .disk(let e):
        let w = writable(e)
        if w != 0 { return w }
        let r = change { try $0.remove(e) }
        if r == 0 { openFiles[e.hostName] = nil }
        return r
    case .root: return -EPERM
    case .missing: return -ENOENT
    }
}

ops.rename = { from, to in
    lock.lock(); defer { lock.unlock() }
    let source = node(from), target = node(to)
    let toName = String(String(cString: to!).drop { $0 == "/" })
    // the disk file being replaced, if any
    var old: DirectoryEntry?
    switch target {
    case .root: return -EINVAL
    case .disk(let t):
        if case .disk(let s) = source, s.dec == t.dec {} else {
            let w = writable(t)
            if w != 0 { return w }
            old = t
        }
    default: break
    }
    if !toName.hasPrefix("."), hostName(toName) == nil { return -EINVAL }
    // a new or dot file being replaced
    func dropTarget() {
        switch target {
        case .dot(let t): shadow[t] = nil
        case .new(let t): openFiles[t] = nil
        case .failed(let t): failed.remove(t)
        default: break
        }
    }

    switch source {
    case .root, .missing, .failed:
        return -ENOENT
    case .dot(let n):
        let data = shadow[n]!
        if toName.hasPrefix(".") {
            shadow[n] = nil
            dropTarget()
            shadow[toName] = data
            return 0
        }
        let r = change { v in
            if let old { try v.remove(old) }
            try v.addFile(named: toName, data: data)
        }
        if r == 0 {
            shadow[n] = nil
            dropTarget()
            if let old { openFiles[old.hostName] = nil }
        }
        return r
    case .new(let key):
        let f = openFiles.removeValue(forKey: key)!
        if toName.hasPrefix(".") {
            dropTarget()
            shadow[toName] = f.data
            return 0
        }
        if let old {
            let r = change { try $0.remove(old) }
            if r != 0 { openFiles[key] = f; return r }
            openFiles[old.hostName] = nil
        }
        dropTarget()
        openFiles[hostName(toName)!] = f
        return 0
    case .disk(let e):
        let w = writable(e)
        if w != 0 { return w }
        if toName.hasPrefix(".") {
            let data = openFiles[e.hostName]?.data ?? volume.read(e)
            let r = change { try $0.remove(e) }
            if r == 0 {
                dropTarget()
                shadow[toName] = data
                openFiles[e.hostName] = nil
            }
            return r
        }
        let r = change { v in
            if let old { try v.remove(old) }
            try v.rename(e, to: toName)
        }
        if r == 0, let renamed = entries.first(where: { $0.dec == e.dec }) {
            dropTarget()
            if let old { openFiles[old.hostName] = nil }
            if let f = openFiles.removeValue(forKey: e.hostName) { openFiles[renamed.hostName] = f }
        }
        return r
    }
}

ops.mkdir = { _, _ in -EPERM }
ops.rmdir = { _ in -ENOTDIR }

ops.statfs = { _, st in
    lock.lock(); defer { lock.unlock() }
    guard let st else { return -EINVAL }
    let g = volume.geometry
    st.pointee = statvfs()
    st.pointee.f_bsize = UInt(g.bytesPerGranule)
    st.pointee.f_frsize = UInt(g.bytesPerGranule)
    st.pointee.f_blocks = fsblkcnt_t(g.totalGranules)
    st.pointee.f_bfree = fsblkcnt_t(volume.freeGranules)
    st.pointee.f_bavail = fsblkcnt_t(readOnly ? 0 : volume.freeGranules)
    st.pointee.f_files = fsfilcnt_t(volume.entrySectors * 8)
    st.pointee.f_ffree = fsfilcnt_t(max(0, volume.freeEntries - pending.count))
    st.pointee.f_favail = st.pointee.f_ffree
    st.pointee.f_namemax = 12
    return 0
}

// Permissions, owners, times and flags are not kept on an LS-DOS disk. The
// Finder sets the creation time and flags of a copy; ENOSYS makes it give up.
ops.chmod = { _, _ in 0 }
ops.chown = { _, _, _ in 0 }
ops.utimens = { _, _ in 0 }
ops.chflags = { _, _ in 0 }
ops.setcrtime = { _, _ in 0 }
ops.setbkuptime = { _, _ in 0 }
ops.setchgtime = { _, _ in 0 }

// Preallocation: only says whether the file would fit
ops.fallocate = { path, _, off, len, _ in
    lock.lock(); defer { lock.unlock() }
    if case .failed = node(path) { return -ENOSPC }
    guard let key = openKey(path) else { return 0 }
    return reserve(key, Int(off + len))
}

// No extended attributes: the Finder falls back to ._ files (kept in memory)
ops.getxattr = { _, _, _, _, _ in -ENOATTR }
ops.listxattr = { _, _, _ in 0 }
ops.setxattr = { _, _, _, _, _, _ in -ENOTSUP }
ops.removexattr = { _, _ in -ENOATTR }

ops.destroy = { _ in
    lock.lock(); defer { lock.unlock() }
    for key in Array(openFiles.keys) { _ = commit(key) }
}

// MARK: main

var forceReadOnly = false, foreground = false, debug = false
var positional: [String] = []
for a in CommandLine.arguments.dropFirst() {
    switch a {
    case "-r": forceReadOnly = true
    case "-f": foreground = true
    case "-d": debug = true
    case let s where s.hasPrefix("-"): fail("unknown option \(s)")
    default: positional.append(a)
    }
}
guard positional.count == 2 else {
    fail("usage: dmkfs [-r] [-f] [-d] IMAGE MOUNTPOINT")
}
imageURL = URL(fileURLWithPath: positional[0]).standardizedFileURL
let mountPoint = URL(fileURLWithPath: positional[1]).standardizedFileURL.path

do {
    setVolume(try LSDOSVolume(image: DiskImage(data: Data(contentsOf: imageURL))))
} catch {
    fail("\(positional[0]): \(error.localizedDescription)")
}
if let d = try? FileManager.default.attributesOfItem(atPath: imageURL.path)[.modificationDate] as? Date {
    imageDate = d
}
readOnly = forceReadOnly || volume.isReadOnly || !FileManager.default.isWritableFile(atPath: imageURL.path)
if case .dmk(let d) = volume.image, d.isWriteProtected {
    if !forceReadOnly { print("dmkfs: \(positional[0]) is write protected, mounting read only") }
    readOnly = true
}

do {
    try FileManager.default.createDirectory(atPath: mountPoint, withIntermediateDirectories: true)
} catch {
    fail("cannot create \(mountPoint): \(error.localizedDescription)")
}

func isMounted(_ path: String) -> Bool {
    var s = statfs()
    guard statfs(path, &s) == 0 else { return false }
    let from = withUnsafeBytes(of: &s.f_mntfromname) {
        String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self)
    }
    return from.hasPrefix("fuse-t:")
}

// fuse_main's own daemonizing forks after FUSE-T has started its threads,
// and the mount never comes up. Instead, run again in the foreground in a
// new session and wait until the volume is there.
if !foreground && !debug {
    let exe = Bundle.main.executablePath ?? CommandLine.arguments[0]
    let args = [exe, "-f"] + (forceReadOnly ? ["-r"] : []) + [imageURL.path, mountPoint]
    var attr = posix_spawnattr_t(nil as OpaquePointer?)
    posix_spawnattr_init(&attr)
    posix_spawnattr_setflags(&attr, Int16(POSIX_SPAWN_SETSID))
    var actions = posix_spawn_file_actions_t(nil as OpaquePointer?)
    posix_spawn_file_actions_init(&actions)
    posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0)
    posix_spawn_file_actions_addopen(&actions, 1, "/dev/null", O_WRONLY, 0)
    posix_spawn_file_actions_addopen(&actions, 2, "/dev/null", O_WRONLY, 0)
    var cargs = args.map { strdup($0) } + [nil]
    var pid = pid_t()
    let r = posix_spawn(&pid, exe, &actions, &attr, &cargs, environ)
    if r != 0 { fail("cannot start \(exe): \(String(cString: strerror(r)))") }
    for _ in 0..<100 {
        if isMounted(mountPoint) { exit(0) }
        var status: Int32 = 0
        if waitpid(pid, &status, WNOHANG) == pid { break }
        usleep(100_000)
    }
    fail("mounting failed; run with -f to see why")
}

var volname = volume.diskName.filter { $0 != "," }
if volname.isEmpty { volname = imageURL.deletingPathExtension().lastPathComponent }
var fuseArgs = [CommandLine.arguments[0], mountPoint, "-f", "-s", "-o", "volname=\(volname),nonamedattr,noattrcache"]
if readOnly { fuseArgs += ["-o", "rdonly"] }
if debug { fuseArgs.append("-d") }

var argv = fuseArgs.map { strdup($0) } + [nil]
exit(dmkfs_fuse_main(Int32(fuseArgs.count), &argv, &ops))
