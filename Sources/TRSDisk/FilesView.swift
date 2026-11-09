import AppKit
import DiskKit
import SwiftUI
import UniformTypeIdentifiers

extension DirectoryEntry {
    var dateText: String {
        guard let d = date else { return "" }
        let months = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]
        // TRSDOS 1.3 keeps no day
        var s = d.day == 0 ? String(format: "%@-%04d", months[d.month - 1], d.year)
                           : String(format: "%02d-%@-%04d", d.day, months[d.month - 1], d.year)
        if let h = d.hour, let m = d.minute { s += String(format: " %02d:%02d", h, m) }
        return s
    }

    var sortDate: Int {
        guard let d = date else { return 0 }
        return ((d.year * 13 + d.month) * 32 + d.day) * 1440 + (d.hour ?? 0) * 60 + (d.minute ?? 0)
    }
}

struct FilesView: View {
    @ObservedObject var document: DiskDocument
    @Binding var selection: Set<Int>
    @Environment(\.undoManager) private var undo
    @AppStorage("showSystemFiles") private var showSystem = true
    @State private var sortOrder = [KeyPathComparator(\DirectoryEntry.dec)]
    @State private var search = ""
    @State private var showInspector = false
    @State private var importAsText = false
    @State private var showImporter = false
    @State private var pending: [DiskDocument.ImportItem] = []
    @State private var conflicts: [String] = []
    @State private var renaming: DirectoryEntry?
    @State private var newName = ""
    @State private var confirmDelete: [DirectoryEntry] = []
    @State private var message: String?
    @State private var dropTargeted = false

    var entries: [DirectoryEntry] {
        (document.volume?.entries ?? [])
            .filter { showSystem || !($0.isSystem || $0.isInvisible) }
            .filter { search.isEmpty || $0.fileName.localizedCaseInsensitiveContains(search) }
            .sorted(using: sortOrder)
    }

    var selected: [DirectoryEntry] { entries.filter { selection.contains($0.dec) } }
    /// TRSDOS 1.3: files can be read and exported only
    var readOnly: Bool { document.volume?.isReadOnly ?? false }

    var body: some View {
        Group {
            if let error = document.volumeError {
                ContentUnavailableView("Not an LS-DOS disk", systemImage: "externaldrive.badge.questionmark",
                                       description: Text("\(error)\nThe Sectors view still shows the raw disk."))
            } else {
                table
            }
        }
        .navigationTitle("Files")
        .searchable(text: $search, placement: .toolbar, prompt: "Filter")
        .toolbar { toolbar }
        .inspector(isPresented: $showInspector) {
            FileInspector(document: document, entry: selected.count == 1 ? selected[0] : nil)
                .inspectorColumnWidth(min: 260, ideal: 300)
        }
        .fileImporter(isPresented: $showImporter, allowedContentTypes: [.data, .text],
                      allowsMultipleSelection: true) { result in
            if case .success(let urls) = result { startImport(urls, asText: importAsText) }
        }
        .alert("Replace existing files?", isPresented: .constant(!conflicts.isEmpty)) {
            Button("Replace") { finishImport(replace: true) }
            Button("Skip") { finishImport(replace: false) }
            Button("Cancel", role: .cancel) { pending = []; conflicts = [] }
        } message: {
            Text(conflicts.joined(separator: ", ") + (conflicts.count == 1 ? " is" : " are") + " already on the disk.")
        }
        .alert("Delete \(confirmDelete.count == 1 ? confirmDelete[0].fileName : "\(confirmDelete.count) files")?",
               isPresented: .constant(!confirmDelete.isEmpty)) {
            Button("Delete", role: .destructive) {
                run { try document.remove(confirmDelete, undo: undo) }
                selection = []
                confirmDelete = []
            }
            Button("Cancel", role: .cancel) { confirmDelete = [] }
        } message: {
            Text("You can undo this with Edit > Undo.")
        }
        .alert("Rename \(renaming?.fileName ?? "")", isPresented: .constant(renaming != nil)) {
            TextField("NAME/EXT", text: $newName)
            Button("Rename") {
                if let e = renaming {
                    run { try document.modify("Rename", undo: undo) { try $0.rename(e, to: newName) } }
                }
                renaming = nil
            }
            Button("Cancel", role: .cancel) { renaming = nil }
        } message: {
            Text("1-8 letters or digits, starting with a letter, and an optional extension of up to 3.")
        }
        .alert("TRSDisk", isPresented: .constant(message != nil)) {
            Button("OK") { message = nil }
        } message: {
            Text(message ?? "")
        }
    }

