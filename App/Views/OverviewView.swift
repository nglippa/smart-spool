import Charts
import SmartSpoolKit
import SwiftUI

struct OverviewView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let snapshot = model.snapshot
        let month = Calendar.current.dateInterval(of: .month, for: Date())
        let used = snapshot.consumption(in: month)
        let value = snapshot.inventoryValue
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                if snapshot.visibleSpools.isEmpty {
                    welcome
                } else {
                    HStack {
                        Button("Add Spool", systemImage: "plus") { model.sheet = .addSpool }
                            .buttonStyle(.borderedProminent)
                        Button("Import G-code…", systemImage: "square.and.arrow.down") { model.chooseSliceFiles() }
                        Button("Record Print…", systemImage: "checkmark.circle") { model.sheet = .recordPrint }
                    }
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 24, alignment: .top)], spacing: 20) {
                        Figure(label: "Active spools", value: "\(snapshot.activeSpoolCount)")
                        Figure(label: "Filament on hand", value: snapshot.totalRemaining.formatted)
                        Figure(
                            label: "Inventory value", value: value.money.formatted,
                            caption: value.unpriced > 0 ? "\(value.unpriced) without a price" : "Material only")
                        Figure(label: "Used this month", value: used.map { -$0.delta }.total().formatted)
                        Figure(
                            label: "Material cost this month", value: snapshot.cost(of: used).formatted,
                            caption: used.contains { $0.basis == .estimated } ? "Includes estimates" : nil)
                    }
                    Divider()
                    ViewThatFits(in: .horizontal) {
                        HStack(alignment: .top, spacing: 32) {
                            lowStock.frame(minWidth: 280, maxWidth: .infinity)
                            recentPrints.frame(minWidth: 280, maxWidth: .infinity)
                        }
                        VStack(alignment: .leading, spacing: 28) {
                            lowStock
                            recentPrints
                        }
                    }
                    Divider()
                    ViewThatFits(in: .horizontal) {
                        HStack(alignment: .top, spacing: 32) {
                            materials.frame(minWidth: 280, maxWidth: .infinity)
                            trend.frame(minWidth: 280, maxWidth: .infinity)
                        }
                        VStack(alignment: .leading, spacing: 28) {
                            materials
                            trend
                        }
                    }
                }
            }
            .padding(24)
            .frame(maxWidth: 1100, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .navigationTitle("Overview")
    }

    private var welcome: some View {
        ContentUnavailableView {
            Label("Welcome to SmartSpool", systemImage: "circle.circle")
        } description: {
            Text("Every spool. Every print. Every gram.\nStart with your spreadsheet, or add your first spool.")
        } actions: {
            Button("Import Spreadsheet…") { model.chooseSpreadsheet() }.buttonStyle(.borderedProminent)
            Button("Add Spool") { model.sheet = .addSpool }
        }
        .frame(maxWidth: .infinity, minHeight: 380)
    }

    private var lowStock: some View {
        let spools = model.snapshot.lowStockSpools
        return VStack(alignment: .leading, spacing: 8) {
            SectionTitle("Running low")
            if spools.isEmpty {
                Text("Nothing is below its warning level.").foregroundStyle(.secondary)
            }
            ForEach(spools.prefix(6)) { spool in
                Button {
                    model.show(spool: spool.id)
                } label: {
                    HStack {
                        Swatch(colorHex: spool.colorHex, size: 14)
                        Text(spool.displayName).lineLimit(1)
                        Spacer()
                        Text(model.snapshot.remaining(spool.id).formatted).monospacedDigit()
                        StatusLabel(status: model.snapshot.status(of: spool)).labelStyle(.iconOnly)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityElement(children: .combine)
                Divider()
            }
            if spools.count > 6 {
                Button("Show all \(spools.count)") { model.section = .library }.buttonStyle(.link)
            }
        }
    }

    private var recentPrints: some View {
        let recent = model.snapshot.executions.sorted {
            ($0.finishedAt ?? $0.createdAt) > ($1.finishedAt ?? $1.createdAt)
        }.prefix(6)
        return VStack(alignment: .leading, spacing: 8) {
            SectionTitle("Recent print jobs")
            if recent.isEmpty {
                Text("Import a sliced file to see it here.").foregroundStyle(.secondary)
            }
            ForEach(recent) { execution in
                Button {
                    model.show(execution: execution.id)
                } label: {
                    HStack {
                        Text(model.snapshot.job(execution.jobID)?.name ?? "Print").lineLimit(1)
                        Spacer()
                        Text(execution.state.title).foregroundStyle(.secondary)
                        Text((execution.finishedAt ?? execution.createdAt).formatted(.dateTime.month().day()))
                            .foregroundStyle(.secondary).monospacedDigit()
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                Divider()
            }
        }
    }

    private var materials: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionTitle("On the shelf by material")
            GroupChart(totals: model.snapshot.inventoryByMaterial, empty: "No filament in stock.")
        }
    }

    private var trend: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionTitle("Consumption, last 6 months")
            TrendChart(periods: model.snapshot.consumptionOverTime(by: .month, count: 6), unit: .month)
                .frame(height: 180)
        }
    }
}
