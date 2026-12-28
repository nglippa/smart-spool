import AppKit
import SmartSpoolKit
import SwiftUI

/// The import window, one question at a time. Matching, validation and totals all come from
/// `ImportSession`; nothing is written until the Import button.
struct SpreadsheetImportSheet: View {
    /// `nil` starts by asking for the file.
    let url: URL?

    private enum Step: Int {
        case file, table, check, preview, confirm, summary

        var title: String {
            switch self {
            case .file: "Choose your spreadsheet"
            case .table: "Check the table and columns"
            case .check: "Check a few details"
            case .preview: "Preview"
            case .confirm: "Confirm"
            case .summary: "Import finished"
            }
        }
    }

    /// What happened, captured at the moment of the import: afterwards every row looks like a duplicate.
    private struct Outcome {
        var spools: Int
        var remaining: Grams
        var left: [(row: Int, text: String, reason: String)]
    }

    private enum Focus: Hashable {
        case correction(String)
        case firstRow, lastRow
    }

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    @State private var step = Step.file
    @State private var session: ImportSession?
    @State private var rows: [ImportRow] = []
    @State private var failure: String?
    @State private var isReading = false
    @State private var readingID = 0
    @State private var isDropTarget = false
    @State private var showingHelp = false

    // Text being typed; the session only ever receives values that parse.
    @State private var originalText = ""
    @State private var emptyText = ""
    @State private var diameterText = ""
    @State private var firstRowText = ""
    @State private var lastRowText = ""
    @State private var drafts: [String: String] = [:]
    @State private var problemsOnly = false

    // Worked out once per change, not on every redraw of a large sheet.
    @State private var skips: [Int: SkipReason] = [:]
    @State private var columnCount = 0
    @State private var gridPosition = ScrollPosition(edge: .top)

    @State private var profiles: [ImportProfile] = []
    @State private var appliedProfile: String?
    @State private var profileName = ""
    @State private var savingProfile = false
    @State private var savedProfile: String?
    @State private var profileMessage: String?
    @State private var deletingProfile: ImportProfile?

