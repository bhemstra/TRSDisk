import AppKit
import DiskKit
import SwiftUI

extension MNFSEntry {
    var sortSize: Int { isDirectory ? -1 : size }
    var sortDate: Double { modified?.timeIntervalSince1970 ?? 0 }

    static let dateFormat: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "dd-MMM-yyyy HH:mm"
        return f
    }()

    var dateText: String { modified.map { Self.dateFormat.string(from: $0) } ?? "" }
}

/// The files of an MNFS volume, folder by folder. Read-only for now.
struct MNFSFilesView: View {
    @ObservedObject var document: DiskDocument
    /// The folders opened, from the root down
    @State private var path: [MNFSEntry] = []
    @State private var selection = Set<Int>()
    @State private var sortOrder: [KeyPathComparator<MNFSEntry>] = []
    @State private var search = ""
    @State private var showInspector = false
    @AppStorage("showSystemFiles") private var showSystem = true
    @State private var message: String?

    var folder: Int { path.last?.inode ?? MNFSVolume.rootInode }

    var listing: Result<[MNFSEntry], Error> {
        guard let v = document.mnfs else { return .success([]) }
        return Result { try v.entries(in: folder) }
    }

    func visible(_ all: [MNFSEntry]) -> [MNFSEntry] {
        let list = all
            .filter { showSystem || !($0.isSystem || $0.isHidden) }
            .filter { search.isEmpty || $0.name.localizedCaseInsensitiveContains(search)
                || $0.alias.localizedCaseInsensitiveContains(search) }
        return sortOrder.isEmpty ? list : list.sorted(using: sortOrder)
    }

    var body: some View {
        VStack(spacing: 0) {
            breadcrumbs
            Divider()
            switch listing {
            case .success(let all):
                table(visible(all))
            case .failure(let error):
                ContentUnavailableView("Can't read this folder", systemImage: "exclamationmark.triangle",
                                       description: Text(error.localizedDescription))
            }
        }
        .navigationTitle(path.last?.name ?? (document.mnfs?.label ?? "Files"))
        .searchable(text: $search, placement: .toolbar, prompt: "Filter")
        .toolbar { toolbar }
        .inspector(isPresented: $showInspector) {
            MNFSInspector(document: document, entry: selectedEntries.count == 1 ? selectedEntries[0] : nil)
                .inspectorColumnWidth(min: 260, ideal: 300)
        }
        .alert(appName, isPresented: .constant(message != nil)) {
            Button("OK") { message = nil }
        } message: {
            Text(message ?? "")
        }
        .onChange(of: document.version) { selection = [] }
    }

    var selectedEntries: [MNFSEntry] {
        (try? listing.get())?.filter { selection.contains($0.inode) } ?? []
    }