    var table: some View {
        Table(of: DirectoryEntry.self, selection: $selection, sortOrder: $sortOrder) {
            TableColumn("Name", value: \.name) { e in
                Label {
                    Text(e.name).foregroundStyle(e.isInvisible ? .secondary : .primary)
                } icon: {
                    Image(systemName: e.isSystem ? "gearshape" : "doc")
                }
            }
            .width(min: 120, ideal: 150)
            TableColumn("Ext", value: \.ext).width(45)
            TableColumn("Size", value: \.size) { e in
                Text(e.size.formatted()).monospacedDigit().frame(maxWidth: .infinity, alignment: .trailing)
            }
            .width(70)
            TableColumn("Date", value: \.sortDate) { e in Text(e.dateText).monospacedDigit() }
                .width(min: 90, ideal: 140)
            TableColumn("Attr", value: \.attributeString) { e in
                Text(e.attributeString).help("S = system, I = invisible, P = partitioned data set, + = modified")
            }
            .width(40)
            TableColumn("Prot", value: \.protection) { e in Text(e.protectionName) }.width(60)
            TableColumn("Gran", value: \.granules) { e in
                Text("\(e.granules)").monospacedDigit().frame(maxWidth: .infinity, alignment: .trailing)
            }
            .width(40)
        } rows: {
            ForEach(entries) { e in
                TableRow(e).itemProvider {
                    // dragging a row to the Finder copies the file out; another
                    // TRSDisk window takes the file itself
                    let provider = document.temporaryCopy(of: e).flatMap { NSItemProvider(contentsOf: $0) }
                        ?? NSItemProvider()
                    if let data = try? JSONEncoder().encode(document.dragged(e)) {
                        provider.registerDataRepresentation(forTypeIdentifier: UTType.trsFile.identifier,
                                                            visibility: .ownProcess) { done in
                            done(data, nil)
                            return nil
                        }
                    }
                    return provider
                }
            }
        }
        .contextMenu(forSelectionType: Int.self) { ids in
            let list = entries.filter { ids.contains($0.dec) }
            if !list.isEmpty {
                Button("Export…") { exportFiles(list, asText: false) }
                Button("Export as Text (CR → LF)…") { exportFiles(list, asText: true) }
                Divider()
                if list.count == 1 {
                    Button("Rename…") { newName = list[0].fileName; renaming = list[0] }.disabled(readOnly)
                    Button("Info") { selection = ids; showInspector = true }
                }
                Button("Delete", role: .destructive) { confirmDelete = list }.disabled(readOnly)
            }
        } primaryAction: { ids in
            selection = ids
            showInspector = true
        }
        .onDeleteCommand { if !selected.isEmpty, !readOnly { confirmDelete = selected } }
        .onDrop(of: [.trsFile, .fileURL], isTargeted: $dropTargeted) { providers in
            receive(providers)
            return true
        }
        .overlay {
            if dropTargeted {
                RoundedRectangle(cornerRadius: 8).stroke(Color.accentColor, lineWidth: 3).padding(2)
            }
        }
    }

