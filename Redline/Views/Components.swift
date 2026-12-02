import Charts
import SwiftUI
import UIKit

// MARK: - Theme

enum Theme {
    static let bg = Color(red: 0.035, green: 0.04, blue: 0.055)
    static let card = Color.white.opacity(0.055)
    static let cardStroke = Color.white.opacity(0.08)
    static let accent = Color(red: 1.0, green: 0.27, blue: 0.2)
    static let accent2 = Color(red: 1.0, green: 0.58, blue: 0.16)
    static let good = Color(red: 0.25, green: 0.85, blue: 0.55)
    static let warn = Color(red: 1.0, green: 0.76, blue: 0.2)
    static let bad = Color(red: 1.0, green: 0.3, blue: 0.3)
    static let info = Color(red: 0.35, green: 0.65, blue: 1.0)
    static let secondaryText = Color.white.opacity(0.6)

    static let gradient = LinearGradient(colors: [accent, accent2], startPoint: .leading, endPoint: .trailing)

    static func color(_ s: DTCSeverity) -> Color {
        switch s {
        case .low: return info
        case .medium: return warn
        case .high: return accent2
        case .critical: return bad
        }
    }
}

struct CardModifier: ViewModifier {
    var padding: CGFloat = 16
    func body(content: Content) -> some View {
        content
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(Theme.card))
            .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).stroke(Theme.cardStroke, lineWidth: 1))
    }
}

extension View {
    func card(padding: CGFloat = 16) -> some View { modifier(CardModifier(padding: padding)) }

    func screenBackground() -> some View {
        background(
            ZStack {
                Theme.bg
                RadialGradient(colors: [Theme.accent.opacity(0.16), .clear], center: .topTrailing, startRadius: 10, endRadius: 420)
            }
            .ignoresSafeArea()
        )
    }
}

struct SectionTitle: View {
    let title: String
    var systemImage: String?
    var trailing: String?

    var body: some View {
        HStack(spacing: 8) {
            if let systemImage {
                Image(systemName: systemImage).foregroundStyle(Theme.accent2)
            }
            Text(title).font(.headline)
            Spacer()
            if let trailing {
                Text(trailing).font(.subheadline).foregroundStyle(Theme.secondaryText)
            }
        }
        .padding(.horizontal, 4)
    }
}

struct StatusPill: View {
    let text: String
    let color: Color
    var systemImage: String?

    var body: some View {
        HStack(spacing: 6) {
            if let systemImage { Image(systemName: systemImage).font(.caption.weight(.bold)) }
            Text(text).font(.caption.weight(.semibold)).lineLimit(1)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .foregroundStyle(color)
        .background(Capsule().fill(color.opacity(0.15)))
        .overlay(Capsule().stroke(color.opacity(0.35), lineWidth: 1))
    }
}

struct SeverityBadge: View {
    let severity: DTCSeverity
    var body: some View {
        Text(severity.rawValue.uppercased())
            .font(.system(size: 10, weight: .heavy, design: .rounded))
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .foregroundStyle(Theme.color(severity))
            .background(Capsule().fill(Theme.color(severity).opacity(0.16)))
    }
}

struct PrimaryButtonStyle: ButtonStyle {
    var enabled = true
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline)
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 15)
            .background(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(enabled ? AnyShapeStyle(Theme.gradient) : AnyShapeStyle(Color.white.opacity(0.12)))
            )
            .shadow(color: enabled ? Theme.accent.opacity(0.35) : .clear, radius: 12, y: 6)
            .scaleEffect(configuration.isPressed ? 0.98 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

struct SecondaryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 12)
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.white.opacity(configuration.isPressed ? 0.14 : 0.08)))
    }
}

// MARK: - Gauges

struct RingGauge: View {
    let fraction: Double
    var color: Color = Theme.accent
    var lineWidth: CGFloat = 8

