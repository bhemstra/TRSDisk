import DiskKit
import SwiftUI

/// The GAT as a map: one block per cylinder, one cell per granule.
struct AllocationView: View {
    @ObservedObject var document: DiskDocument
    @Binding var selection: Set<Int>
    @Binding var pane: Pane?
    @State private var hover: (cyl: Int, gran: Int)?

    var body: some View {
        if let v = document.volume {
            let map = v.allocationMap
            let names = Dictionary(uniqueKeysWithValues: v.entries.map { ($0.dec, $0.fileName) })
            VStack(alignment: .leading, spacing: 12) {
                legend
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: CGFloat(v.geometry.granulesPerCylinder) * 13 + 30))],
                              alignment: .leading, spacing: 6) {
                        ForEach(map.indices, id: \.self) { c in
                            HStack(spacing: 2) {
                                Text("\(c)")
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(.secondary)
                                    .frame(width: 22, alignment: .trailing)
                                ForEach(map[c].indices, id: \.self) { g in
                                    cell(map[c][g])
                                        .onHover { inside in hover = inside ? (c, g) : nil }
                                        .onTapGesture {
                                            if case .file(let dec) = map[c][g] {
                                                selection = [dec]
                                                pane = .files
                                            }
                                        }
                                }
                            }
                        }
                    }
                    .padding(.vertical, 4)
                }
                Text(status(map, names))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .frame(height: 18)
            }
            .padding()
            .navigationTitle("Allocation")
        } else {
            ContentUnavailableView("No allocation map", systemImage: "square.grid.3x3",
                                   description: Text(document.volumeError ?? ""))
        }
    }

    func color(_ s: GranuleState) -> Color {
        switch s {
        case .free: Color.secondary.opacity(0.15)
        case .used: .orange
        case .directory: .purple
        case .locked: .red.opacity(0.5)
        case .file(let dec):
            selection.contains(dec) ? .accentColor
                : Color(hue: Double((dec * 37) % 100) / 100, saturation: 0.35, brightness: 0.75)
        }
    }

    func cell(_ s: GranuleState) -> some View {
        RoundedRectangle(cornerRadius: 2)
            .fill(color(s))
            .frame(width: 11, height: 14)
    }

    var legend: some View {
        HStack(spacing: 16) {
            ForEach([("Free", GranuleState.free), ("File", .file(-1)), ("Directory", .directory),
                     ("Allocated, no file", .used)], id: \.0) { item in
                HStack(spacing: 4) {
                    cell(item.1)
                    Text(item.0).font(.callout)
                }
            }
            Spacer()
            Text("Click a granule to select its file").font(.callout).foregroundStyle(.secondary)
        }
    }

    func status(_ map: [[GranuleState]], _ names: [Int: String]) -> String {
        guard let (c, g) = hover, map.indices.contains(c), map[c].indices.contains(g) else { return "" }
        let what: String
        switch map[c][g] {
        case .free: what = "free"
        case .used: what = "allocated, but no file uses it"
        case .directory: what = "directory"
        case .locked: what = "locked out"
        case .file(let dec): what = names[dec] ?? "file"
        }
        return "Cylinder \(c), granule \(g): \(what)"
    }
}

/// Raw sector viewer. On a hard disk it shows the sectors of the partition
/// as LS-DOS numbers them.
struct SectorView: View {
    @ObservedObject var document: DiskDocument
    @State private var address: SectorAddress?