    @ToolbarContentBuilder
    var toolbar: some ToolbarContent {
        ToolbarItemGroup {
            Menu {
                Button("Add Files…") { importAsText = false; showImporter = true }
                Button("Add Text Files (LF → CR)…") { importAsText = true; showImporter = true }
            } label: {
                Label("Add", systemImage: "plus")
            } primaryAction: {
                importAsText = false
                showImporter = true
            }
            .help("Copy files from the Mac to the disk (or drag them into the list)")
            .disabled(document.volume == nil || readOnly)
            Button { exportFiles(selected, asText: false) } label: {
                Label("Export", systemImage: "square.and.arrow.up")
            }
            .help("Copy the selected files to the Mac (or drag them to the Finder)")
            .disabled(selected.isEmpty)
            Button(role: .destructive) { confirmDelete = selected } label: {
                Label("Delete", systemImage: "trash")
            }
            .help("Delete the selected files")
            .disabled(selected.isEmpty || readOnly)
            Toggle(isOn: $showSystem) { Label("System Files", systemImage: "gearshape") }
                .help("Show system and invisible files")
            Button { showInspector.toggle() } label: { Label("Info", systemImage: "sidebar.right") }
                .help("Show file details")
        }
    }

    // MARK: actions

    func run(_ body: () throws -> Void) {
        do { try body() } catch { message = error.localizedDescription }
    }

    /// A drop: files from another window, or from the Finder
    func receive(_ providers: [NSItemProvider]) {
        if readOnly { message = LSDOSError.readOnly.localizedDescription; return }
        var files: [DraggedFile] = [], urls: [URL] = []
        let lock = NSLock(), group = DispatchGroup()
        for p in providers {
            group.enter()
            if p.hasItemConformingToTypeIdentifier(UTType.trsFile.identifier) {
                p.loadDataRepresentation(forTypeIdentifier: UTType.trsFile.identifier) { data, _ in
                    if let data, let f = try? JSONDecoder().decode(DraggedFile.self, from: data) {
                        lock.withLock { files.append(f) }
                    }
                    group.leave()
                }
            } else {
                _ = p.loadObject(ofClass: URL.self) { url, _ in
                    if let url { lock.withLock { urls.append(url) } }
                    group.leave()
                }
            }
        }
        group.notify(queue: .main) {
            if !files.isEmpty || !urls.isEmpty { startImport(urls, files: files, asText: false) }
        }
    }

    func startImport(_ urls: [URL], files: [DraggedFile] = [], asText: Bool) {
        var (items, errors) = document.prepareImport(urls, asText: asText)
        items += document.prepareImport(files)
        if !errors.isEmpty { message = errors.joined(separator: "\n") }
        guard !items.isEmpty else { return }
        let existing = Set((document.volume?.entries ?? []).map(\.fileName))
        pending = items
        conflicts = items.map(\.name).filter { existing.contains($0) }
        if conflicts.isEmpty { finishImport(replace: false) }
    }

    func finishImport(replace: Bool) {
        let errors = document.add(pending, replace: replace, undo: undo)
        if !errors.isEmpty { message = errors.joined(separator: "\n") }
        let names = Set(pending.map(\.name))
        selection = Set((document.volume?.entries ?? []).filter { names.contains($0.fileName) }.map(\.dec))
        pending = []
        conflicts = []
    }

    func exportFiles(_ list: [DirectoryEntry], asText: Bool) {
        guard !list.isEmpty else { return }
        if list.count == 1 {
            let panel = NSSavePanel()
            panel.nameFieldStringValue = asText ? list[0].hostName + ".txt" : list[0].hostName
            guard panel.runModal() == .OK, let url = panel.url else { return }
            var data = document.contents(of: list[0])
            if asText { data = TextConversion.toMac(data) }
            run { try Data(data).write(to: url) }
        } else {
            let panel = NSOpenPanel()
            panel.canChooseDirectories = true
            panel.canChooseFiles = false
            panel.canCreateDirectories = true
            panel.prompt = "Export"
            panel.message = "Choose a folder for \(list.count) files"
            guard panel.runModal() == .OK, let url = panel.url else { return }
            let errors = document.export(list, to: url, asText: asText)
            if !errors.isEmpty { message = errors.joined(separator: "\n") }
        }
    }
}

