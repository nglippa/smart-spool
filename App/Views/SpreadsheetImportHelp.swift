import SmartSpoolKit
import SwiftUI

/// What a spreadsheet can look like, with templates to start from.
struct SpreadsheetImportHelp: View {
    @Environment(AppModel.self) private var model

    /// Brand, material, color, amount left and price from the example file.
    private static let exampleColumns = [0, 1, 2, 4, 6]

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Your headings do not need to match exactly, and you can match any column by hand.")

            VStack(alignment: .leading, spacing: 6) {
                SectionTitle("Example")
                Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 4) {
                    GridRow {
                        ForEach(Self.exampleColumns, id: \.self) {
                            Text(ImportTemplates.headings[$0]).fontWeight(.semibold)
                        }
                    }
                    Divider().gridCellUnsizedAxes(.horizontal)
                    ForEach(ImportTemplates.sampleRows.indices, id: \.self) { row in
                        GridRow {
                            ForEach(Self.exampleColumns, id: \.self) { Text(ImportTemplates.sampleRows[row][$0]) }
                        }
                    }
                }
                .font(.callout)
            }

            FlowLayout {
                Button("Save Blank Template (CSV)") { model.saveImportTemplate(sample: false, excel: false) }
                Button("Save Blank Template (Excel)") { model.saveImportTemplate(sample: false, excel: true) }
                Button("Save Example (CSV)") { model.saveImportTemplate(sample: true, excel: false) }
                Button("Save Example (Excel)") { model.saveImportTemplate(sample: true, excel: true) }
            }

            VStack(alignment: .leading, spacing: 4) {
                SectionTitle("What is needed")
                Text("Required: the material, such as PLA or PETG (or a product name that contains it).")
                Text(
                    "Optional: brand, color, amount left, full spool size, empty reel weight, price, dates, location, quantity, notes and more."
                )
                Text("Weights can be in grams (g), kilograms (kg), pounds (lb) or ounces (oz). Amount left can also be a percentage (%).")
            }

            VStack(alignment: .leading, spacing: 4) {
                SectionTitle("Supported layouts and limitations")
                Text("One table on each worksheet, with one row per spool (or a quantity column). Only one worksheet is imported at a time.")
                Text("Headings go in a single row. Titles above it, section headings and total lines are left out.")
                Text("Not supported: merged cells, two tables side by side, headings spread over two rows, and formulas that pull from other worksheets or files (only a saved result can be read).")
                Text("Pasting: copy the cells in your spreadsheet, headings included, then choose Paste From Spreadsheet (⌘V) on the first step. Only the values arrive, not formatting or other worksheets.")
            }

            VStack(alignment: .leading, spacing: 4) {
                SectionTitle("Getting a file")
                Text("Google Sheets: File ▸ Download ▸ Microsoft Excel (.xlsx) or Comma-separated values (.csv).")
                Text("Excel: File ▸ Save As, then choose Excel Workbook (.xlsx) or CSV.")
                Text("Numbers: File ▸ Export To ▸ Excel or CSV.")
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// The same help, from a later step.
struct HelpButton: View {
    @Environment(AppModel.self) private var model
    @State private var isShown = false

    var body: some View {
        Button("Formatting Help") { isShown = true }
            .popover(isPresented: $isShown) {
                ScrollView {
                    SpreadsheetImportHelp().padding(16)
                }
                .frame(width: 520, height: 420)
                .environment(model)
            }
    }
}
