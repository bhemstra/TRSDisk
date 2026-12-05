import DiskKit
import SwiftUI

enum Pane: String, CaseIterable, Identifiable {
    case files = "Files"
    case map = "Allocation"
    case sectors = "Sectors"
    case info = "Disk Info"

    var id: String { rawValue }

    var icon: String {
        switch self {
        case .files: "doc.on.doc"
        case .map: "square.grid.3x3"
        case .sectors: "number"
        case .info: "info.circle"
        }
    }
}

struct ContentView: View {
    @ObservedObject var document: DiskDocument
    @Environment(\.undoManager) private var undo
    @State private var pane: Pane? = .files
    @State private var selection = Set<Int>()

    var body: some View {
        NavigationSplitView {
            List(Pane.allCases, selection: $pane) { p in
                Label(p.rawValue, systemImage: p.icon).tag(p)
            }
            .navigationSplitViewColumnWidth(min: 170, ideal: 190)
            .safeAreaInset(edge: .top) {
                if !document.choices.isEmpty { PartitionPicker(document: document) }
            }
            .safeAreaInset(edge: .bottom) { FreeSpaceFooter(document: document) }
        } detail: {
            switch pane ?? .files {
            case .files where document.mnfs != nil:
                // .id: a new volume starts at its root
                MNFSFilesView(document: document).id(document.mnfs?.location.id)
            case .files: FilesView(document: document, selection: $selection)
            case .map where document.mnfs != nil:
                ContentUnavailableView("No allocation map for MNFS", systemImage: "square.grid.3x3",
                                       description: Text("MyDOS/80's file system has no granules; Disk Info shows its free space."))
            case .map: AllocationView(document: document, selection: $selection, pane: $pane)
            case .sectors: SectorView(document: document)
            case .info: InfoView(document: document)
            }
        }
        .sheet(isPresented: $document.needsSetup) {
            NewDiskSheet(document: document)
        }
        // file selections are per partition (directory entry codes)
        .onChange(of: document.choice) { selection = [] }
        // every undo step holds a whole image, which for a hard disk is up
        // to 40MB
        .onAppear { if document.image.isHardDisk { undo?.levelsOfUndo = 10 } }
    }
}

/// Chooses the logical drive of a hard disk.
struct PartitionPicker: View {
    @ObservedObject var document: DiskDocument

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Partition").font(.caption).foregroundStyle(.secondary)
            Picker("Partition", selection: $document.choice) {
                ForEach(Array(document.choices.enumerated()), id: \.element.id) { i, c in
                    switch c {
                    case .lsdos(let p): Text("\(i + 1). \(p.name.isEmpty ? "(no name)" : p.name)").tag(Optional(c))
                    case .mnfs(let m): Text("\(i + 1). \(m.label.isEmpty ? "(no name)" : m.label) (MNFS)").tag(Optional(c))
                    }
                }
            }
            .labelsHidden()
            switch document.choice {
            case .lsdos(let p): Text(p.location).font(.caption).foregroundStyle(.secondary)
            case .mnfs(let m):
                Text("MyDOS/80, blocks \(m.firstBlock)-\(m.firstBlock + m.blocks - 1)")
                    .font(.caption).foregroundStyle(.secondary)
            case nil: EmptyView()
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }
}

struct FreeSpaceFooter: View {
    @ObservedObject var document: DiskDocument

    var body: some View {
        if let m = document.mnfs, let free = m.freeBytes {
            VStack(alignment: .leading, spacing: 4) {
                ProgressView(value: Double(m.totalBytes - free), total: Double(max(m.totalBytes, 1)))
                Text("\(free / 1024)K free of \(m.totalBytes / 1024)K")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(12)
        } else if let v = document.volume {
            let total = (v.geometry.totalGranules - v.geometry.granulesPerCylinder) * v.geometry.bytesPerGranule
            VStack(alignment: .leading, spacing: 4) {
                ProgressView(value: Double(total - v.freeBytes), total: Double(max(total, 1)))
                Text("\(v.freeBytes / 1024)K free of \(total / 1024)K")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(12)
        }
    }
}

/// Shown for a new, untitled document: pick the disk geometry.
struct NewDiskSheet: View {
    @ObservedObject var document: DiskDocument
    @Environment(\.undoManager) private var undo
    @State private var dos = LSDOSVolume.DOS.lsdos
    @State private var size = DiskSize.fiveInch
    @State private var cylinders = 40
    @State private var sides = 1
    @State private var name = "DATA"
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("New Disk").font(.title2.bold())
            Text(dos == .trsdos13
                 ? "Creates an empty TRSDOS 1.3 data disk for the Model III in DMK format, the same as its FORMAT does: 40 single sided tracks of 18 double density sectors of 256 bytes. The master password is PASSWORD."
                 : size == .fiveInch
                 ? "Creates an empty LS-DOS 6.3.1 data disk in DMK format, the same as FORMAT does: double density, 18 sectors of 256 bytes per track."
                 : "Creates an empty 8\" data disk for LS-DOS 6.3.1 on the Model II/12/16 in DMK format, the same as its FORMAT does: double density, 77 tracks of 30 sectors of 256 bytes.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Form {
                Picker("System:", selection: $dos) {
                    Text("LS-DOS 6.3.1").tag(LSDOSVolume.DOS.lsdos)
                    Text("TRSDOS 1.3 (Model III)").tag(LSDOSVolume.DOS.trsdos13)
                }
                .pickerStyle(.segmented)
                .onChange(of: dos) {
                    if dos == .trsdos13 { size = .fiveInch; cylinders = 40; sides = 1 }
                }
                Picker("Size:", selection: $size) {
                    Text("5¼\" (Model III/4)").tag(DiskSize.fiveInch)
                    Text("8\" (Model II)").tag(DiskSize.eightInch)
                }
                .pickerStyle(.segmented)
                .disabled(dos == .trsdos13)
                .onChange(of: size) {
                    if !size.cylinderChoices.contains(cylinders) { cylinders = size == .fiveInch ? 40 : 77 }
                }
                Picker("Tracks:", selection: $cylinders) {
                    ForEach(size.cylinderChoices, id: \.self) { Text("\($0)").tag($0) }
                }
                .pickerStyle(.segmented)
                .disabled(size.cylinderChoices.count == 1 || dos == .trsdos13)
                Picker("Sides:", selection: $sides) {
                    Text("Single sided").tag(1)
                    Text("Double sided").tag(2)
                }
                .pickerStyle(.segmented)
                .disabled(dos == .trsdos13)
                TextField("Disk name:", text: $name)
                LabeledContent("Capacity:") {
                    // all granules but the directory cylinder and BOOT/SYS;
                    // TRSDOS 1.3 has 6 granules of 3 sectors per track
                    Text(dos == .trsdos13 ? "\((39 * 6 - 1) * 768 / 1024)K"
                         : "\(((cylinders - 1) * size.granulesPerTrack * sides - 1) * size.bytesPerGranule / 1024)K")
                }
            }
            if let error { Text(error).foregroundStyle(.red) }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) {
                    // closes the new, untitled document without asking
                    NSApp.keyWindow?.sheetParent?.close()
                }
                .keyboardShortcut(.cancelAction)
                Button("Create") {
                    do {
                        try document.format(cylinders: cylinders, sides: sides, name: name, size: size, dos: dos, undo: nil)
                        undo?.removeAllActions()
                        document.needsSetup = false
                    } catch {
                        self.error = error.localizedDescription
                    }
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(width: 440)
    }
}