    var body: some View {
        ZStack {
            Circle()
                .trim(from: 0, to: 0.75)
                .stroke(Color.white.opacity(0.08), style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                .rotationEffect(.degrees(135))
            Circle()
                .trim(from: 0, to: 0.75 * min(max(fraction, 0), 1))
                .stroke(AngularGradient(colors: [color.opacity(0.6), color], center: .center, startAngle: .degrees(0), endAngle: .degrees(270)),
                        style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                .rotationEffect(.degrees(135))
                .animation(.easeOut(duration: 0.25), value: fraction)
        }
    }
}

struct Sparkline: View {
    let points: [ChartPoint]
    var color: Color = Theme.accent2

    var body: some View {
        Chart(points) { p in
            LineMark(x: .value("t", p.t), y: .value("v", p.v))
                .interpolationMethod(.monotone)
                .foregroundStyle(color)
                .lineStyle(StrokeStyle(lineWidth: 1.6))
        }
        .chartXAxis(.hidden)
        .chartYAxis(.hidden)
        .chartYScale(domain: .automatic(includesZero: false))
    }
}

/// Live data tile: ring gauge + value + sparkline.
struct GaugeTile: View {
    let pid: UInt8
    let reading: PIDReading?
    let points: [ChartPoint]
    let units: UnitSystem

    private var def: PIDDefinition? { PIDRegistry.definition(pid) }

    private var display: (String, String) {
        guard let v = reading?.primary else { return ("—", def.map { Units.convert(0, unit: $0.unit, to: units).1 } ?? "") }
        return Units.display(v, system: units)
    }

    private var fraction: Double {
        guard let r = def?.range, let v = reading?.primaryNumber else { return 0 }
        return (v - r.lowerBound) / (r.upperBound - r.lowerBound)
    }

    private var tint: Color {
        guard let v = reading?.primaryNumber else { return Theme.accent2 }
        switch pid {
        case 0x05: return v > 110 ? Theme.bad : (v < 70 ? Theme.info : Theme.good)
        case 0x06, 0x07, 0x08, 0x09: return abs(v) > 10 ? Theme.warn : Theme.good
        case 0x42: return v < 12.2 ? Theme.bad : (v < 13.2 ? Theme.warn : Theme.good)
        case 0x0C: return v > 6000 ? Theme.bad : Theme.accent2
        default: return Theme.accent2
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(def?.short ?? String(format: "PID %02X", pid))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Theme.secondaryText)
                    .lineLimit(1)
                Spacer()
                if def?.range != nil {
                    RingGauge(fraction: fraction, color: tint, lineWidth: 4).frame(width: 22, height: 22)
                }
            }
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(display.0)
                    .font(.system(size: 30, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
                    .contentTransition(.numericText())
                Text(display.1).font(.caption.weight(.medium)).foregroundStyle(Theme.secondaryText)
            }
            if reading?.values.count ?? 0 > 1, let second = reading?.values[1] {
                let d = Units.display(second, system: units)
                Text("\(second.label): \(d.0) \(d.1)").font(.caption2).foregroundStyle(Theme.secondaryText).lineLimit(1)
            }
            Sparkline(points: Array(points.suffix(60)), color: tint).frame(height: 28)
        }
        .card(padding: 14)
    }
}

// MARK: - Markdown renderer (headings, lists, tables, code, inline styles)

struct MarkdownView: View {
    let text: String

    private enum Block: Hashable {
        case heading(Int, String)
        case bullet(String, Int)
        case numbered(String, String)
        case paragraph(String)
        case table([[String]])
        case code(String)
        case rule
    }

    private var blocks: [Block] {
        var out: [Block] = []
        var para: [String] = []
        var table: [[String]] = []
        var code: [String]?
        func flushPara() { if !para.isEmpty { out.append(.paragraph(para.joined(separator: " "))); para = [] } }
        func flushTable() { if !table.isEmpty { out.append(.table(table)); table = [] } }

        for rawLine in text.components(separatedBy: "\n") {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("```") {
                if let c = code { out.append(.code(c.joined(separator: "\n"))); code = nil } else { flushPara(); flushTable(); code = [] }
                continue
            }
            if code != nil { code?.append(rawLine); continue }
            if line.hasPrefix("|") {
                flushPara()
                let cells = line.trimmingCharacters(in: CharacterSet(charactersIn: "|")).components(separatedBy: "|").map { $0.trimmingCharacters(in: .whitespaces) }
                if cells.allSatisfy({ cell in !cell.isEmpty && cell.allSatisfy { ch in ch == "-" || ch == ":" } }) { continue }
                table.append(cells)
                continue
            } else { flushTable() }
            if line.isEmpty { flushPara(); continue }
            if line == "---" || line == "***" { flushPara(); out.append(.rule); continue }
            if line.hasPrefix("#") {
                flushPara()
                let level = line.prefix(while: { $0 == "#" }).count
                out.append(.heading(level, line.drop(while: { $0 == "#" }).trimmingCharacters(in: .whitespaces)))
                continue
            }
            if line.hasPrefix("- ") || line.hasPrefix("* ") || line.hasPrefix("• ") {
                flushPara()
                let indent = rawLine.prefix(while: { $0 == " " }).count / 2
                out.append(.bullet(String(line.dropFirst(2)), indent))
                continue
            }
            if let dot = line.firstIndex(of: "."), line[..<dot].allSatisfy(\.isNumber), !line[..<dot].isEmpty,
               line.index(after: dot) < line.endIndex, line[line.index(after: dot)] == " " {
                flushPara()
                out.append(.numbered(String(line[..<dot]), String(line[line.index(dot, offsetBy: 2)...])))
                continue
            }
            para.append(line)
        }
        if let c = code { out.append(.code(c.joined(separator: "\n"))) }
        flushPara()
        flushTable()
        return out
    }

