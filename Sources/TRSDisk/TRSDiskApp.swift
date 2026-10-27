import SwiftUI

@main
struct TRSDiskApp: App {
    var body: some Scene {
        DocumentGroup(newDocument: { DiskDocument() }) { file in
            ContentView(document: file.document)
                .frame(minWidth: 760, minHeight: 460)
        }
    }
}
