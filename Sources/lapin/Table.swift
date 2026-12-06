import Foundation

/// Whether ANSI colors are allowed on stdout (TTY, no `NO_COLOR`).
var terminalColorEnabled: Bool {
    getenv("NO_COLOR") == nil && isatty(STDOUT_FILENO) != 0
}

func colorize(_ text: String, _ code: String) -> String {
    terminalColorEnabled ? "\u{001B}[\(code)m\(text)\u{001B}[0m" : text
}

private var useBoxDrawing: Bool {
    if getenv("LAPIN_ASCII") != nil { return false }
    let locale = (getenv("LC_ALL").map { String(cString: $0) }
        ?? getenv("LC_CTYPE").map { String(cString: $0) }
        ?? getenv("LANG").map { String(cString: $0) }
        ?? "").uppercased()
    return locale.contains("UTF-8") || locale.contains("UTF8")
}

/// PM2-style bordered table. `paint` can color individual cells (width uses uncolored text).
func printBorderedTable(headers: [String], rows: [[String]], paint: ((Int, Int, String) -> String)? = nil) {
    let columnCount = headers.count
    guard columnCount > 0, rows.allSatisfy({ $0.count == columnCount }) else { return }

    var widths = [Int](repeating: 0, count: columnCount)
    for column in 0..<columnCount {
        widths[column] = max(headers[column].count, rows.map { $0[column].count }.max() ?? 0)
    }

    let box = useBoxDrawing
    let h = box ? "─" : "-"
    let v = box ? "│" : "|"
    let tl = box ? "┌" : "+"
    let tm = box ? "┬" : "+"
    let tr = box ? "┐" : "+"
    let ml = box ? "├" : "+"
    let mm = box ? "┼" : "+"
    let mr = box ? "┤" : "+"
    let bl = box ? "└" : "+"
    let bm = box ? "┴" : "+"
    let br = box ? "┘" : "+"

    func rule(_ left: String, _ mid: String, _ right: String) -> String {
        left + widths.map { String(repeating: h, count: $0 + 2) }.joined(separator: mid) + right
    }

    func line(_ cells: [String], rowIndex: Int?) -> String {
        let painted = cells.enumerated().map { column, cell -> String in
            let shown = rowIndex.flatMap { paint?($0, column, cell) } ?? cell
            let pad = widths[column] - cell.count
            return " " + shown + String(repeating: " ", count: max(0, pad)) + " "
        }
        return v + painted.joined(separator: v) + v
    }

    print(rule(tl, tm, tr))
    print(line(headers, rowIndex: nil))
    print(rule(ml, mm, mr))
    for (index, row) in rows.enumerated() {
        print(line(row, rowIndex: index))
    }
    print(rule(bl, bm, br))
}
