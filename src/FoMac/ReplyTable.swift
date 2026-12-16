import AppKit
import SwiftUI

/// Keep consecutive prose in one selection, even when a reply contains several tables.
enum ReplyBlock {
    case prose(String)
    case table(ReplyTable)

    static func parse(_ source: String) -> [Self] {
        guard source.contains("|"), source.contains("-") else { return [.prose(source)] }
        let lines = source.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        var blocks: [Self] = []
        var start = 0, i = 0
        var fence: String?
        while i + 1 < lines.count {
            let line = lines[i].trimmingCharacters(in: .whitespaces)
            if let marker = fence {
                if line.hasPrefix(marker) { fence = nil }
                i += 1
                continue
            }
            if line.hasPrefix("```") || line.hasPrefix("~~~") {
                fence = String(line.prefix(3))
                i += 1
                continue
            }
            guard line.contains("|"), lines[i + 1].contains("-"),
                  let header = cells(line), let rule = cells(lines[i + 1]),
                  header.count == rule.count, rule.allSatisfy({ $0.wholeMatch(of: /:?-+:?/) != nil }) else {
                i += 1
                continue
            }
            if start < i { blocks.append(.prose(lines[start..<i].joined(separator: "\n"))) }
            i += 2
            var rows = [header]
            while i < lines.count, let row = cells(lines[i]) {
                rows.append(header.indices.map { $0 < row.count ? row[$0] : "" })
                i += 1
            }
            blocks.append(.table(ReplyTable(rows: rows, alignments: rule.map { marker in
                guard marker.hasSuffix(":") else { return .leading }
                return marker.hasPrefix(":") ? .center : .trailing
            })))
            start = i
        }
        if start < lines.count { blocks.append(.prose(lines[start...].joined(separator: "\n"))) }
        return blocks
    }

    private static func cells(_ line: String) -> [String]? {
        guard line.contains("|") else { return nil }
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        var parts: [String] = []
        var cell = "", escaped = false
        for ch in trimmed {
            if ch == "|", !escaped {
                parts.append(cell.trimmingCharacters(in: .whitespaces))
                cell = ""
            } else {
                if ch == "|" { cell.removeLast() }
                cell.append(ch)
            }
            escaped = ch == "\\" && !escaped
        }
        guard !parts.isEmpty else { return nil }
        if !cell.isEmpty { parts.append(cell.trimmingCharacters(in: .whitespaces)) }
        if trimmed.hasPrefix("|") { parts.removeFirst() }
        return parts.isEmpty ? nil : parts
    }
}

struct ReplyTable: View {
    var minimumWidth: CGFloat = 0
    let rows: [[String]]
    let alignments: [TextAlignment]
    private static let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)

    private func styled(_ source: String) -> AttributedString {
        let text = source.replacing(/<br\s*\/?>/.ignoresCase(), with: "\n")
        var value = (try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(text)
        let plain = String(value.characters)
        for match in Self.detector?.matches(in: plain, range: NSRange(plain.startIndex..., in: plain)) ?? [] {
            guard let url = match.url, let range = Range(match.range, in: value),
                  value[range].runs.allSatisfy({ $0.link == nil && $0.inlinePresentationIntent?.contains(.code) != true }),
                  url.scheme == "mailto" || value[range].characters.starts(with: "https://") || value[range].characters.starts(with: "http://") else { continue }
            value[range].link = url
        }
        for run in value.runs where run.link != nil {
            value[run.range].underlineStyle = .single
            value[run.range].foregroundColor = FoColors.text
        }
        return value
    }

    /// Header tint, then every other row tinted, like web's striped table.
    private func fill(_ row: Int) -> Color {
        row == 0 ? FoColors.field : row.isMultiple(of: 2) ? FoColors.tableStripe : .clear
    }

    @State private var overflow = TableOverflow()

    /// Web's table is as wide as its content (each column at most 384pt) and at least the bubble's width.
    private var widths: [CGFloat] {
        let regular = NSFont(name: "Inter", size: 14) ?? .systemFont(ofSize: 14)
        let bold = NSFontManager.shared.convert(regular, toHaveTrait: .boldFontMask)
        var widths: [CGFloat] = alignments.indices.map { column -> CGFloat in
            rows.indices.map { row -> CGFloat in
                let lines = String(styled(rows[row][column]).characters).components(separatedBy: "\n")
                let font = row == 0 ? bold : regular
                let text = lines.map { ($0 as NSString).size(withAttributes: [.font: font]).width }.max() ?? 0
                let padding: CGFloat = row == 0 && column == alignments.count - 1 ? 52 : 24
                return min(ceil(text) + 2 + padding, 384)
            }.max() ?? 0
        }
        let total = widths.reduce(0, +)
        if total > 0, total < minimumWidth { widths = widths.map { $0 * minimumWidth / total } }
        return widths
    }

    var body: some View {
        let widths = widths
        ScrollView(.horizontal) {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(rows.indices, id: \.self) { row in
                    HStack(alignment: .top, spacing: 0) {
                        ForEach(alignments.indices, id: \.self) { column in
                            let alignment = alignments[column]
                            Text(styled(rows[row][column]))
                                .font(.inter(14, row == 0 ? .semibold : .regular))
                                .foLines(14, lineHeight: 20)
                                .multilineTextAlignment(alignment)
                                .textSelection(.enabled)
                                .fixedSize(horizontal: false, vertical: true)
                                .padding(.leading, 12).padding(.vertical, 9)
                                // Web leaves room under the fade after the last header.
                                .padding(.trailing, row == 0 && column == alignments.count - 1 ? 40 : 12)
                                .frame(width: widths[column],
                                       alignment: alignment == .center ? .top : alignment == .trailing ? .topTrailing : .topLeading)
                        }
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    // One band per row, so the stripes stay even whatever each cell's height.
                    .background(fill(row))
                    // Web's cell borders: 1pt between columns, the full height of the row.
                    .overlay(alignment: .leading) {
                        ForEach(widths.indices.dropLast(), id: \.self) { column in
                            FoColors.line.frame(width: 1).offset(x: widths[...column].reduce(0, +) - 1)
                        }
                    }
                    if row < rows.count - 1 { FoColors.line.frame(height: 1) }
                }
            }
            .fixedSize()
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(FoColors.line))
        }
        .onScrollGeometryChange(for: TableOverflow.self) { geometry in
            TableOverflow(before: geometry.contentOffset.x > 0.5,
                          after: geometry.contentOffset.x + geometry.containerSize.width < geometry.contentSize.width - 0.5)
        } action: { _, value in overflow = value }
        // Web fades whichever edge has more table past it.
        .mask {
            GeometryReader { proxy in
                let fade = min(proxy.size.width * 0.12, 40) / max(proxy.size.width, 1)
                LinearGradient(stops: [
                    .init(color: overflow.before ? .clear : .black, location: 0),
                    .init(color: .black, location: overflow.before ? fade : 0),
                    .init(color: .black, location: overflow.after ? 1 - fade : 1),
                    .init(color: overflow.after ? .clear : .black, location: 1),
                ], startPoint: .leading, endPoint: .trailing)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

private struct TableOverflow: Equatable {
    var before = false
    var after = false
}
