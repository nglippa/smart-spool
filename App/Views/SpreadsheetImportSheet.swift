import SmartSpoolKit
import SwiftUI

/// The import window, one question at a time. Matching, validation and totals all come from
/// `ImportSession`; nothing is written until the Import button.
struct SpreadsheetImportSheet: View {
    /// `nil` starts by asking for the file.
    let url: URL?

    private enum Step: Int {
        case file, table, columns, check, preview, confirm, summary

        var title: String {
            switch self {
            case .file: "Choose your spreadsheet"
            case .table: "Find the table"
            case .columns: "Match your columns"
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
    @State private var drafts: [String: String] = [:]
    @State private var problemsOnly = false

    @State private var profiles: [ImportProfile] = []
    @State private var appliedProfile: String?
    @State private var profileName = ""
    @State private var savingProfile = false
    @State private var savedProfile: String?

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
                Text("Step \(step.rawValue + 1) of 6").font(.callout).foregroundStyle(.secondary).monospacedDigit()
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
            case .columns: columnsStep(session)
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
        case .table: return !session.columns.isEmpty
        case .columns: return session.columnBlockers().isEmpty
        case .check:
            return session.checkBlockers().isEmpty && originalProblem == nil
                && emptyProblem == nil && currencyProblem(session) == nil
        case .preview, .confirm, .summary: return true
        }
    }

