import SwiftUI

struct TableBlock: View {
    let headers: [String]
    let rows: [[String]]
    let settings: ReaderSettings
    let theme: ReaderTheme

    private var fontSize: CGFloat { max(13, min(settings.fontSize - 3, 16)) }

    /// Column widths estimated from the longest word / typical cell length, so cells wrap instead of stretching.
    private var columnWidths: [CGFloat] {
        let count = headers.count
        return (0..<count).map { column in
            let cells = [headers[column]] + rows.compactMap { $0.indices.contains(column) ? $0[column] : nil }
            let longest = cells.map { $0.count }.max() ?? 8
            let longestWord = cells.flatMap { (c: String) in c.components(separatedBy: " ").map { $0.count } }.max() ?? 6
            let charWidth = fontSize * 0.54
            let wanted = CGFloat(min(longest, 34)) * charWidth + 22
            let minimum = CGFloat(min(longestWord, 18)) * charWidth + 22
            return min(max(wanted, minimum, 72), 250)
        }
    }

    var body: some View {
        let widths = columnWidths
        ScrollView(.horizontal, showsIndicators: false) {
            Grid(alignment: .topLeading, horizontalSpacing: 0, verticalSpacing: 0) {
                GridRow {
                    ForEach(Array(headers.enumerated()), id: \.offset) { index, header in
                        cell(header, width: widths[index], isHeader: true, zebra: false)
                    }
                }
                ForEach(Array(rows.enumerated()), id: \.offset) { rowIndex, cells in
                    GridRow {
                        ForEach(Array(headers.indices), id: \.self) { index in
                            cell(cells.indices.contains(index) ? cells[index] : "", width: widths[index], isHeader: false, zebra: rowIndex % 2 == 1)
                        }
                    }
                }
            }
            .fixedSize(horizontal: true, vertical: true)
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(theme.hairline, lineWidth: 0.5))
        }
    }

    private func cell(_ text: String, width: CGFloat, isHeader: Bool, zebra: Bool) -> some View {
        Text(inlineMarkdown(text))
            .font(isHeader
                ? Font(ReaderTypography.headingUIFont(size: fontSize - 1))
                : Font(settings.fontFamily.uiFont(size: fontSize, weight: UIFont.Weight(rawValue: CGFloat(settings.fontWeightRawValue)))))
            .foregroundStyle(isHeader ? theme.heading : theme.text)
            .tint(theme.accent)
            .lineSpacing(2)
            .fixedSize(horizontal: false, vertical: true)
            .frame(width: width - 20, alignment: .topLeading)
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .frame(maxHeight: .infinity, alignment: .topLeading)
            .background(isHeader ? theme.codeBackground : (zebra ? theme.panel : theme.background))
            .overlay(alignment: .trailing) { Rectangle().fill(theme.hairline).frame(width: 0.5) }
            .overlay(alignment: .bottom) { Rectangle().fill(theme.hairline).frame(height: 0.5) }
    }
}