    /// "MYDOS80 › My Long Folder › …", each part a button back to it
    var breadcrumbs: some View {
        HStack(spacing: 4) {
            Button {
                path = []
                selection = []
            } label: {
                Label(document.mnfs?.label.isEmpty == false ? document.mnfs!.label : "Root", systemImage: "externaldrive")
            }
            .buttonStyle(.borderless)
            ForEach(Array(path.enumerated()), id: \.element.inode) { i, e in
                Image(systemName: "chevron.right").foregroundStyle(.tertiary).font(.caption)
                Button {
                    path = Array(path.prefix(i + 1))
                    selection = []
                } label: {
                    Label(e.name, systemImage: "folder")
                }
                .buttonStyle(.borderless)
            }
            Spacer()
            Text("Read-only").font(.caption).foregroundStyle(.secondary)
                .help("TRSDisk80 reads MNFS volumes; writing comes later.")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
    }

    func table(_ entries: [MNFSEntry]) -> some View {
        Table(of: MNFSEntry.self, selection: $selection, sortOrder: $sortOrder) {
            TableColumn("Name", value: \.name) { e in
                Label {
                    Text(e.name).foregroundStyle(e.isHidden ? .secondary : .primary)
                } icon: {
                    Image(systemName: e.isDirectory ? "folder" : e.isSystem ? "gearshape" : "doc")
                }
            }
            .width(min: 160, ideal: 260)
            TableColumn("Alias", value: \.alias) { e in
                Text(e.alias).foregroundStyle(e.hasLongName ? .primary : .secondary).font(.body.monospaced())
            }
            .width(min: 80, ideal: 110)
            TableColumn("Size", value: \.sortSize) { e in
                Text(e.isDirectory ? "—" : e.size.formatted()).monospacedDigit()
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
            .width(80)
            TableColumn("Modified", value: \.sortDate) { e in Text(e.dateText).monospacedDigit() }
                .width(min: 100, ideal: 140)
            TableColumn("Attr", value: \.attributeString) { e in
                Text(e.attributeString).help("R = read-only, S = system, H = hidden, A = archive, X = executable")
            }
            .width(45)
        } rows: {
            ForEach(entries) { e in
                TableRow(e).itemProvider {
                    // dragging to the Finder copies the file (or the folder) out
                    document.temporaryCopy(of: e).flatMap { NSItemProvider(contentsOf: $0) } ?? NSItemProvider()
                }
            }
        }
        .contextMenu(forSelectionType: Int.self) { ids in
            let list = entries.filter { ids.contains($0.inode) }
            if list.count == 1, list[0].isDirectory {
                Button("Open") { open(list[0]) }
                Divider()
            }
            if !list.isEmpty {
                Button("Export…") { exportFiles(list, asText: false) }
                Button("Export as Text (CR → LF)…") { exportFiles(list, asText: true) }
                if list.count == 1 {
                    Divider()
                    Button("Info") { selection = ids; showInspector = true }
                }
            }
        } primaryAction: { ids in
            let list = entries.filter { ids.contains($0.inode) }
            if list.count == 1, list[0].isDirectory {
                open(list[0])
            } else {
                selection = ids
                showInspector = true
            }
        }
    }

    func open(_ e: MNFSEntry) {
        path.append(e)
        selection = []
    }

    @ToolbarContentBuilder
    var toolbar: some ToolbarContent {
        ToolbarItemGroup {
            Button {
                _ = path.popLast()
                selection = []
            } label: {
                Label("Enclosing Folder", systemImage: "chevron.up")
            }
            .help("Go to the enclosing folder")
            .keyboardShortcut(.upArrow, modifiers: .command)
            .disabled(path.isEmpty)
            Button { exportFiles(selectedEntries, asText: false) } label: {
                Label("Export", systemImage: "square.and.arrow.up")
            }
            .help("Copy the selected files and folders to the Mac (or drag them to the Finder)")
            .disabled(selectedEntries.isEmpty)
            Toggle(isOn: $showSystem) { Label("System Files", systemImage: "gearshape") }
                .help("Show system and hidden files")
            Button { showInspector.toggle() } label: { Label("Info", systemImage: "sidebar.right") }
                .help("Show file details")
        }
    }

    func exportFiles(_ list: [MNFSEntry], asText: Bool) {
        guard !list.isEmpty else { return }
        if list.count == 1, !list[0].isDirectory {
            let panel = NSSavePanel()
            panel.nameFieldStringValue = asText ? list[0].hostName + ".txt" : list[0].hostName
            guard panel.runModal() == .OK, let url = panel.url else { return }
            do {
                var data = try document.contents(of: list[0])
                if asText { data = TextConversion.toMac(data) }
                try Data(data).write(to: url)
            } catch { message = error.localizedDescription }
        } else {
            let panel = NSOpenPanel()
            panel.canChooseDirectories = true
            panel.canChooseFiles = false
            panel.canCreateDirectories = true
            panel.prompt = "Export"
            panel.message = list.count == 1 ? "Choose a folder for \(list[0].name)"
                                            : "Choose a folder for \(list.count) items"
            guard panel.runModal() == .OK, let url = panel.url else { return }
            let errors = document.export(list, to: url, asText: asText)
            if !errors.isEmpty { message = errors.joined(separator: "\n") }
        }
    }
}

/// Details of one MNFS file or folder, and a preview.
struct MNFSInspector: View {
    @ObservedObject var document: DiskDocument
    let entry: MNFSEntry?

    static let longDate: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .medium
        f.timeStyle = .medium
        return f
    }()

    var body: some View {
        if let e = entry, let v = document.mnfs {
            Form {
                Section(e.name) {
                    LabeledContent("Kind", value: e.isDirectory ? "Folder" : "File")
                    LabeledContent("Alias (8.3)", value: e.alias)
                    if !e.isDirectory { LabeledContent("Size", value: "\(e.size.formatted()) bytes") }
                    LabeledContent("Modified", value: e.modified.map { Self.longDate.string(from: $0) } ?? "–")
                    LabeledContent("Created", value: e.created.map { Self.longDate.string(from: $0) } ?? "–")
                    LabeledContent("Attributes", value: e.attributeString.isEmpty ? "–" : e.attributeString)
                    LabeledContent("Inode", value: "\(e.inode)")
                    LabeledContent("Extents") {
                        Text((e.extents.map { "cluster \($0.cluster)+\($0.count) (block \(v.lsn(ofCluster: $0.cluster)))" }
                              + (e.overflow.map { ["overflow chain at \($0)"] } ?? [])).joined(separator: "\n"))
                            .font(.caption.monospaced())
                            .multilineTextAlignment(.trailing)
                    }
                }
                if !e.isDirectory {
                    Section("Preview") {
                        switch Result(catching: { try document.contents(of: e) }) {
                        case .success(let data): PreviewText(data: data)
                        case .failure(let error): Text(error.localizedDescription).foregroundStyle(.orange)
                        }
                    }
                }
            }
            .formStyle(.grouped)
        } else {
            ContentUnavailableView("No Selection", systemImage: "doc",
                                   description: Text("Select one file or folder to see its details."))
        }
    }
}

/// Disk Info for an MNFS volume
struct MNFSInfoSection: View {
    let volume: MNFSVolume
    @State private var problems: [String]?