    /// Why the main button is unavailable, in a sentence.
    private var blockerText: String {
        guard let session else { return "" }
        switch step {
        case .columns:
            let names = session.unresolvedColumns.map { "“\(session.title(of: $0))”" }
            return names.isEmpty
                ? "" : "To continue, say what \(names.formatted(.list(type: .and))) \(names.count == 1 ? "is" : "are")."
        case .check:
            if session.unitNeedsConfirmation { return "To continue, say what the weights are measured in." }
            return originalProblem ?? emptyProblem ?? currencyProblem(session) ?? ""
        case .confirm:
            return session.importBlockers(rows).map { blocker in
                switch blocker {
                case .unresolvedColumns: "Some columns still need an answer."
                case .unconfirmedUnit: "The weight unit is not confirmed."
                case .nothingToImport: "There is nothing to import."
                case .unacknowledgedFullSpools, .unacknowledgedInvalidRows: "Tick the boxes above to continue."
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
    }

    // MARK: - Session changes

    private func change(_ body: (inout ImportSession) -> Void) {
        guard var changed = session else { return }
        body(&changed)
        session = changed
        if step == .preview || step == .confirm { refreshRows() }
    }

    /// For changes to the table or its columns.
    private func reshape(_ body: (inout ImportSession) -> Void) {
        savedProfile = nil
        change(body)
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
                        Button("Choose File…") {
                            if let picked = model.pickSpreadsheet() { Task { await load(picked) } }
                        }
                        .accessibilityIdentifier("import.chooseFile")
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
                    Text("Current file: \(session.fileName). Press Continue to keep it, or choose another.")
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
        readingID += 1
        let id = readingID
        isReading = true
        failure = nil
        let currency = model.snapshot.settings.currency
        do {
            let loaded = try await Task.detached {
                ImportSession(
                    fileName: url.lastPathComponent, sheets: try SpreadsheetReader.read(url: url), currency: currency)
            }.value
            guard id == readingID else { return }
            isReading = false
            guard loaded.sheets.contains(where: { !$0.rows.isEmpty }) else {
                session = nil
                failure = "“\(url.lastPathComponent)” has no rows."
                return
            }
            session = loaded
            rows = []
            drafts = [:]
            originalText = ""
            emptyText = ""
            appliedProfile = nil
            savedProfile = nil
            step = .table
        } catch {
            guard id == readingID else { return }
            isReading = false
            session = nil
            failure = error.localizedDescription
        }
    }

    // MARK: - Step 2: table

    private func tableStep(_ session: ImportSession) -> some View {
        let all = session.sheet.rows
        let start = max(0, session.headerRow - 5)
        let shown = Array(all.indices.dropFirst(start).prefix(8))
        let width = min(30, shown.map { all[$0].count }.max() ?? 0)
        return VStack(alignment: .leading, spacing: 12) {
            Text("Check that the column headings are marked correctly. Usually there is nothing to change.")
            HStack(spacing: 24) {
                if session.sheets.count > 1 {
                    Picker(
                        "Worksheet",
                        selection: Binding(
                            get: { session.sheetIndex }, set: { index in reshape { $0.selectSheet(index) } })
                    ) {
                        ForEach(session.sheets.indices, id: \.self) { Text(session.sheets[$0].name).tag($0) }
                    }
                    .fixedSize()
                    .accessibilityIdentifier("import.worksheet")
                }
                Picker(
                    "Column headings are on",
                    selection: Binding(
                        get: { session.headerRow }, set: { row in reshape { $0.selectHeaderRow(row) } })
                ) {
                    Text("No headings").tag(-1)
                    ForEach(0..<max(min(30, all.count), session.headerRow + 1), id: \.self) {
                        Text("Row \($0 + 1)").tag($0)
                    }
                }
                .fixedSize()
                .accessibilityIdentifier("import.headingRow")
            }
            if session.columns.isEmpty {
                Text("This worksheet is empty. Choose another one.").foregroundStyle(.secondary)
            }
            ScrollView([.horizontal, .vertical]) {
                Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 6) {
                    ForEach(shown, id: \.self) { index in
                        let isHeading = index == session.headerRow
                        GridRow {
                            Text(isHeading ? "\(index + 1)  headings" : "\(index + 1)")
                                .monospacedDigit().foregroundStyle(.secondary).gridColumnAlignment(.trailing)
                            ForEach(0..<width, id: \.self) { column in
                                Text(column < all[index].count ? all[index][column] : "")
                                    .lineLimit(1)
                                    .fontWeight(isHeading ? .semibold : .regular)
                                    .foregroundStyle(index < session.headerRow ? .secondary : .primary)
                                    .frame(maxWidth: 160, alignment: .leading)
                            }
                        }
                        if isHeading { Divider().gridCellUnsizedAxes(.horizontal) }
                    }
                }
                .padding(.vertical, 4)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .padding(20)
    }

    // MARK: - Step 3: columns

    private func columnsStep(_ session: ImportSession) -> some View {
        // Ordered by how the column was first read, so rows stay put while being answered.
        let order = session.columns.indices.sorted {
            (session.columns[$0].confidence == .ambiguous ? 0 : 1, $0)
                < (session.columns[$1].confidence == .ambiguous ? 0 : 1, $1)
        }
        let matches = profiles.filter(session.matches)
        return VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .firstTextBaseline) {
                    Text(
                        "Only the material is required: a column for it, a product name that contains it (such as “PLA Basic”), or one material typed for all rows on the next step. Everything else is optional."
                    )
                    .fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    HelpButton()
                }
                if session.column(for: .material) == nil {
                    Label(
                        "No column is matched to Material yet. Pick one below, or type a material on the next step.",
                        systemImage: "info.circle"
                    )
                    .font(.callout).foregroundStyle(.secondary)
                }
                ForEach(matches) { profile in
                    HStack {
                        if appliedProfile == profile.name {
                            Label("Using your saved choices “\(profile.name)”", systemImage: "checkmark")
                                .foregroundStyle(.secondary)
                        } else {
                            Text("These headings match choices you saved earlier.").foregroundStyle(.secondary)
                            Button("Use “\(profile.name)”") { apply(profile) }
                        }
                    }
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
            Divider()
            List(order, id: \.self) { columnRow(session, $0) }
        }
    }

    private func columnRow(_ session: ImportSession, _ column: Int) -> some View {
        let analysis = session.columns[column]
        let status = session.status(of: column)
        let title = session.title(of: column)
        return HStack(alignment: .firstTextBaseline, spacing: 16) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).fontWeight(.semibold)
                Text(analysis.samples.isEmpty ? "No values" : analysis.samples.joined(separator: ", "))
                    .foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail)
                if let reason = analysis.reason, status != .chosen {
                    Text(reason).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Picker(
                "What is “\(title)”?",
                selection: Binding<String>(
                    get: { status == .unresolved ? "" : session.field(of: column)?.rawValue ?? "-" },
                    set: { value in
                        guard !value.isEmpty else { return }
                        appliedProfile = nil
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
            .frame(width: 210)
            .accessibilityLabel("What is “\(title)”?")
            .accessibilityIdentifier("import.column.\(column)")
            statusLabel(status)
                .frame(width: 180, alignment: .leading)
                .accessibilityIdentifier("import.status.\(column)")
        }
        .padding(.vertical, 4)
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

    private func apply(_ profile: ImportProfile) {
        reshape { $0.apply(profile) }
        guard let session else { return }
        appliedProfile = profile.name
        originalText = UserInput.text(session.defaultOriginalWeight)
        emptyText = UserInput.text(session.defaultEmptyWeight)
    }

    // MARK: - Step 4: check

    private static let weightFields: [SpreadsheetField] = [
        .originalWeight, .remainingWeight, .usedWeight, .grossWeight, .emptyWeight,
    ]

    private var originalProblem: String? {
        guard let value = UserInput.number(originalText), value >= 20, value <= 100_000 else {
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
                question("Full spool size (grams)", note: "Used when a row does not say how big the spool was.") {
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

    // MARK: - Step 5: preview

    private func draftKey(_ session: ImportSession, _ row: Int, _ column: Int) -> String {
        "\(session.sheetIndex):\(row):\(column)"
    }

    private func correct(row: Int, column: Int) {
        guard let session else { return }
        let key = draftKey(session, row, column)
        guard let value = drafts[key] else { return }
        drafts[key] = nil
        focus = nil
        change { $0.correct(row: row, column: column, to: value) }
    }

    /// Typed corrections are not thrown away just because Return was never pressed.
    private func applyDrafts() {
        guard var changed = session, !drafts.isEmpty else { return }
        for row in rows {
            for problem in row.problems {
                guard let column = problem.column,
                    let value = drafts[draftKey(changed, row.id, column)], value != problem.value
                else { continue }
                changed.correct(row: row.id, column: column, to: value)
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
            HStack {
                Text(
                    invalid == 0
                        ? "Row numbers match your spreadsheet."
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
                if row.skipped != nil || session.isIncluded(row: row.id) {
                    Toggle(
                        "Import this row anyway",
                        isOn: Binding(
                            get: { session.isIncluded(row: row.id) },
                            set: { on in change { $0.include(row: row.id, on) } })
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
        VStack(alignment: .leading, spacing: 3) {
            Label("Row \(row), “\(problem.columnName)”: \(problem.reason)", systemImage: "xmark.octagon.fill")
                .foregroundStyle(.red)
            Text(
                "\(problem.value.isEmpty ? "The cell is empty." : "It says “\(problem.value)”.") \(problem.suggestion)"
            )
            .foregroundStyle(.secondary)
            if let column = problem.column {
                let key = draftKey(session, row, column)
                HStack {
                    TextField(
                        "New value",
                        text: Binding(get: { drafts[key] ?? problem.value }, set: { drafts[key] = $0 })
                    )
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 200)
                    .focused($focus, equals: .correction(key))
                    .onSubmit { correct(row: row, column: column) }
                    .accessibilityLabel("New value for “\(problem.columnName)”, row \(row)")
                    .accessibilityIdentifier("import.correction.\(row).\(column)")
                    Button("Apply") { correct(row: row, column: column) }
                        .disabled(drafts[key] == nil)
                        .accessibilityIdentifier("import.apply.\(row).\(column)")
                }
            }
        }
        .font(.caption)
    }

    // MARK: - Step 6: confirm

    private func confirmStep(_ session: ImportSession) -> some View {
        let totals = session.totals(rows)
        return ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack(alignment: .top, spacing: 24) {
                    Figure(label: "Spools", value: "\(totals.spools)")
                    Figure(label: "Filament left", value: totals.remaining.formatted)
                    Figure(label: "Rows with errors", value: "\(totals.invalidRows)")
                    Figure(label: "Possible duplicates", value: "\(totals.duplicateRows)")
                    Figure(label: "Not spools", value: "\(totals.skippedRows)", caption: "Totals, headings")
                }
                Divider()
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
            .disabled(!session.checkBlockers().isEmpty)
            .popover(isPresented: $savingProfile) {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Name these choices, to reuse them next time the headings are the same.")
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

    // MARK: - Step 7: summary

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