/// Details of one file, with attribute editing and a preview.
struct FileInspector: View {
    @ObservedObject var document: DiskDocument
    let entry: DirectoryEntry?
    @Environment(\.undoManager) private var undo
    @State private var error: String?

    var body: some View {
        if let e = entry {
            Form {
                Section(e.fileName) {
                    LabeledContent("Size", value: "\(e.size.formatted()) bytes")
                    LabeledContent("Granules", value: "\(e.granules)")
                    LabeledContent("Record length", value: "\(e.recordLength)")
                    LabeledContent("Date", value: e.dateText.isEmpty ? "–" : e.dateText)
                    LabeledContent("Directory entry", value: String(format: "%02X", e.dec))
                    LabeledContent("Extents") {
                        Text(e.extents.map { "cyl \($0.cylinder) gran \($0.startGranule)+\($0.count)" }
                            .joined(separator: "\n"))
                            .font(.caption.monospaced())
                            .multilineTextAlignment(.trailing)
                    }
                }
                Section("Attributes") {
                    Toggle("System", isOn: binding(\.isSystem) { v, x in
                        try v.setAttributes(e, system: x, invisible: e.isInvisible, protection: e.protection)
                    })
                    Toggle("Invisible", isOn: binding(\.isInvisible) { v, x in
                        try v.setAttributes(e, system: e.isSystem, invisible: x, protection: e.protection)
                    })
                    Picker("Protection", selection: Binding(get: { e.protection }, set: { p in
                        apply { try $0.setAttributes(e, system: e.isSystem, invisible: e.isInvisible, protection: p) }
                    })) {
                        ForEach(0..<8, id: \.self) { Text(DirectoryEntry.protectionNames[$0]).tag($0) }
                    }
                    if let error { Text(error).foregroundStyle(.red) }
                }
                .disabled(document.volume?.isReadOnly ?? false)
                Section("Preview") {
                    PreviewText(data: document.contents(of: e))
                }
            }
            .formStyle(.grouped)
        } else {
            ContentUnavailableView("No Selection", systemImage: "doc",
                                   description: Text("Select one file to see its details."))
        }
    }

    func apply(_ change: (inout LSDOSVolume) throws -> Void) {
        do {
            try document.modify("Change Attributes", undo: undo, change)
            error = nil
        } catch { self.error = error.localizedDescription }
    }

    func binding(_ key: KeyPath<DirectoryEntry, Bool>,
                 _ set: @escaping (inout LSDOSVolume, Bool) throws -> Void) -> Binding<Bool> {
        Binding(get: { entry?[keyPath: key] ?? false }, set: { x in apply { try set(&$0, x) } })
    }
}

struct PreviewText: View {
    let data: [UInt8]

    var body: some View {
        let text: String = {
            let head = Array(data.prefix(4096))
            if TextConversion.isText(head) {
                return String(decoding: TextConversion.toMac(head), as: UTF8.self)
            }
            return HexDump.lines(head, base: 0).prefix(64).joined(separator: "\n")
        }()
        ScrollView {
            Text(text.isEmpty ? "(empty)" : text)
                .font(.system(size: 10, design: .monospaced))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(minHeight: 160, maxHeight: 320)
    }
}

enum HexDump {
    static func lines(_ data: [UInt8], base: Int, width: Int = 16) -> [String] {
        stride(from: 0, to: data.count, by: width).map { off in
            let row = data[off..<min(off + width, data.count)]
            let hex = row.map { String(format: "%02X", $0) }.joined(separator: " ")
            let ascii = String(row.map { (0x20..<0x7F).contains($0) ? Character(UnicodeScalar($0)) : "." })
            return String(format: "%04X  ", base + off) + hex.padding(toLength: width * 3 - 1, withPad: " ", startingAt: 0)
                + "  " + ascii
        }
    }
}
