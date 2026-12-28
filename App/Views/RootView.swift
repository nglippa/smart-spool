import SmartSpoolKit
import SwiftUI

struct RootView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        Group {
            if let message = model.fatalMessage {
                ContentUnavailableView {
                    Label("Your inventory could not be opened", systemImage: "externaldrive.badge.exclamationmark")
                } description: {
                    Text(message + "\nNothing has been changed. Your data is in:\n" + model.paths.root.path)
                } actions: {
                    if model.health == .damaged || model.health == .missing {
                        Button("Restore from Backup…") { model.recoverFromBackup() }.buttonStyle(.borderedProminent)
                    }
                    if model.health == .missing {
                        Button("Start an Empty Inventory") { model.startEmpty() }
                    }
                    if model.health == .damaged {
                        Button("Open Anyway") { model.openAnyway() }
                    }
                    Button("Show in Finder") { NSWorkspace.shared.open(model.paths.root) }
                }
            } else {
                NavigationSplitView {
                    List(
                        SidebarItem.allCases,
                        selection: Binding<SidebarItem?>(get: { model.section }, set: { model.section = $0 ?? model.section })
                    ) { item in
                        Label(item.title, systemImage: item.symbol)
                            .badge(badge(for: item))
                            .tag(item)
                    }
                    .navigationSplitViewColumnWidth(min: 180, ideal: 200, max: 260)
                } detail: {
                    VStack(spacing: 0) {
                        banners
                        detail.frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            model.openFiles(urls)
            return true
        }
        .sheet(item: $model.sheet) { sheet in
            sheetContent(sheet).environment(model)
        }
        .modifier(ErrorAlert(inSheet: false))
    }

    private func badge(for item: SidebarItem) -> Int {
        switch item {
        case .jobs: model.snapshot.executions.count { !$0.state.isFinished }
        default: 0
        }
    }

    @ViewBuilder private var banners: some View {
        if model.isDemo {
            Banner(symbol: "theatermasks", text: "Demo mode: sample data, nothing is saved.")
        }
        if let notice = model.notice {
            Banner(symbol: "info.circle", text: notice) { model.notice = nil }
        }
    }

    @ViewBuilder private var detail: some View {
        if !model.isReady {
            ProgressView("Opening inventory…").frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            switch model.section {
            case .overview: OverviewView()
            case .library: LibraryView()
            case .jobs: JobsView()
            case .history: HistoryView()
            case .printers: PrintersView()
            case .analytics: AnalyticsView()
            case .settings: SettingsView()
            }
        }
    }

    @ViewBuilder private func sheetContent(_ sheet: AppSheet) -> some View {
        switch sheet {
        case .addSpool: SpoolEditor(mode: .add)
        case .editSpool(let spool): SpoolEditor(mode: .edit(spool))
        case .duplicateSpool(let spool): SpoolEditor(mode: .duplicate(spool))
        case .weigh(let spool): WeighSheet(spool: spool)
        case .adjust(let spool): AdjustSheet(spool: spool)
        case .recordPrint(let spool): RecordPrintSheet(initialSpool: spool)
        case .correctPrint(let id, let mode): CorrectionSheet(executionID: id, mode: mode)
        case .recordReport(let report, let outcome): RecordPrintSheet(report: report, outcome: outcome)
        case .finish(let execution, let state): FinishSheet(execution: execution, outcome: state)
        case .labels(let spools): LabelSheet(spools: spools)
        case .importSpreadsheet(let url): SpreadsheetImportSheet(url: url)
        }
    }
}

struct Banner: View {
    var symbol: String
    var text: String
    var dismiss: (() -> Void)?

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: symbol)
            Text(text).frame(maxWidth: .infinity, alignment: .leading)
            if let dismiss {
                Button("Dismiss", systemImage: "xmark", action: dismiss)
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
            }
        }
        .font(.callout)
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(.bar)
        .overlay(alignment: .bottom) { Divider() }
    }
}