    static func inline(_ s: String) -> AttributedString {
        (try? AttributedString(markdown: s, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(s)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
                switch block {
                case .heading(let level, let t):
                    Text(MarkdownView.inline(t))
                        .font(level <= 2 ? .title3.weight(.bold) : .headline)
                        .foregroundStyle(level <= 2 ? Theme.accent2 : .white)
                        .padding(.top, level <= 2 ? 8 : 4)
                case .bullet(let t, let indent):
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text("•").foregroundStyle(Theme.accent2)
                        Text(MarkdownView.inline(t)).fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.leading, CGFloat(indent) * 16)
                case .numbered(let n, let t):
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text("\(n).").foregroundStyle(Theme.accent2).monospacedDigit()
                        Text(MarkdownView.inline(t)).fixedSize(horizontal: false, vertical: true)
                    }
                case .paragraph(let t):
                    Text(MarkdownView.inline(t)).fixedSize(horizontal: false, vertical: true)
                case .code(let t):
                    ScrollView(.horizontal, showsIndicators: false) {
                        Text(t).font(.system(.caption, design: .monospaced)).padding(10)
                    }
                    .background(RoundedRectangle(cornerRadius: 10).fill(Color.black.opacity(0.35)))
                case .table(let rows):
                    ScrollView(.horizontal, showsIndicators: false) {
                        Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 8) {
                            ForEach(Array(rows.enumerated()), id: \.offset) { i, row in
                                GridRow {
                                    ForEach(Array(row.enumerated()), id: \.offset) { _, cell in
                                        Text(MarkdownView.inline(cell))
                                            .font(i == 0 ? .caption.weight(.bold) : .caption)
                                            .foregroundStyle(i == 0 ? Theme.accent2 : .white)
                                    }
                                }
                                if i == 0 { Divider().gridCellUnsizedAxes(.horizontal) }
                            }
                        }
                        .padding(12)
                    }
                    .background(RoundedRectangle(cornerRadius: 12).fill(Color.white.opacity(0.05)))
                case .rule:
                    Divider()
                }
            }
        }
        .textSelection(.enabled)
    }
}

// MARK: - Share sheet

struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }
    func updateUIViewController(_ vc: UIActivityViewController, context: Context) {}
}

struct ShareItem: Identifiable {
    let id = UUID()
    let items: [Any]
}

// MARK: - Small helpers

struct KeyValueRow: View {
    let key: String
    let value: String
    var mono = false

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(key).foregroundStyle(Theme.secondaryText)
            Spacer(minLength: 12)
            Text(value)
                .font(mono ? .system(.subheadline, design: .monospaced) : .subheadline)
                .multilineTextAlignment(.trailing)
                .textSelection(.enabled)
        }
        .font(.subheadline)
    }
}

struct EmptyStateView: View {
    let systemImage: String
    let title: String
    let message: String

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: systemImage)
                .font(.system(size: 40, weight: .light))
                .foregroundStyle(Theme.gradient)
            Text(title).font(.headline)
            Text(message).font(.subheadline).foregroundStyle(Theme.secondaryText).multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 30)
    }
}

extension Date {
    var shortStamp: String { formatted(date: .abbreviated, time: .shortened) }
}