    var body: some View {
        Section("MNFS file system (MyDOS/80)") {
            LabeledContent("Label", value: volume.label.isEmpty ? "–" : volume.label)
            LabeledContent("Volume ID", value: volume.volumeID.map { String(format: "%02X", $0) }.joined())
            LabeledContent("Format", value: "MNFS version \(volume.version) (draft revision 2)")
            LabeledContent("Blocks", value: "\(volume.blocks.formatted()) of 256 bytes"
                           + (volume.location.firstBlock > 0 ? ", from block \(volume.location.firstBlock) of the disk" : ""))
            LabeledContent("Clusters", value: "\(volume.clusterCount.formatted()) of \(1 << volume.clusterShift) block(s), "
                           + "data from block \(volume.firstDataBlock)")
            if let used = volume.usedClusters, let free = volume.freeBytes {
                LabeledContent("Free", value: "\(free.formatted()) bytes (\((volume.clusterCount - used).formatted()) clusters)")
            }
            LabeledContent("Bootable", value: volume.isBootable
                           ? "Yes: MYDOS.SYS at block \(volume.bootPointer.block), \(volume.bootPointer.count) blocks" : "No")
            if volume.usesBackupSuperblock {
                Label("The superblock can't be read; its backup in the last block is used.", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
            }
            Text("TRSDisk80 reads MNFS volumes. MNFS is still a draft format; writing will come once its specification is final.")
                .font(.caption).foregroundStyle(.secondary)
        }
        Section("Check") {
            Button("Check Disk") { problems = volume.check() }
            if let p = problems {
                if p.isEmpty {
                    Label("No problems found", systemImage: "checkmark.circle").foregroundStyle(.green)
                } else {
                    ForEach(p, id: \.self) { Label($0, systemImage: "exclamationmark.triangle").foregroundStyle(.orange) }
                }
            }
        }
    }
}
