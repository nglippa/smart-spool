import Charts
import SmartSpoolKit
import SwiftUI

/// Ranked horizontal bars: the label, the bar and the value read as one row.
struct GroupChart: View {
    var totals: [GroupTotal]
    var empty: String

    var body: some View {
        if totals.isEmpty {
            Text(empty).foregroundStyle(.secondary)
        } else {
            Chart(totals.prefix(8)) { total in
                BarMark(x: .value("Grams", total.grams.value), y: .value("Group", total.name), height: .fixed(14))
                    .foregroundStyle(Color.accentColor)
                    .annotation(position: .trailing) {
                        Text(total.grams.formatted).font(.caption).monospacedDigit()
                    }
                    .accessibilityLabel(total.name)
                    .accessibilityValue(total.grams.formatted)
            }
            .chartYScale(domain: totals.prefix(8).map(\.name))
            .chartXAxis(.hidden)
            .chartXScale(domain: 0...(totals.map(\.grams.value).max() ?? 1) * 1.2)
            .chartYAxis {
                AxisMarks(preset: .extended, position: .leading) { _ in
                    AxisValueLabel(horizontalSpacing: 8)
                }
            }
            .frame(height: CGFloat(min(totals.count, 8)) * 30 + 8)
        }
    }
}

struct TrendChart: View {
    var periods: [PeriodTotal]
    var unit: Calendar.Component

    var body: some View {
        if periods.allSatisfy({ $0.successful == .zero && $0.wasted == .zero }) {
            Text("No consumption recorded in this period.")
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        } else {
            Chart(periods) { period in
                BarMark(x: .value("Period", period.start, unit: unit), y: .value("Grams", period.successful.value))
                    .foregroundStyle(by: .value("Use", "Printed and purged"))
                BarMark(x: .value("Period", period.start, unit: unit), y: .value("Grams", period.wasted.value))
                    .foregroundStyle(by: .value("Use", "Failed or wasted"))
            }
            .chartForegroundStyleScale(["Printed and purged": Color.accentColor, "Failed or wasted": Color.orange])
            .chartYAxisLabel("grams")
        }
    }
}

struct AnalyticsView: View {
    private enum Period: String, CaseIterable, Identifiable {
        case month = "This month"
        case quarter = "90 days"
        case year = "12 months"
        case all = "All time"
        var id: String { rawValue }

        var interval: DateInterval? {
            let calendar = Calendar.current
            let now = Date()
            let end = now.addingTimeInterval(86_400)
            switch self {
            case .month: return calendar.dateInterval(of: .month, for: now)
            case .quarter: return calendar.date(byAdding: .day, value: -90, to: now).map { DateInterval(start: $0, end: end) }
            case .year: return calendar.date(byAdding: .month, value: -12, to: now).map { DateInterval(start: $0, end: end) }
            case .all: return nil
            }
        }
    }

    @Environment(AppModel.self) private var model
    @State private var period = Period.year

    var body: some View {
        let snapshot = model.snapshot
        let entries = snapshot.consumption(in: period.interval)
        let wasted = entries.filter { $0.kind == .printFailed || $0.kind == .waste }
        if snapshot.visibleSpools.isEmpty {
            ContentUnavailableView(
                "Nothing to analyse yet", systemImage: "chart.bar.xaxis",
                description: Text("Add spools and record prints to see where filament goes."))
                .navigationTitle("Analytics")
        } else {
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                    Picker("Period", selection: $period) {
                        ForEach(Period.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .fixedSize()
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 170), spacing: 24, alignment: .top)], spacing: 20) {
                        Figure(label: "Filament used", value: entries.map { -$0.delta }.total().formatted)
                        Figure(label: "Material cost of use", value: snapshot.cost(of: entries).formatted)
                        Figure(
                            label: "Failed and waste", value: wasted.map { -$0.delta }.total().formatted,
                            caption: snapshot.cost(of: wasted).formatted)
                        Figure(
                            label: "Total spent on filament", value: snapshot.totalExpenditure.formatted,
                            caption: "All time")
                        Figure(
                            label: "Remaining inventory value", value: snapshot.inventoryValue.money.formatted,
                            caption: "Today")
                        Figure(
                            label: "Printing time", value: durationText(snapshot.completedPrintSeconds),
                            caption: "Slicer estimates, all completed prints")
                    }
                    Text(
                        "Costs are material only, from each spool's price and original weight. "
                            + "Electricity, wear and labour are not included."
                    )
                    .font(.caption).foregroundStyle(.secondary)
                    Divider()
                    VStack(alignment: .leading, spacing: 8) {
                        SectionTitle("Consumption over time")
                        TrendChart(periods: snapshot.consumptionOverTime(by: .month, count: 12), unit: .month)
                            .frame(height: 220)
                    }
                    Divider()
                    ViewThatFits(in: .horizontal) {
                        HStack(alignment: .top, spacing: 32) {
                            byMaterial.frame(minWidth: 280, maxWidth: .infinity)
                            byMaker.frame(minWidth: 280, maxWidth: .infinity)
                        }
                        VStack(alignment: .leading, spacing: 28) {
                            byMaterial
                            byMaker
                        }
                    }
            }
            .padding(24)
            .frame(maxWidth: 1100, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .navigationTitle("Analytics")
        }
    }

    private var byMaterial: some View {
        let totals = model.snapshot.consumptionByMaterial(in: period.interval)
        return VStack(alignment: .leading, spacing: 8) {
            SectionTitle("Used by material")
            GroupChart(totals: totals, empty: "Nothing used in this period.")
            if let top = totals.max(by: { $0.count < $1.count }) {
                Text("Most often used: \(top.name), \(top.count) time\(top.count == 1 ? "" : "s").")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var byMaker: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionTitle("Used by manufacturer")
            GroupChart(
                totals: model.snapshot.consumptionByManufacturer(in: period.interval),
                empty: "Nothing used in this period.")
        }
    }
}
