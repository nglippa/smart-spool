import SmartSpoolKit
import SwiftUI

@main
struct SmartSpoolApp: App {
    @State private var model = AppModel()
    @State private var updater = AppUpdater()

    var body: some Scene {
        Window("SmartSpool", id: "main") {
            RootView()
                .environment(model)
                .environment(updater)
                .frame(minWidth: 860, minHeight: 560)
                .task {
                    if let size = model.windowSize {
                        NSApplication.shared.windows.first?.setContentSize(size)
                    }
                    await model.start()
                }
                .onOpenURL { url in
                    Task {
                        await model.start()
                        model.open(url)
                    }
                }
        }
        .defaultSize(width: 1180, height: 760)
        .commands {
            SidebarCommands()
            InspectorCommands()
            CommandGroup(after: .appInfo) { CheckForUpdatesButton(updater: updater) }
            CommandGroup(replacing: .newItem) {
                Button("Add Spool…") { model.sheet = .addSpool }
                    .keyboardShortcut("n")
                Button("Record Print…") { model.sheet = .recordPrint(nil) }
                    .keyboardShortcut("n", modifiers: [.command, .shift])
                Divider()
                Button("Import G-code…") { model.chooseSliceFiles() }
                    .keyboardShortcut("o")
                Button("Import Spreadsheet…") { model.chooseSpreadsheet() }
                    .keyboardShortcut("i", modifiers: [.command, .shift])
                Button("Export Inventory…") { model.exportInventory() }
                    .keyboardShortcut("e", modifiers: [.command, .shift])
            }
            CommandGroup(replacing: .appSettings) {
                Button("Settings…") { model.section = .settings }
                    .keyboardShortcut(",")
            }
            CommandMenu("Spool") { SpoolCommands(model: model) }
            CommandMenu("Go") {
                ForEach(Array(SidebarItem.allCases.enumerated()), id: \.element) { index, item in
                    Button(item.title) { model.section = item }
                        .keyboardShortcut(KeyEquivalent(Character("\(index + 1)")))
                }
            }
        }
    }
}