    @State private var isImporting = false
    @State private var outcome: Outcome?
    @FocusState private var focus: Focus?

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            content.frame(maxWidth: .infinity, maxHeight: .infinity)
            Divider()
            footer
        }
        .frame(width: 900, height: 620)
        .modifier(ErrorAlert(inSheet: true))
        .interactiveDismissDisabled(isImporting)
        .onChange(of: model.snapshot.visibleSpools) {
            if outcome == nil && (step == .preview || step == .confirm) { refreshRows() }
        }
        .confirmationDialog(
            "Delete the saved choices “\(deletingProfile?.name ?? "")”?",
            isPresented: Binding(get: { deletingProfile != nil }, set: { if !$0 { deletingProfile = nil } }),
            presenting: deletingProfile
        ) { profile in
            Button("Delete", role: .destructive) { delete(profile) }
        } message: { _ in
            Text("Spools you imported with them are not affected.")
        }
        .task {
            profiles = ImportProfiles.load(from: profilesURL)
            if let url, session == nil { await load(url) }
        }
    }

    private var profilesURL: URL { model.paths.root.appendingPathComponent("ImportProfiles.json") }

    // MARK: - Frame

    private var header: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                Text(step.title).font(.title3.weight(.semibold)).accessibilityAddTraits(.isHeader)
                Text(subtitle).font(.callout).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
            Spacer()
            if step != .summary {
                Text("Step \(step.rawValue + 1) of 5").font(.callout).foregroundStyle(.secondary).monospacedDigit()
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
    }

    private var subtitle: String {
        guard let session, step != .file else { return "Nothing is added until you press Import on the last step." }
        return step == .summary ? session.fileName : "\(session.fileName). Nothing is added until you press Import."
    }

    @ViewBuilder private var content: some View {
        if step == .file {
            fileStep
        } else if let session {
            switch step {
            case .file: EmptyView()
            case .table: tableStep(session)
            case .check: checkStep(session)
            case .preview: previewStep(session)
            case .confirm: confirmStep(session)
            case .summary: summaryStep
            }
        }
    }

    private var footer: some View {
        HStack(spacing: 12) {
            if step != .file && step != .summary {
                Button("Back") { goBack() }
                    .disabled(isImporting)
                    .accessibilityIdentifier("import.back")
            }
            Text(blockerText)
                .font(.callout)
                .foregroundStyle(.secondary)
                .lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityIdentifier("import.blocker")
            if step == .summary {
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
                    .accessibilityIdentifier("import.done")
            } else {
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .disabled(isImporting)
                    .accessibilityIdentifier("import.cancel")
                primaryButton
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
    }

    @ViewBuilder private var primaryButton: some View {
        if step == .confirm, let session {
            let count = session.totals(rows).spools
            Button("Import \(count) Spool\(count == 1 ? "" : "s")") { runImport() }
                .keyboardShortcut(.defaultAction)
                .disabled(!session.importBlockers(rows).isEmpty || isImporting)
                .accessibilityIdentifier("import.import")
        } else {
            // While a cell is being corrected, Return belongs to that cell.
            Button("Continue") { goForward() }
                .keyboardShortcut(focus == nil ? .defaultAction : nil)
                .disabled(!canContinue)
                .accessibilityIdentifier("import.continue")
        }
    }

    private var canContinue: Bool {
        guard let session, !isReading else { return false }
        switch step {
        case .file: return true
        case .table:
            return !session.columns.isEmpty && session.columnBlockers().isEmpty && dataRowProblem == nil
        case .check:
            return session.checkBlockers().isEmpty && originalProblem == nil
                && emptyProblem == nil && diameterProblem == nil && currencyProblem(session) == nil
        case .preview, .confirm, .summary: return true
        }
    }

    /// Why the main button is unavailable, in a sentence.
    private var blockerText: String {
        guard let session else { return "" }
        switch step {
        case .table:
            if let dataRowProblem { return dataRowProblem }
            let names = session.unresolvedColumns.map { "“\(session.title(of: $0))”" }
            return names.isEmpty
                ? "" : "To continue, say what \(names.formatted(.list(type: .and))) \(names.count == 1 ? "is" : "are")."
        case .check:
            if session.unitNeedsConfirmation { return "To continue, say what the weights are measured in." }
            return originalProblem ?? emptyProblem ?? diameterProblem ?? currencyProblem(session) ?? ""
        case .confirm:
            return session.importBlockers(rows).map { blocker in
                switch blocker {
                case .unresolvedColumns: "Some columns still need an answer."
                case .unconfirmedUnit: "The weight unit is not confirmed."
                case .nothingToImport: "There is nothing to import."
                case .unacknowledgedFullSpools, .unacknowledgedSpoolSize, .unacknowledgedInvalidRows,
                    .unacknowledgedOrdinaryTable:
                    "Tick the boxes above to continue."
                }
            }
            .reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
            .joined(separator: " ")
        default: return ""
        }
    }

    // MARK: - Moving between steps

    private func goForward() {
        guard canContinue else { return }
        if step == .preview { applyDrafts() }
        guard let next = Step(rawValue: step.rawValue + 1) else { return }
        if next == .check, let session {
            if originalText.isEmpty { originalText = UserInput.text(session.defaultOriginalWeight) }
        }
        step = next
        focus = nil
        if next == .preview || next == .confirm { refreshRows() }
    }

    private func goBack() {
        if step == .preview { applyDrafts() }
        guard let previous = Step(rawValue: step.rawValue - 1) else { return }
        step = previous
        focus = nil
        if previous == .preview { refreshRows() }
        if previous == .table { refreshTable() }
    }

    // MARK: - Session changes

    private func change(_ body: (inout ImportSession) -> Void) {
        guard var changed = session else { return }
        body(&changed)
        session = changed
        if step == .table { refreshTable() }
        if step == .preview || step == .confirm { refreshRows() }
    }

    /// For changes to the table or its columns.
    private func reshape(_ body: (inout ImportSession) -> Void) {
        savedProfile = nil
        appliedProfile = nil
        profileMessage = nil
        change(body)
        syncRowTexts()
    }

    private func refreshTable() {
        skips = session?.automaticSkips() ?? [:]
        columnCount = session?.sheet.rows.reduce(0) { max($0, $1.count) } ?? 0
    }

    private func binding<Value: Equatable>(
        _ path: WritableKeyPath<ImportSession, Value>, default fallback: Value
    ) -> Binding<Value> {
        Binding(
            get: { session?[keyPath: path] ?? fallback },
            set: { value in
                guard session?[keyPath: path] != value else { return }
                change { $0[keyPath: path] = value }
            })
    }

    private func refreshRows() {
        rows = session?.preview(existing: model.snapshot.visibleSpools) ?? []
    }

    // MARK: - Step 1: file

    private var fileStep: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                VStack(spacing: 10) {
                    if isReading {
                        ProgressView("Reading the file…")
                    } else {
                        Image(systemName: "tablecells").font(.largeTitle).foregroundStyle(.secondary)
                            .accessibilityHidden(true)
                        Text("Drag your filament spreadsheet here").font(.headline)
                        Text("Excel (.xlsx) or CSV. Your file is only read, never changed.")
                            .foregroundStyle(.secondary)
                        HStack {
                            Button("Choose File…") {
                                if let picked = model.pickSpreadsheet() { Task { await load(picked) } }
                            }
                            .accessibilityIdentifier("import.chooseFile")
                            Button("Paste From Spreadsheet") { paste() }
                                .keyboardShortcut("v", modifiers: .command)
                                .help("Copy the cells, including the headings, then paste them here (⌘V).")
                                .accessibilityIdentifier("import.paste")
                        }
                    }
                }
                .frame(maxWidth: .infinity, minHeight: 170)
                .padding(12)
                .background {
                    RoundedRectangle(cornerRadius: 8)
                        .strokeBorder(
                            isDropTarget ? AnyShapeStyle(.tint) : AnyShapeStyle(.tertiary),
                            style: StrokeStyle(lineWidth: isDropTarget ? 2 : 1, dash: [6, 4]))
                }
                .contentShape(Rectangle())
                .dropDestination(for: URL.self) { urls, _ in
                    guard let file = urls.first(where: \.isFileURL), !isReading else { return false }
                    Task { await load(file) }
                    return true
                } isTargeted: {
                    isDropTarget = $0
                }

                if let failure {
                    Label(failure, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.red)
                        .textSelection(.enabled)
                        .accessibilityIdentifier("import.failure")
                }
                if let session, failure == nil, !isReading {
                    Text("Current: \(session.fileName). Press Continue to keep it, or choose another.")
                        .foregroundStyle(.secondary)
                }

                DisclosureGroup("Help with spreadsheet formatting", isExpanded: $showingHelp) {
                    SpreadsheetImportHelp().padding(.top, 10)
                }
            }
            .padding(20)
        }
    }

    private func load(_ url: URL) async {
        await load(name: url.lastPathComponent) { try SpreadsheetReader.read(url: url) }
    }

    private func paste() {
        guard !isReading else { return }
        let text = NSPasteboard.general.string(forType: .string) ?? ""
        Task { await load(name: "Pasted cells") { try SpreadsheetReader.read(pastedText: text) } }
    }

    private func load(name: String, _ read: @escaping @Sendable () throws -> [Sheet]) async {
        readingID += 1
        let id = readingID
        isReading = true
        failure = nil
        let currency = model.snapshot.settings.currency
        do {
            let loaded = try await Task.detached {
                ImportSession(fileName: name, sheets: try read(), currency: currency)
            }.value
            guard id == readingID else { return }
            isReading = false
            guard loaded.sheets.contains(where: { !$0.rows.isEmpty }) else {
                session = nil
                failure = "“\(name)” has no rows."
                return
            }
            session = loaded
            rows = []
            drafts = [:]
            originalText = ""
            emptyText = ""
            diameterText = ""
            appliedProfile = nil
            savedProfile = nil
            profileMessage = nil
            gridPosition = ScrollPosition(edge: .top)
            step = .table
            syncRowTexts()
            refreshTable()
        } catch {
            guard id == readingID else { return }
            isReading = false
            session = nil
            failure = error.localizedDescription
        }
    }

    // MARK: - Step 2: table and columns

    private var dataRowProblem: String? {
        for text in [firstRowText, lastRowText] {
            let trimmed = text.trimmingCharacters(in: .whitespaces)
            if !trimmed.isEmpty && (Int(trimmed) ?? 0) < 1 {
                return "Data rows are row numbers, such as 2, or left blank."
            }
        }
        if let first = session?.firstDataRow, let last = session?.lastDataRow, first > last {
            return "The first data row is after the last one."
        }
        return nil
    }

    private func syncRowTexts() {
        firstRowText = session?.firstDataRow.map(String.init) ?? ""
        lastRowText = session?.lastDataRow.map(String.init) ?? ""
    }

    private func applyRowTexts() {
        let first = Int(firstRowText.trimmingCharacters(in: .whitespaces)).flatMap { $0 > 0 ? $0 : nil }
        let last = Int(lastRowText.trimmingCharacters(in: .whitespaces)).flatMap { $0 > 0 ? $0 : nil }
        guard let session, first != session.firstDataRow || last != session.lastDataRow else { return }
        savedProfile = nil
        appliedProfile = nil
        change { $0.setDataRows(first: first, last: last) }
    }

    private func tableStep(_ session: ImportSession) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .firstTextBaseline) {
                    Text(
                        "Say what each column holds, using the menus above it. Only the material is required, and you can type it later if there is no column for it."
                    )
                    .fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    HelpButton()
                }
                if session.canConvert { layoutChoice(session) }
                if session.isUnreadableSpoolLayout { unreadableLayoutNotice }
                tableControls(session)
                tableNotes(session)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 10)
            Divider()
            if session.columns.isEmpty {
                Text("This worksheet is empty. Choose another one.").foregroundStyle(.secondary).padding(20)
                Spacer()
            } else {
                SourceGrid(
                    session: session, skips: skips, columnCount: columnCount, position: $gridPosition,
                    reshape: reshape)
            }
        }
    }

    /// Offered when the worksheet has columns for each spool.
    @ViewBuilder private func layoutChoice(_ session: ImportSession) -> some View {
        Toggle(
            "Show one row per spool",
            isOn: Binding(
                get: { session.isConverted },
                set: { on in
                    drafts = [:]
                    gridPosition = ScrollPosition(edge: .top)
                    reshape { $0.setConverted(on) }
                })
        )
        .accessibilityIdentifier("import.layout.toggle")
        if session.isConverted {
            Text(
                "Each spool has its own columns, with its prints listed underneath. Showing one row per spool: the amount used is your entries added up. Prints are kept in each spool’s notes."
            )
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        }
        if !session.conversionWarnings.isEmpty {
            // Many warnings must not push the table off the window.
            ViewThatFits(in: .vertical) {
                conversionWarnings(session)
                ScrollView { conversionWarnings(session) }
            }
            .frame(maxHeight: 72)
        }
    }

    private var unreadableLayoutNotice: some View {
        Label(
            "This looks like a spreadsheet with a column for each spool, but it could not be read that way. Each spool needs its name as a column heading, with one Weight column (and optionally a Length column) beside it.",
            systemImage: "exclamationmark.triangle.fill"
        )
        .foregroundStyle(.orange)
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityIdentifier("import.layout.unreadable")
    }

    private func conversionWarnings(_ session: ImportSession) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(session.conversionWarnings, id: \.self) {
                Label($0, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func tableControls(_ session: ImportSession) -> some View {
        HStack(spacing: 16) {
            if session.sheets.count > 1 {
                Picker(
                    "Worksheet",
                    selection: Binding(
                        get: { session.sheetIndex }, set: { index in reshape { $0.selectSheet(index) } })
                ) {
                    ForEach(session.sheets.indices, id: \.self) { Text(session.sheets[$0].name).tag($0) }
                }
                .frame(maxWidth: 220)
                .accessibilityIdentifier("import.worksheet")
            }
            if !session.isConverted { rowControls(session) }
            Spacer()
            Menu("Saved Choices") {
                ForEach(profiles) { profile in
                    Menu(profile.name) {
                        Button("Use These Choices") { apply(profile) }
                        Button("Delete…", role: .destructive) { deletingProfile = profile }
                    }
                }
            }
            .fixedSize()
            .disabled(profiles.isEmpty)
            .accessibilityIdentifier("import.profiles")
        }
    }

    /// Where the headings and data are. A converted table has these settled.
    @ViewBuilder private func rowControls(_ session: ImportSession) -> some View {
        Picker(
            "Headings",
            selection: Binding(
                get: { session.headerRow }, set: { row in reshape { $0.selectHeaderRow(row) } })
        ) {
            Text("No headings").tag(-1)
            ForEach(0..<max(min(30, session.sheet.rows.count), session.headerRow + 1), id: \.self) {
                Text("Row \($0 + 1)").tag($0)
            }
        }
        .fixedSize()
        .accessibilityLabel("Column headings are on")
        .accessibilityIdentifier("import.headingRow")
        rowField("First data row", text: $firstRowText, focus: .firstRow, identifier: "import.firstRow")
        rowField("Last", text: $lastRowText, focus: .lastRow, identifier: "import.lastRow")
    }

    private func rowField(_ title: String, text: Binding<String>, focus field: Focus, identifier: String)
        -> some View
    {
        HStack(spacing: 6) {
            Text(title)
            TextField("Auto", text: text)
                .textFieldStyle(.roundedBorder)
                .frame(width: 60)
                .focused($focus, equals: field)
                .onChange(of: text.wrappedValue) { applyRowTexts() }
                .accessibilityLabel(field == .firstRow ? "First data row" : "Last data row")
                .accessibilityIdentifier(identifier)
        }
    }

    @ViewBuilder private func tableNotes(_ session: ImportSession) -> some View {
        ForEach(profiles.filter(session.resembles).prefix(2)) { profile in
            HStack {
                if appliedProfile == profile.name {
                    Label("Using your saved choices “\(profile.name)”", systemImage: "checkmark")
                        .foregroundStyle(.secondary)
                } else {
                    Text("This sheet looks like one you saved choices for.").foregroundStyle(.secondary)
                    Button("Use “\(profile.name)”") { apply(profile) }
                        .accessibilityIdentifier("import.profile.use")
                }
            }
        }
        if let profileMessage {
            Label(profileMessage, systemImage: "exclamationmark.triangle")
                .accessibilityIdentifier("import.profile.message")
        }
        ForEach(session.profileNotes.filter { _ in appliedProfile != nil }, id: \.self) {
            Label($0, systemImage: "info.circle").foregroundStyle(.secondary)
        }
        if let column = session.unresolvedColumns.first {
            HStack(alignment: .firstTextBaseline) {
                Label(
                    session.columns[column].reason ?? "“\(session.title(of: column))” needs your answer.",
                    systemImage: "exclamationmark.triangle.fill"
                )
                .foregroundStyle(.orange)
                Button("Show Column") {
                    gridPosition.scrollTo(x: CGFloat(column) * SourceGrid.columnWidth)
                }
                .accessibilityIdentifier("import.showColumn")
            }
        }
        if session.column(for: .material) == nil {
            Label(
                "No column is matched to Material. Pick one above its column, or type a material on the next step.",
                systemImage: "info.circle"
            )
            .foregroundStyle(.secondary)
        }
    }

    private func apply(_ profile: ImportProfile) {
        guard let current = session else { return }
        if let problem = current.problem(applying: profile) {
            profileMessage = problem
            return
        }
        reshape { $0.apply(profile) }
        guard let session else { return }
        appliedProfile = profile.name
        originalText = UserInput.text(session.defaultOriginalWeight)
        emptyText = UserInput.text(session.defaultEmptyWeight)
        diameterText = session.defaultDiameter.map { $0.formatted() } ?? ""
    }

    private func delete(_ profile: ImportProfile) {
        do {
            try ImportProfiles.delete(named: profile.name, from: profilesURL)
            profiles = ImportProfiles.load(from: profilesURL)
            if appliedProfile == profile.name { appliedProfile = nil }
        } catch {
            model.alert = error.localizedDescription
        }
    }

    // MARK: - Step 3: check

    private static let weightFields: [SpreadsheetField] = [
        .originalWeight, .remainingWeight, .usedWeight, .grossWeight, .emptyWeight,
    ]

    private var originalProblem: String? {
        guard let value = UserInput.number(originalText), value >= 50, value <= 25_000 else {
            return "Full spool size must be a number of grams, such as 1000."
        }
        return nil
    }

    private var emptyProblem: String? {
        if emptyText.trimmingCharacters(in: .whitespaces).isEmpty { return nil }
        guard let value = UserInput.number(emptyText), value >= 20, value <= 100_000 else {
            return "Empty reel weight must be a number of grams, such as 200, or left blank."
        }
        return nil
    }

    private var diameterProblem: String? {
        if diameterText.trimmingCharacters(in: .whitespaces).isEmpty { return nil }
        guard let value = UserInput.number(diameterText.replacingOccurrences(of: "mm", with: "")), value > 0,
            value < 10
        else { return "Diameter must be in millimeters, such as 1.75 or 2.85, or left blank." }
        return nil
    }

    private func currencyProblem(_ session: ImportSession) -> String? {
        session.currency.count == 3 && session.currency.allSatisfy(\.isLetter)
            ? nil : "Currency must be three letters, such as USD or EUR."
    }

    private func checkStep(_ session: ImportSession) -> some View {
        let dates = [SpreadsheetField.purchaseDate, .openedDate, .lastDriedDate]
            .contains { session.column(for: $0) != nil }
        return ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if session.lacksAmountColumn {
                    Label(
                        "No column says how much filament is left, so every spool will arrive full.",
                        systemImage: "exclamationmark.triangle.fill"
                    )
                    .foregroundStyle(.orange).fontWeight(.semibold)
                }
                if session.hasSideBySideTables {
                    Label(
                        "There seem to be two tables side by side. Only one is imported; import the other separately.",
                        systemImage: "exclamationmark.triangle.fill"
                    )
                    .foregroundStyle(.orange)
                }
                if session.hasWeightColumn {
                    unitQuestion(session)
                    Divider()
                }
                if dates {
                    Picker("Dates are written", selection: binding(\.dateOrder, default: .monthFirst)) {
                        Text("Month/day/year").tag(DateOrder.monthFirst)
                        Text("Day/month/year").tag(DateOrder.dayFirst)
                    }
                    .fixedSize()
                    .accessibilityIdentifier("import.dateOrder")
                }
                question("Currency for prices", note: "Used when a price has no currency sign.") {
                    TextField("USD", text: binding(\.currency, default: ""))
                        .frame(width: 80)
                        .accessibilityLabel("Currency for prices")
                        .accessibilityIdentifier("import.currency")
                }
                Divider()
                question("Material for rows that have none", note: "Such as PLA. Leave blank if every row has one.") {
                    TextField("", text: binding(\.defaultMaterial, default: ""))
                        .frame(width: 140)
                        .accessibilityLabel("Material for rows that have none")
                        .accessibilityIdentifier("import.defaultMaterial")
                }
                question(
                    "Full spool size (grams)",
                    note: "Used when a row does not say how big the spool was. You confirm this before importing."
                ) {
                    TextField("1000", text: $originalText)
                        .frame(width: 100)
                        .accessibilityLabel("Full spool size in grams")
                        .accessibilityIdentifier("import.originalWeight")
                        .onChange(of: originalText) {
                            guard originalProblem == nil, let value = UserInput.number(originalText) else { return }
                            binding(\.defaultOriginalWeight, default: Grams(1000)).wrappedValue = Grams(value)
                        }
                }
                if let originalProblem { fieldError(originalProblem) }
                question(
                    "Empty reel weight (grams)",
                    note: session.needsEmptyWeight
                        ? "Your weights include the reel, so this is needed to work out the filament left."
                        : "Optional. Lets you weigh spools on a kitchen scale later."
                ) {
                    TextField(session.needsEmptyWeight ? "Such as 200" : "Optional", text: $emptyText)
                        .frame(width: 100)
                        .accessibilityLabel("Empty reel weight in grams")
                        .accessibilityIdentifier("import.emptyWeight")
                        .onChange(of: emptyText) {
                            guard emptyProblem == nil else { return }
                            binding(\.defaultEmptyWeight, default: nil).wrappedValue =
                                UserInput.number(emptyText).map { Grams($0) }
                        }
                }
                if let emptyProblem { fieldError(emptyProblem) }
                Divider()
                question("Manufacturer for rows that have none", note: "Optional.") {
                    TextField("", text: binding(\.defaultManufacturer, default: ""))
                        .frame(width: 180)
                        .accessibilityLabel("Manufacturer for rows that have none")
                        .accessibilityIdentifier("import.defaultManufacturer")
                }
                question("Location for rows that have none", note: "Optional. Such as a shelf or a dry box.") {
                    TextField("", text: binding(\.defaultLocation, default: ""))
                        .frame(width: 180)
                        .accessibilityLabel("Location for rows that have none")
                        .accessibilityIdentifier("import.defaultLocation")
                }
                question("Diameter for rows that have none (mm)", note: "Left blank, 1.75 mm is used.") {
                    TextField("1.75", text: $diameterText)
                        .frame(width: 100)
                        .accessibilityLabel("Diameter for rows that have none, in millimeters")
                        .accessibilityIdentifier("import.defaultDiameter")
                        .onChange(of: diameterText) {
                            guard diameterProblem == nil else { return }
                            binding(\.defaultDiameter, default: nil).wrappedValue =
                                UserInput.number(diameterText.replacingOccurrences(of: "mm", with: ""))
                        }
                }
                if let diameterProblem { fieldError(diameterProblem) }
            }
            .textFieldStyle(.roundedBorder)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(20)
        }
    }

    private func question(_ title: String, note: String, @ViewBuilder control: () -> some View) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 16) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Text(note).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            .frame(width: 320, alignment: .leading)
            control()
        }
    }

    private func fieldError(_ text: String) -> some View {
        Label(text, systemImage: "xmark.octagon.fill").font(.callout).foregroundStyle(.red)
    }

    @ViewBuilder private func unitQuestion(_ session: ImportSession) -> some View {
        let stated = SpreadsheetImporter.guessUnit(session.sheet, mapping: session.mapping)
        VStack(alignment: .leading, spacing: 8) {
            SectionTitle("What are the weights in?")
            if let example = weightExample(session) {
                Text("For example, the column “\(example.column)” contains \(example.value).")
            }
            if session.unitNeedsConfirmation {
                Text("The file does not say, so please confirm.").foregroundStyle(.secondary)
                HStack {
                    Button("Yes, these are \(stated.unit.rawValue)") { answerUnit(stated.unit) }
                        .buttonStyle(.borderedProminent)
                        .accessibilityIdentifier("import.unit.confirm")
                    ForEach(WeightUnit.allCases.filter { $0 != stated.unit }, id: \.self) { unit in
                        Button("No, \(unit.rawValue)") { answerUnit(unit) }
                            .accessibilityIdentifier("import.unit.\(unit.rawValue)")
                    }
                }
            } else {
                Picker(
                    "Weights are in",
                    selection: Binding(get: { session.weightUnit }, set: { answerUnit($0) })
                ) {
                    ForEach(WeightUnit.allCases, id: \.self) { Text($0.rawValue.capitalized).tag($0) }
                }
                .fixedSize()
                .accessibilityIdentifier("import.unit")
                if stated.isStated && stated.unit != session.weightUnit {
                    Label(
                        "The file itself says \(stated.unit.rawValue). Check this before going on.",
                        systemImage: "exclamationmark.triangle.fill"
                    )
                    .foregroundStyle(.orange)
                }
            }
        }
    }

    private func weightExample(_ session: ImportSession) -> (column: String, value: String)? {
        // Show a column the question is about: one that does not say its unit.
        let unstated = SpreadsheetImporter.unstatedWeightFields(session.sheet, mapping: session.mapping)
        for field in Self.weightFields.filter(unstated.contains) + Self.weightFields {
            if let column = session.column(for: field), let value = session.columns[column].samples.first {
                return (session.title(of: column), value)
            }
        }
        return nil
    }

    private func answerUnit(_ unit: WeightUnit) {
        savedProfile = nil
        change { $0.confirmUnit(unit) }
    }

    // MARK: - Step 4: preview

    private func draftKey(_ session: ImportSession, _ row: Int, _ target: String) -> String {
        "\(session.sheetIndex):\(row):\(target)"
    }

    /// One editable value: a cell when the field has a column, otherwise the field of that row.
    private struct Correction {
        var column: Int?
        var field: SpreadsheetField
        var label: String
        var current: String

        var target: String { column.map(String.init) ?? field.rawValue }
    }

    private func corrections(for problem: RowProblem) -> [Correction] {
        let own = Correction(
            column: problem.column, field: problem.field, label: problem.columnName, current: problem.value)
        guard let other = problem.alternative else { return [own] }
        // Without a column the typed value is read as grams; with one, in that column's unit.
        let label = session?.column(for: other).flatMap { session?.title(of: $0) } ?? "\(other.title) (grams)"
        return [own, Correction(column: nil, field: other, label: label, current: "")]
    }

    private func write(_ value: String, _ correction: Correction, row: Int, into session: inout ImportSession) {
        if let column = correction.column {
            session.correct(row: row, column: column, to: value)
        } else {
            session.correct(row: row, field: correction.field, to: value)
        }
    }

    private func correct(row: Int, _ correction: Correction) {
        guard let session else { return }
        let key = draftKey(session, row, correction.target)
        guard let value = drafts[key] else { return }
        drafts[key] = nil
        focus = nil
        change { write(value, correction, row: row, into: &$0) }
    }

    /// Typed corrections are not thrown away just because Return was never pressed.
    private func applyDrafts() {
        guard var changed = session, !drafts.isEmpty else { return }
        for row in rows {
            for correction in row.problems.flatMap(corrections) {
                guard let value = drafts[draftKey(changed, row.id, correction.target)], value != correction.current
                else { continue }
                write(value, correction, row: row.id, into: &changed)
            }
        }
        drafts = [:]
        session = changed
        refreshRows()
    }

    private func previewStep(_ session: ImportSession) -> some View {
        let invalid = rows.count { !$0.errors.isEmpty }
        let shown = problemsOnly ? rows.filter { !$0.errors.isEmpty } : rows
        return VStack(spacing: 0) {
            if let notice = session.reimportNotice(rows) {
                Label(notice, systemImage: "info.circle")
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 20)
                    .padding(.top, 10)
                    .accessibilityIdentifier("import.layout.reimport")
            }
            HStack {
                Text(
                    invalid == 0
                        ? session.isConverted ? "One row for each spool." : "Row numbers match your spreadsheet."
                        : "\(invalid) row\(invalid == 1 ? " needs" : "s need") fixing. Type the right value, or leave it and that row is left out."
                )
                Spacer()
                Toggle("Problems only", isOn: $problemsOnly).accessibilityIdentifier("import.problemsOnly")
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 10)
            Divider()
            List(shown) { previewRow(session, $0) }
                .overlay {
                    if shown.isEmpty {
                        Text(rows.isEmpty ? "There are no rows below the headings." : "No problems.")
                            .foregroundStyle(.secondary)
                    }
                }
        }
    }

    private func previewRow(_ session: ImportSession, _ row: ImportRow) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text("\(row.id)").monospacedDigit().foregroundStyle(.secondary).frame(width: 40, alignment: .trailing)
            VStack(alignment: .leading, spacing: 3) {
                Text(row.summary.isEmpty ? "Unnamed row" : row.summary)
                    .foregroundStyle(row.skipped == nil ? .primary : .secondary)
                if let reason = row.skipped {
                    Label("Left out. \(reason.explanation)", systemImage: "minus.circle")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if row.skipped != .outsideRange && (row.skipped != nil || session.isIncluded(row: row.id)) {
                    Toggle(
                        "Import this row anyway",
                        isOn: Binding(
                            get: { row.skipped == nil },
                            set: { on in change { $0.setRow(row.id, imported: on) } })
                    )
                    .font(.caption)
                    .accessibilityLabel("Import row \(row.id) anyway")
                    .accessibilityIdentifier("import.include.\(row.id)")
                }
                ForEach(row.problems.indices, id: \.self) { problemView(session, row.id, row.problems[$0]) }
                // Failures that belong to no single cell.
                ForEach(row.errors.filter { error in !row.problems.contains { $0.reason == error } }, id: \.self) {
                    Label($0, systemImage: "xmark.octagon.fill").font(.caption).foregroundStyle(.red)
                }
                ForEach(row.warnings, id: \.self) {
                    Label($0, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.secondary)
                }
                if row.isDuplicate {
                    Label("Possible duplicate of a spool you already have", systemImage: "doc.on.doc").font(.caption)
                }
            }
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .contain)
    }

    private func problemView(_ session: ImportSession, _ row: Int, _ problem: RowProblem) -> some View {
        let said =
            problem.value.isEmpty
            ? (problem.column == nil ? "Nothing is given." : "The cell is empty.") : "It says “\(problem.value)”."
        return VStack(alignment: .leading, spacing: 3) {
            Label("Row \(row), “\(problem.columnName)”: \(problem.reason)", systemImage: "xmark.octagon.fill")
                .foregroundStyle(.red)
            Text("\(said) \(problem.suggestion)")
                .foregroundStyle(.secondary)
            ForEach(corrections(for: problem), id: \.target) { correction in
                let key = draftKey(session, row, correction.target)
                HStack {
                    if problem.alternative != nil { Text(correction.label) }
                    TextField(
                        "New value",
                        text: Binding(get: { drafts[key] ?? correction.current }, set: { drafts[key] = $0 })
                    )
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 200)
                    .focused($focus, equals: .correction(key))
                    .onSubmit { correct(row: row, correction) }
                    .accessibilityLabel("New value for “\(correction.label)”, row \(row)")
                    .accessibilityIdentifier("import.correction.\(row).\(correction.target)")
                    Button("Apply") { correct(row: row, correction) }
                        .disabled(drafts[key] == nil)
                        .accessibilityIdentifier("import.apply.\(row).\(correction.target)")
                }
            }
        }
        .font(.caption)
    }

    // MARK: - Step 5: confirm

    private func confirmStep(_ session: ImportSession) -> some View {
        let totals = session.totals(rows)
        return ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack(alignment: .top, spacing: 24) {
                    Figure(label: "Spools to create", value: "\(totals.spools)")
                    Figure(label: "Total original weight", value: totals.original.formatted)
                    Figure(label: "Filament left", value: totals.remaining.formatted)
                }
                HStack(alignment: .top, spacing: 24) {
                    Figure(label: "Possible duplicates", value: "\(totals.duplicateRows)")
                    Figure(label: "Rows with errors", value: "\(totals.invalidRows)")
                    Figure(label: "Missing required info", value: "\(totals.missingRows)", caption: "Rows")
                    Figure(label: "Columns to decide", value: "\(session.unresolvedColumns.count)")
                    Figure(label: "Values to check", value: "\(totals.warningRows)", caption: "Rows with warnings")
                    Figure(label: "Not imported", value: "\(totals.skippedRows)", caption: "Totals, left out")
                }
                if !session.guessedColumns.isEmpty {
                    let names = session.guessedColumns.map {
                        "“\(session.title(of: $0))” as \(session.field(of: $0)?.title ?? "")"
                    }
                    Text("Guessed columns, go back if any is wrong: \(names.formatted(.list(type: .and))).")
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("import.guessed")
                }
                if totals.warningRows > 0 || totals.invalidRows > 0 {
                    Text("Go back to the preview to read each row’s message. Every error can be fixed there.")
                        .foregroundStyle(.secondary)
                }
                if !session.conversionWarnings.isEmpty {
                    conversionWarnings(session)
                        .accessibilityIdentifier("import.layout.warnings")
                }
                if let notice = session.reimportNotice(rows) {
                    Label(notice, systemImage: "info.circle")
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("import.layout.reimport")
                }
                if session.isUnreadableSpoolLayout { unreadableLayoutNotice }
                Divider()
                if session.isUnreadableSpoolLayout {
                    Toggle(
                        "Read it as an ordinary table anyway",
                        isOn: binding(\.acknowledgedOrdinaryTable, default: false)
                    )
                    .accessibilityIdentifier("import.acknowledgeLayout")
                }
                if totals.duplicateRows > 0 {
                    Toggle(
                        "Also import the possible duplicates",
                        isOn: binding(\.includeDuplicates, default: false)
                    )
                    .accessibilityIdentifier("import.includeDuplicates")
                }
                if totals.assumedFull > 0 {
                    Toggle(
                        "\(totals.assumedFull) spool\(totals.assumedFull == 1 ? "" : "s") will be imported as full because nothing says how much is left",
                        isOn: binding(\.acknowledgedFullSpools, default: false)
                    )
                    .accessibilityIdentifier("import.acknowledgeFull")
                }
                if totals.assumedSize > 0 {
                    Toggle(
                        "\(totals.assumedSize) spool\(totals.assumedSize == 1 ? " does" : "s do") not say how big the spool was: record \(totals.assumedSize == 1 ? "it" : "them") as \(session.defaultOriginalWeight.formatted) full",
                        isOn: binding(\.acknowledgedSpoolSize, default: false)
                    )
                    .accessibilityIdentifier("import.acknowledgeSize")
                }
                if totals.invalidRows > 0 {
                    Toggle(
                        "Skip \(totals.invalidRows) row\(totals.invalidRows == 1 ? " that has" : "s that have") errors",
                        isOn: binding(\.acknowledgedInvalidRows, default: false)
                    )
                    .accessibilityIdentifier("import.acknowledgeInvalid")
                }
                Text(
                    model.isDemo
                        ? "Demo mode: nothing is saved."
                        : "A backup is made first, and you can undo the import in Settings."
                )
                .foregroundStyle(.secondary)
                if !model.isDemo { saveChoices(session) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(20)
        }
    }

    /// Offered only here, once every answer (including the unit) is final.
    private func saveChoices(_ session: ImportSession) -> some View {
        HStack {
            Button("Save These Choices…") {
                profileName = appliedProfile ?? ""
                savingProfile = true
            }
            .disabled(!session.checkBlockers().isEmpty || session.headings.count(where: { !$0.isEmpty }) < 2)
            .help("Saved choices need column headings.")
            .popover(isPresented: $savingProfile) {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Name these choices, to reuse them on a sheet like this one.")
                    TextField("My filament list", text: $profileName)
                        .accessibilityLabel("Name for these choices")
                        .onSubmit { saveProfile() }
                    HStack {
                        Spacer()
                        Button("Save") { saveProfile() }
                            .disabled(profileName.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                }
                .frame(width: 280)
                .padding(16)
            }
            if let savedProfile {
                Label("Saved as “\(savedProfile)”", systemImage: "checkmark").foregroundStyle(.secondary)
            }
        }
    }

    private func saveProfile() {
        let name = profileName.trimmingCharacters(in: .whitespaces)
        guard !model.isDemo, !name.isEmpty, let session else { return }
        savingProfile = false
        do {
            try ImportProfiles.save(session.profile(named: name), to: profilesURL)
            profiles = ImportProfiles.load(from: profilesURL)
            savedProfile = name
        } catch {
            model.alert = error.localizedDescription
        }
    }

    // MARK: - Import

    private func runImport() {
        guard !isImporting, let session, session.importBlockers(rows).isEmpty else { return }
        isImporting = true
        let chosen = session.rowsToImport(rows)
        let spools = chosen.flatMap(\.spools)
        let ids = Set(chosen.map(\.id))
        let result = Outcome(
            spools: spools.count, remaining: session.totals(rows).remaining,
            left: rows.filter { !ids.contains($0.id) }.map { row in
                let reason =
                    row.skipped?.explanation
                    ?? (row.errors.isEmpty ? "Possible duplicate of a spool you already had." : row.errors.joined(separator: " "))
                return (row.id, row.summary, reason)
            })
        let name = session.fileName
        let backups = model.paths.backups
        let isDemo = model.isDemo
        Task {
            let saved = await model.perform { store in
                // A restore point from just before the import.
                if !isDemo {
                    let stamp = InventoryStore.timestamp(Date())
                    try await store.backup(
                        to: backups.appendingPathComponent(
                            "SmartSpool-before-import-\(stamp).\(InventoryStore.backupExtension)"))
                }
                try await store.importSpools(spools, fileName: name)
            }
            if saved {
                model.section = .library
                model.notice = "Imported \(spools.count) spools. You can undo this import in Settings."
                outcome = result
                step = .summary
            }
            isImporting = false
        }
    }

    // MARK: - Step 6: summary

    @ViewBuilder private var summaryStep: some View {
        if let outcome {
            VStack(alignment: .leading, spacing: 0) {
                VStack(alignment: .leading, spacing: 10) {
                    Label(
                        "\(outcome.spools) spool\(outcome.spools == 1 ? "" : "s") imported, \(outcome.remaining.formatted) of filament left",
                        systemImage: "checkmark.circle.fill"
                    )
                    .font(.headline)
                    Text("To undo: Settings ▸ Spreadsheets and export ▸ Undo. Spools you have used since are kept.")
                    if !outcome.left.isEmpty {
                        Text("\(outcome.left.count) row\(outcome.left.count == 1 ? " was" : "s were") not imported:")
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(20)
                if !outcome.left.isEmpty {
                    Divider()
                    List(outcome.left, id: \.row) { item in
                        HStack(alignment: .firstTextBaseline, spacing: 10) {
                            Text("\(item.row)").monospacedDigit().foregroundStyle(.secondary)
                                .frame(width: 40, alignment: .trailing)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.text)
                                Text(item.reason).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                } else {
                    Spacer()
                }
            }
        }
    }
}

/// The worksheet as it is, every row and column, with a menu above each column that says what it holds.
/// Only the rows and columns in view are built.
private struct SourceGrid: View {
    static let columnWidth: CGFloat = 180
    private static let numberWidth: CGFloat = 92
    private static let rowHeight: CGFloat = 24

    let session: ImportSession
    let skips: [Int: SkipReason]
    let columnCount: Int
    @Binding var position: ScrollPosition
    let reshape: ((inout ImportSession) -> Void) -> Void

    @State private var inView = 0..<8

    private var shown: Range<Int> { inView.clamped(to: 0..<columnCount) }
    private var width: CGFloat { Self.numberWidth + CGFloat(columnCount) * Self.columnWidth }

    var body: some View {
        ScrollView([.horizontal, .vertical]) {
            LazyVStack(alignment: .leading, spacing: 0, pinnedViews: .sectionHeaders) {
                Section {
                    ForEach(session.sheet.rows.indices, id: \.self) { row($0) }
                } header: {
                    header
                }
            }
            .frame(width: width, alignment: .leading)
        }
        .defaultScrollAnchor(.topLeading)
        .scrollPosition($position)
        .onScrollGeometryChange(for: Range<Int>.self) { geometry in
            let first = max(0, Int((geometry.visibleRect.minX - Self.numberWidth) / Self.columnWidth))
            return first..<(first + Int(geometry.containerSize.width / Self.columnWidth) + 3)
        } action: { _, columns in
            inView = columns
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Spreadsheet contents")
        .accessibilityIdentifier("import.grid")
    }

    /// The row numbers stay at the left edge while the columns scroll beneath them.
    private func pinned(_ content: some View, height: CGFloat, alignment: Alignment = .leading) -> some View {
        content
            .padding(.leading, 12)
            .frame(width: Self.numberWidth, height: height, alignment: alignment)
            .background(Color(nsColor: .windowBackgroundColor))
            .visualEffect { view, proxy in
                view.offset(x: max(0, -proxy.frame(in: .scrollView).minX))
            }
            .zIndex(1)
    }

    /// Stands in for the columns scrolled past.
    private var leading: some View {
        Color.clear.frame(width: CGFloat(shown.lowerBound) * Self.columnWidth, height: 1)
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 0) {
            pinned(Text("Row").foregroundStyle(.secondary), height: 92, alignment: .topLeading)
            leading
            ForEach(shown, id: \.self) { column in
                columnHeader(column)
                    .padding(.horizontal, 6)
                    .frame(width: Self.columnWidth, alignment: .leading)
            }
        }
        .padding(.vertical, 6)
        .frame(width: width, height: 104, alignment: .topLeading)
        .background(Color(nsColor: .windowBackgroundColor))
        .overlay(alignment: .bottom) { Divider() }
    }

    @ViewBuilder private func columnHeader(_ column: Int) -> some View {
        if session.columns.indices.contains(column) {
            let analysis = session.columns[column]
            let status = session.status(of: column)
            let title = session.title(of: column)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).fontWeight(.semibold).lineLimit(1).help(title)
                Picker(
                    "What is “\(title)”?",
                    selection: Binding<String>(
                        get: { status == .unresolved ? "" : session.field(of: column)?.rawValue ?? "-" },
                        set: { value in
                            guard !value.isEmpty else { return }
                            reshape { $0.choose(SpreadsheetField(rawValue: value), for: column) }
                        })
                ) {
                    if status == .unresolved { Text("Choose…").tag("") }
                    if !analysis.candidates.isEmpty {
                        Section("Most likely") {
                            ForEach(analysis.candidates) { Text($0.title).tag($0.rawValue) }
                        }
                    }
                    Section {
                        Text("Don't import").tag("-")
                        ForEach(SpreadsheetField.allCases.filter { !analysis.candidates.contains($0) }) {
                            Text($0.title).tag($0.rawValue)
                        }
                    }
                }
                .labelsHidden()
                .accessibilityLabel("What is “\(title)”?")
                .accessibilityIdentifier("import.column.\(column)")
                statusLabel(status)
                    .font(.caption)
                    .lineLimit(1)
                    .help(analysis.reason ?? "")
                    .accessibilityIdentifier("import.status.\(column)")
                if session.field(of: column)?.isWeight == true {
                    Picker(
                        "Unit of “\(title)”",
                        selection: Binding(
                            get: { session.unitOverride(of: column) },
                            set: { unit in reshape { $0.setUnit(unit, for: column) } })
                    ) {
                        Text("Unit: automatic").tag(WeightUnit?.none)
                        ForEach(WeightUnit.allCases, id: \.self) {
                            Text("Unit: \($0.rawValue)").tag(WeightUnit?.some($0))
                        }
                    }
                    .labelsHidden()
                    .controlSize(.small)
                    .accessibilityLabel("Unit of “\(title)”")
                    .accessibilityIdentifier("import.columnUnit.\(column)")
                }
            }
        } else {
            Text("Column \(column + 1)").foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private func statusLabel(_ status: ColumnStatus) -> some View {
        switch status {
        case .reliable: Label("Matched", systemImage: "checkmark.circle").foregroundStyle(.secondary)
        case .suggested: Label("Suggested, check this", systemImage: "questionmark.circle")
        case .unresolved:
            Label("Needs your answer", systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange).fontWeight(.semibold)
        case .chosen: Label("Your choice", systemImage: "checkmark.circle.fill").foregroundStyle(.secondary)
        case .ignored: Label("Not imported", systemImage: "minus.circle").foregroundStyle(.secondary)
        }
    }

    private func row(_ index: Int) -> some View {
        let cells = session.sheet.rows[index]
        let number = index + 1
        let isHeading = index == session.headerRow
        let isRead = session.isRead(row: number, skips: skips)
        return HStack(spacing: 0) {
            pinned(rowNumber(number, isRead: isRead), height: Self.rowHeight - 1)
            leading
            ForEach(shown, id: \.self) { column in
                let value = column < cells.count ? cells[column] : ""
                Text(display(value))
                    .lineLimit(1)
                    .fontWeight(isHeading ? .semibold : .regular)
                    .foregroundStyle(isHeading || isRead ? .primary : .secondary)
                    .help(display(value))
                    .padding(.horizontal, 6)
                    .frame(width: Self.columnWidth, alignment: .leading)
            }
        }
        .frame(width: width, height: Self.rowHeight, alignment: .leading)
        .background(isHeading ? Color.secondary.opacity(0.12) : .clear)
        .overlay(alignment: .bottom) { Divider().opacity(0.5) }
    }

    /// "#UNCALCULATED" is the reader's mark for a formula saved without its result.
    private func display(_ value: String) -> String {
        value == "#UNCALCULATED" ? "(formula without a result)" : value.replacingOccurrences(of: "\n", with: " ")
    }

    @ViewBuilder private func rowNumber(_ number: Int, isRead: Bool) -> some View {
        let index = number - 1
        Group {
            if index > session.headerRow {
                Toggle(
                    isOn: Binding(
                        get: { isRead },
                        set: { on in reshape { $0.setRow(number, imported: on) } })
                ) {
                    Text("\(number)").monospacedDigit()
                }
                .toggleStyle(.checkbox)
                .disabled(session.isOutsideDataRows(number))
                .help(skips[number]?.explanation ?? "Untick to leave this row out.")
                .accessibilityLabel("Import row \(number)")
                .accessibilityIdentifier("import.row.\(number)")
            } else {
                Text(index == session.headerRow ? "\(number) headings" : "\(number)")
                    .monospacedDigit().foregroundStyle(.secondary)
            }
        }
        .contextMenu {
            Button("Column Headings Are on This Row") { reshape { $0.selectHeaderRow(index) } }
            Button("Start the Data at This Row") {
                reshape { $0.setDataRows(first: number, last: $0.lastDataRow) }
            }
            .disabled(index <= session.headerRow)
            Button("End the Data at This Row") {
                reshape { $0.setDataRows(first: $0.firstDataRow, last: number) }
            }
            .disabled(index <= session.headerRow)
        }
    }
}
