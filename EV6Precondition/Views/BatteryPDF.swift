import Charts
import PreconditionKit
import SwiftUI

/// The battery report as an A4 PDF, laid out like a spec sheet, to keep or send to a buyer.
@MainActor
enum BatteryPDF {
    static let caveat = "This report is built from data the battery management system shares over the OBD port, read with a consumer adapter. It is not an official battery health certificate or a manufacturer's capacity test; for that, ask a dealer. Capacity is estimated from the pack's size and its reported state of health."

    /// `demo`: read from the demo car, so every page is stamped as simulated.
    static func make(_ analysis: BatteryAnalysis, history: [HealthPoint], car: String, miles: Bool, demo: Bool = false) -> URL? {
        // Each section starts a new page; its cards then flow onto as many pages as they need.
        var summary: [AnyView] = [AnyView(GradeCard(analysis: analysis, car: car)), AnyView(ChecksCard(checks: analysis.checks))]
        if !analysis.report.findings.isEmpty { summary.append(AnyView(FindingsCard(findings: analysis.report.findings))) }
        var sections = [summary]
        if analysis.cellCount > 1 {
            var cells = [AnyView(Card("Cells (\(analysis.cellCount))") { CellsSection(analysis: analysis) })]
            // Only packs made of whole six-cell modules have a module map.
            if !analysis.modules.isEmpty {
                cells.append(AnyView(Card("Modules") { ModuleGrid(modules: analysis.modules, mean: analysis.meanVolts ?? 0) }))
            }
            sections.append(cells)
        }
        var details: [AnyView] = [AnyView(Card("Pack") { PackRows(analysis: analysis) })]
        if analysis.report.tyrePressuresPsi.contains(where: { $0 != nil }) {
            details.append(AnyView(Card("Tyres") { TyreGrid(pressures: analysis.report.tyrePressuresPsi, temps: analysis.report.tyreTempsC) }))
        }
        if history.filter({ $0.sohPercent != nil }).count >= 2 {
            details.append(AnyView(Card("History") { HealthHistory(history: history) }))
        }
        sections.append(details)

        return ReportPDF.write(title: "Battery report", fileName: "battery report", car: car, date: analysis.report.takenAt, caveat: caveat, sections: sections, demo: demo)
    }
}

private struct FindingsCard: View {
    let findings: [String]

    var body: some View {
        Card("In short") {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(findings, id: \.self) { Text("• " + $0).font(.system(size: 11)) }
            }
        }
    }
}
