import SwiftUI
import DP32Core

@main
struct DP32ExportApp: App {
    @StateObject private var model = AppModel()

    var body: some Scene {
        WindowGroup("DP-32 Export") {
            ContentView(preview: model.audioPreview)
                .environmentObject(model)
                .frame(minWidth: 900, minHeight: 520)
        }
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Open Folder…") { model.openFolder() }
                    .keyboardShortcut("o", modifiers: .command)
                Button("Rescan") { model.rescan() }
                    .keyboardShortcut("r", modifiers: .command)
            }
            CommandMenu("Songs") {
                Button("Select All Visible") { model.selectAllVisible() }
                    .keyboardShortcut("a", modifiers: .command)
                Button("Select Not Exported") { model.selectNotExported() }
                    .keyboardShortcut("n", modifiers: [.command, .shift])
                Divider()
                Button(model.audioPreview.isPlaying ? "Pause Preview" : "Play Preview") {
                    model.togglePreviewForSelection()
                }
                .keyboardShortcut(.space, modifiers: .option)
                .disabled(model.selectedRows.count != 1 || model.selectedRows.first?.primaryMaster == nil)
            }
        }
    }
}