    var body: some View {
        let all = document.volume?.logicalAddresses ?? document.image.addresses
        let current = address.flatMap { all.contains($0) ? $0 : nil } ?? all.first
        VStack(alignment: .leading, spacing: 10) {
            if let a = current {
                HStack(spacing: 16) {
                    Stepper("Track \(a.cylinder)", onIncrement: { move(all, a, track: +1) },
                            onDecrement: { move(all, a, track: -1) })
                    Picker("Side", selection: Binding(get: { a.head }, set: { h in
                        address = all.first { $0.cylinder == a.cylinder && $0.head == h } ?? a
                    })) {
                        ForEach(Array(Set(all.filter { $0.cylinder == a.cylinder }.map(\.head))).sorted(), id: \.self) {
                            Text("\($0)").tag($0)
                        }
                    }
                    .fixedSize()
                    Picker("Sector", selection: Binding(get: { a.sector }, set: { s in
                        address = SectorAddress(cylinder: a.cylinder, head: a.head, sector: s)
                    })) {
                        ForEach(all.filter { $0.cylinder == a.cylinder && $0.head == a.head }.map(\.sector), id: \.self) {
                            Text("\($0)").tag($0)
                        }
                    }
                    .fixedSize()
                    Button { step(all, a, -1) } label: { Image(systemName: "chevron.left") }
                        .keyboardShortcut(.leftArrow, modifiers: [])
                    Button { step(all, a, +1) } label: { Image(systemName: "chevron.right") }
                        .keyboardShortcut(.rightArrow, modifiers: [])
                    Spacer()
                    Text(role(a)).foregroundStyle(.secondary)
                }
                let data = document.volume?.readLogical(a) ?? document.image.read(a) ?? []
                ScrollView {
                    Text(HexDump.lines(data, base: 0).joined(separator: "\n"))
                        .font(.system(size: 12, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(8)
                }
                .background(.background)
                .clipShape(RoundedRectangle(cornerRadius: 6))
                Text("\(data.count) bytes, \(document.image.isDoubleDensity(a) ? "double" : "single") density"
                     + crcNote(a) + physicalNote(a))
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else {
                ContentUnavailableView("No sectors", systemImage: "number")
            }
        }
        .padding()
        .navigationTitle("Sectors")
    }

    func role(_ a: SectorAddress) -> String {
        if let m = document.mnfs { return mnfsRole(m, a) }
        guard let v = document.volume else { return "" }
        let g = v.geometry
        guard a.cylinder == g.directoryCylinder else { return a.cylinder == 0 && a.head == 0 && a.sector == g.firstSector ? "Boot sector" : "" }
        let n = a.head * g.sectorsPerTrack + a.sector - g.firstSector
        switch n {
        case 0: return "GAT (granule allocation table)"
        case 1: return "HIT (hash index table)"
        default: return "Directory sector \(n - 2)"
        }
    }

    /// What an MNFS block holds, as far as the superblock tells
    func mnfsRole(_ m: MNFSVolume, _ a: SectorAddress) -> String {
        guard let n = (0..<m.blocks).first(where: { m.address(of: $0) == a }) else { return "" }
        let pair = { (first: Int, what: String) -> String? in
            (first...first + 1).contains(n) ? "\(what), copy \(n == first ? "A" : "B")" : nil
        }
        if n == 0 { return "MNFS block 0: superblock" }
        if n == m.blocks - 1 { return "MNFS block \(n): backup superblock" }
        for p in 0..<m.bitmapPairs { if let s = pair(m.bitmapBlock + 2 * p, "bitmap") { return "MNFS block \(n): \(s)" } }
        if let s = pair(m.intentBlock, "intent block") { return "MNFS block \(n): \(s)" }
        if n < m.firstDataBlock { return "MNFS block \(n): boot area" }
        return "MNFS block \(n), cluster \((n - m.firstDataBlock) >> m.clusterShift)"
    }

    /// Where a partition's sector is on the hard disk
    func physicalNote(_ a: SectorAddress) -> String {
        guard let v = document.volume, let p = v.partition else { return "" }
        let ph = p.physical(cylinder: a.cylinder, sector: a.head * v.geometry.sectorsPerTrack + a.sector)
        return " — on the hard disk: cylinder \(ph.cylinder), head \(ph.head), sector \(ph.sector)"
    }

    func crcNote(_ a: SectorAddress) -> String {
        if case .dmk(let d) = document.image, !d.dataCRCIsValid(a) { return " — data CRC error" }
        return ""
    }

    func step(_ all: [SectorAddress], _ a: SectorAddress, _ d: Int) {
        guard let i = all.firstIndex(of: a) else { return }
        address = all[max(0, min(all.count - 1, i + d))]
    }

    func move(_ all: [SectorAddress], _ a: SectorAddress, track d: Int) {
        let target = a.cylinder + d
        address = all.first { $0.cylinder == target && $0.head == a.head && $0.sector == a.sector }
            ?? all.first { $0.cylinder == target } ?? a
    }
}

struct InfoView: View {
    @ObservedObject var document: DiskDocument
    @Environment(\.undoManager) private var undo
    @State private var name = ""
    @State private var problems: [String]?
    @State private var error: String?

    var body: some View {
        Form {
            Section("Image") {
                LabeledContent("Format", value: document.image.formatName)
                LabeledContent("Sectors", value: "\(document.image.sectorCount)")
                if case .hdv(let h) = document.image {
                    LabeledContent("Geometry", value: "\(h.cylinders) cylinders, \(h.heads) heads, 32 sectors per track"
                                   + (h.slotSize == 512 ? " of 512 bytes (Model II)" : ""))
                    LabeledContent("Partitions", value: document.mnfsVolumes.isEmpty ? "\(document.partitions.count)"
                                   : "\(document.partitions.count) LS-DOS, \(document.mnfsVolumes.count) MNFS")
                    if let p = document.partition {
                        LabeledContent("This partition", value: p.location
                                       + (p.doubleCylinders ? ", two physical cylinders per cylinder" : ""))
                    }
                }
                if case .dmk(let d) = document.image {
                    LabeledContent("Tracks in image", value: "\(d.trackCount), \(d.sides == 1 ? "single" : "double") sided")
                    LabeledContent("Track length", value: "\(d.trackLength) bytes")
                }
            }
            if let m = document.mnfs {
                MNFSInfoSection(volume: m).id(document.version)
            } else if let v = document.volume {
                let g = v.geometry
                Section(v.dos == .trsdos13 ? "TRSDOS 1.3 file system"
                        : v.dos == .newdos80 ? "NEWDOS/80 file system" : "LS-DOS file system") {
                    if let nd = v.newdos {
                        // NEWDOS/80 counts lumps, not cylinders
                        LabeledContent("Version", value: nd.version == 0x80 ? "1" : "2")
                        LabeledContent("PDRIVE") {
                            Text(nd.pdrive?.description ?? "–").font(.body.monospaced()).textSelection(.enabled)
                        }
                        Text(nd.pdrive?.fromTable == true
                             ? "From the disk's own PDRIVE table (slot 0, the drive it was last written in)."
                             : "Worked out from how the disk is laid out; the interface letter and step rate aren't on the disk.")
                            .font(.caption).foregroundStyle(.secondary)
                        LabeledContent("Lumps", value: "\(nd.lumpCount) of \(nd.granulesPerLump) granules, 5 sectors each")
                        LabeledContent("Sides", value: "\(nd.sides)")
                        LabeledContent("Density", value: g.doubleDensity ? "Double" : "Single")
                        LabeledContent("Sectors per track", value: "\(nd.sectorsPerTrack)"
                                       + (nd.firstDataCylinder == 1 ? ", cylinder 0 in the other density" : ""))
                        LabeledContent("Directory", value: "lump \(nd.dirLump), \(v.entrySectors * 8) entries")
                        if let why = v.writeRefusal {
                            Label(why, systemImage: "lock").foregroundStyle(.orange)
                        }
                    } else {
                        LabeledContent("Cylinders", value: "\(g.cylinders)")
                        LabeledContent("Sides", value: "\(g.sides)")
                        LabeledContent("Density", value: g.doubleDensity ? "Double" : "Single")
                        LabeledContent("Sectors per track", value: "\(g.sectorsPerTrack)")
                        LabeledContent("Granules", value: "\(g.granulesPerTrack) per track, \(g.sectorsPerGranule) sectors each")
                        LabeledContent("Directory", value: "cylinder \(g.directoryCylinder), \(v.entrySectors * (v.dos == .trsdos13 ? 5 : 8)) entries")
                    }
                    LabeledContent("Files", value: "\(v.entries.count)")
                    LabeledContent("Free", value: "\(v.freeBytes.formatted()) bytes (\(v.freeGranules) granules)")
                    LabeledContent("Date", value: v.diskDate)
                    HStack {
                        TextField("Disk name", text: $name)
                        Button("Rename Disk") {
                            do {
                                try document.modify("Rename Disk", undo: undo) { try $0.setDiskName(name) }
                                error = nil
                            } catch { self.error = error.localizedDescription }
                        }
                        .disabled(name.uppercased() == v.diskName)
                    }
                    if let error { Text(error).foregroundStyle(.red) }
                }
                Section("Check") {
                    Button("Check Disk") { problems = v.check() }
                    if let p = problems {
                        if p.isEmpty {
                            Label("No problems found", systemImage: "checkmark.circle").foregroundStyle(.green)
                        } else {
                            ForEach(p, id: \.self) { Label($0, systemImage: "exclamationmark.triangle").foregroundStyle(.orange) }
                        }
                    }
                }
            } else if let e = document.volumeError {
                Section("File system") { Text(e) }
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Disk Info")
        .onAppear { name = document.volume?.diskName ?? "" }
        .onChange(of: document.version) {
            problems = nil
            name = document.volume?.diskName ?? ""
        }
    }
}
