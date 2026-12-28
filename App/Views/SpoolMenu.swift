import SmartSpoolKit
import SwiftUI

/// The actions for one spool or several. Used by the gallery, the table, the inspector and the menu bar,
/// so they cannot drift apart. Shortcuts are given only to the menu bar's copy.
struct SpoolMenu: View {
    @Environment(AppModel.self) private var model
    let spools: [Spool]
    var shortcuts = false

    var body: some View {
        if spools.count == 1, let spool = spools.first {
            Button("Record Manual Print…") { model.sheet = .recordPrint(spool.id) }
                .keyboardShortcut(shortcuts ? KeyboardShortcut("r") : nil)
            Button("Import G-code…") { model.chooseSliceFiles(for: spool.id) }
                .keyboardShortcut(shortcuts ? KeyboardShortcut("o", modifiers: [.command, .shift]) : nil)
            Button("Weigh Spool…") { model.sheet = .weigh(spool) }
                .keyboardShortcut(shortcuts ? KeyboardShortcut("k") : nil)
            Button("Adjust…") { model.sheet = .adjust(spool) }
            Divider()
            Button("Edit Spool…") { model.sheet = .editSpool(spool) }
                .keyboardShortcut(shortcuts ? KeyboardShortcut("e") : nil)
            Button("View Print History") { model.showHistory(of: spool.id) }
                .keyboardShortcut(shortcuts ? KeyboardShortcut("y") : nil)
            Button("Duplicate Spool…") { model.sheet = .duplicateSpool(spool) }
                .keyboardShortcut(shortcuts ? KeyboardShortcut("d") : nil)
            Button("Print Label…") { model.sheet = .labels([spool]) }
                .keyboardShortcut(shortcuts ? KeyboardShortcut("p") : nil)
            Divider()
            Button(spool.isArchived ? "Unarchive Spool" : "Archive Spool") {
                model.setArchived(!spool.isArchived, spools: [spool.id])
            }
            .keyboardShortcut(shortcuts ? KeyboardShortcut("a", modifiers: [.command, .control]) : nil)
        } else if !spools.isEmpty {
            Button("Print \(spools.count) Labels…") { model.sheet = .labels(spools) }
                .keyboardShortcut(shortcuts ? KeyboardShortcut("p") : nil)
            Divider()
            if spools.contains(where: { !$0.isArchived }) {
                Button("Archive \(spools.count) Spools") { model.setArchived(true, spools: spools.map(\.id)) }
                    .keyboardShortcut(shortcuts ? KeyboardShortcut("a", modifiers: [.command, .control]) : nil)
            }
            if spools.contains(where: \.isArchived) {
                Button("Unarchive \(spools.count) Spools") { model.setArchived(false, spools: spools.map(\.id)) }
            }
        }
    }
}

/// The menu bar's "Spool" menu, which makes every context-menu action reachable from the keyboard.
struct SpoolCommands: View {
    let model: AppModel

    private var spools: [Spool] {
        guard model.section == .library, model.sheet == nil else { return [] }
        return model.snapshot.visibleSpools.filter { model.selectedSpoolIDs.contains($0.id) }
    }

    var body: some View {
        if spools.isEmpty {
            Button("No Spool Selected") {}.disabled(true)
        } else {
            SpoolMenu(spools: spools, shortcuts: true).environment(model)
        }
    }
}
