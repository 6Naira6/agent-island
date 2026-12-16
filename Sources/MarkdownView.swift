import AppKit
import SwiftUI

// MARK: - Parsing

enum MDBlock: Equatable {
    case text(String)                                  // paragraph(s) with inline markdown
    case heading(String, level: Int)
    case bullet(String, marker: String, indent: Int)
    case code(String, lang: String, closed: Bool)      // closed = false while still streaming
    case rule
    case table([[String]])                             // first row = header
}

/// Splits markdown into blocks. Tolerates half-typed input (an unclosed
/// ``` fence is shown as code that's still arriving).
func parseMarkdown(_ src: String) -> [MDBlock] {
    var blocks: [MDBlock] = []
    var para: [String] = []
    var code: [String]? = nil
    var lang = ""
    var fence = "```"
    var table: [[String]] = []

    func flushTable() {
        if !table.isEmpty { blocks.append(.table(table)); table = [] }
    }

    func flushPara() {
        let t = para.joined(separator: "\n").trimmingCharacters(in: .newlines)
        if !t.isEmpty { blocks.append(.text(t)) }
        para = []
    }

    for raw in src.components(separatedBy: "\n") {
        let line = raw.trimmingCharacters(in: .whitespaces)
        if var c = code {
            if line.hasPrefix(fence) && line.trimmingCharacters(in: CharacterSet(charactersIn: "`~")).isEmpty {
                blocks.append(.code(c.joined(separator: "\n"), lang: lang, closed: true))
                code = nil
            } else {
                c.append(raw); code = c
            }
            continue
        }
        if line.hasPrefix("|") {
            flushPara()
            var cells = line.split(separator: "|", omittingEmptySubsequences: false)
                .map { $0.trimmingCharacters(in: .whitespaces) }
            if cells.first == "" { cells.removeFirst() }
            if cells.last == "" { cells.removeLast() }
            // Skip the |---|:---:| separator row.
            if !cells.allSatisfy({ !$0.isEmpty && $0.allSatisfy { "-: ".contains($0) } }) { table.append(cells) }
            continue
        }
        flushTable()
        if line.hasPrefix("```") || line.hasPrefix("~~~") {
            flushPara()
            fence = String(line.prefix(3))
            lang = line.dropFirst(3).trimmingCharacters(in: CharacterSet(charactersIn: "`~ "))
            code = []
            continue
        }
        if let m = line.range(of: #"^#{1,6} "#, options: .regularExpression) {
            flushPara()
            blocks.append(.heading(String(line[m.upperBound...]), level: line.distance(from: m.lowerBound, to: m.upperBound) - 1))
            continue
        }
        if line == "---" || line == "***" || line == "___" {
            flushPara(); blocks.append(.rule); continue
        }
        if let m = raw.range(of: #"^(\s*)([-*+•]|\d+[.)])\s+"#, options: .regularExpression) {
            flushPara()
            let indent = raw.prefix(while: { $0 == " " || $0 == "\t" }).count / 2
            let marker = raw[m].trimmingCharacters(in: .whitespaces)
            blocks.append(.bullet(String(raw[m.upperBound...]),
                                  marker: marker.first?.isNumber == true ? marker : "•", indent: indent))
            continue
        }
        if line.isEmpty { flushPara(); continue }
        para.append(raw)
    }
    flushPara()
    flushTable()
    if let c = code { blocks.append(.code(c.joined(separator: "\n"), lang: lang, closed: false)) }
    return blocks
}

/// Inline markdown (**bold**, *italic*, `code`, [links]) with code spans styled.
func inlineMarkdown(_ s: String, size: CGFloat) -> AttributedString {
    let opts = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
    var a = (try? AttributedString(markdown: s, options: opts)) ?? AttributedString(s)
    for run in a.runs {
        if let intent = run.inlinePresentationIntent, intent.contains(.code) {
            a[run.range].font = .system(size: size - 1, design: .monospaced)
            a[run.range].foregroundColor = Color(red: 1.0, green: 0.78, blue: 0.62)
            a[run.range].backgroundColor = Color.white.opacity(0.10)
        }
    }
    return a
}

// MARK: - Rendering

struct MarkdownView: View {
    let text: String
    var size: CGFloat = 13

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(parseMarkdown(text).enumerated()), id: \.offset) { _, block in
                switch block {
                case .text(let t):
                    Text(inlineMarkdown(t, size: size))
                        .font(.system(size: size))
                        .foregroundColor(.white)
                        .fixedSize(horizontal: false, vertical: true)
                case .heading(let t, let level):
                    Text(inlineMarkdown(t, size: size))
                        .font(.system(size: level <= 2 ? size + 2 : size + 1, weight: .bold))
                        .foregroundColor(.white)
                        .padding(.top, 2)
                case .bullet(let t, let marker, let indent):
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(marker)
                            .font(.system(size: size, weight: .semibold))
                            .foregroundColor(.white.opacity(0.5))
                        Text(inlineMarkdown(t, size: size))
                            .font(.system(size: size))
                            .foregroundColor(.white)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.leading, CGFloat(indent) * 14)
                case .code(let c, let lang, let closed):
                    CodeBlockView(code: c, lang: lang, closed: closed)
                case .rule:
                    Rectangle().fill(Color.white.opacity(0.15)).frame(height: 1).padding(.vertical, 2)
                case .table(let rows):
                    TableView(rows: rows, size: size)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .textSelection(.enabled)
    }
}

struct CodeBlockView: View {
    let code: String
    let lang: String
    let closed: Bool

    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Text(lang.isEmpty ? "code" : lang)
                    .font(.system(size: 9, weight: .semibold, design: .monospaced))
                    .foregroundColor(.white.opacity(0.45))
                Spacer()
                if closed {
                    Button {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(code, forType: .string)
                        copied = true
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { copied = false }
                    } label: {
                        HStack(spacing: 3) {
                            Image(systemName: copied ? "checkmark" : "doc.on.doc")
                            Text(copied ? "Copied" : "Copy")
                        }
                        .font(.system(size: 9, weight: .medium))
                        .foregroundColor(.white.opacity(copied ? 0.9 : 0.55))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 10).padding(.vertical, 5)
            .background(Color.white.opacity(0.05))

            ScrollView(.horizontal, showsIndicators: false) {
                Text(highlight(code, lang: lang))
                    .font(.system(size: 11, design: .monospaced))
                    .lineSpacing(2)
                    .fixedSize(horizontal: true, vertical: true)
                    .padding(.horizontal, 10).padding(.vertical, 8)
            }
        }
        .background(RoundedRectangle(cornerRadius: 8).fill(Color(white: 0.09)))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.white.opacity(0.08), lineWidth: 1))
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }
}

struct TableView: View {
    let rows: [[String]]
    let size: CGFloat

    var body: some View {
        let cols = rows.map(\.count).max() ?? 0
        ScrollView(.horizontal, showsIndicators: false) {
            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 4) {
                ForEach(Array(rows.enumerated()), id: \.offset) { i, row in
                    GridRow {
                        ForEach(0..<cols, id: \.self) { c in
                            Text(inlineMarkdown(c < row.count ? row[c] : "", size: size - 1))
                                .font(.system(size: size - 1, weight: i == 0 ? .semibold : .regular))
                                .foregroundColor(i == 0 ? .white : .white.opacity(0.85))
                                .fixedSize()
                        }
                    }
                    if i == 0 { Divider().overlay(Color.white.opacity(0.2)) }
                }
            }
            .padding(.horizontal, 10).padding(.vertical, 7)
        }
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.white.opacity(0.05)))
    }
}

// MARK: - Light syntax colouring

private let keywords: Set<String> = [
    // shared across Swift / Python / JS / TS / Go / Rust / C-family / shell
    "func", "def", "class", "struct", "enum", "protocol", "extension", "interface", "type", "impl", "trait",
    "let", "var", "const", "mut", "static", "final", "public", "private", "internal", "protected", "pub",
    "if", "else", "elif", "guard", "switch", "case", "default", "match", "for", "while", "do", "in", "of",
    "return", "break", "continue", "yield", "await", "async", "try", "catch", "except", "finally", "throw",
    "throws", "raise", "import", "from", "as", "export", "package", "use", "mod", "include", "using",
    "new", "self", "this", "super", "init", "nil", "null", "None", "true", "false", "True", "False",
    "and", "or", "not", "is", "lambda", "with", "pass", "fn", "go", "defer", "where", "then", "fi", "done",
    "echo", "int", "float", "double", "bool", "string", "void", "char", "long", "auto",
]

func highlight(_ code: String, lang: String) -> AttributedString {
    var a = AttributedString(code)
    a.foregroundColor = Color(white: 0.88)
    let ns = code as NSString
    let full = NSRange(location: 0, length: ns.length)

    func paint(_ pattern: String, _ color: Color, options: NSRegularExpression.Options = []) {
        guard let re = try? NSRegularExpression(pattern: pattern, options: options) else { return }
        for m in re.matches(in: code, range: full) {
            guard let r = Range(m.range, in: code),
                  let lo = AttributedString.Index(r.lowerBound, within: a),
                  let hi = AttributedString.Index(r.upperBound, within: a) else { continue }
            a[lo..<hi].foregroundColor = color
        }
    }

    // Order matters: later paints win, so strings and comments go last.
    paint(#"\b\d+(\.\d+)?\b"#, Color(red: 0.82, green: 0.68, blue: 1.0))                       // numbers
    if let re = try? NSRegularExpression(pattern: #"\b[A-Za-z_]+\b"#) {                          // keywords
        for m in re.matches(in: code, range: full) where keywords.contains(ns.substring(with: m.range)) {
            if let r = Range(m.range, in: code),
               let lo = AttributedString.Index(r.lowerBound, within: a),
               let hi = AttributedString.Index(r.upperBound, within: a) {
                a[lo..<hi].foregroundColor = Color(red: 1.0, green: 0.48, blue: 0.62)
            }
        }
    }
    paint(#"\b[A-Za-z_][A-Za-z0-9_]*(?=\()"#, Color(red: 0.45, green: 0.80, blue: 1.0))          // calls
    paint(#""(?:[^"\\\n]|\\.)*"|'(?:[^'\\\n]|\\.)*'|`[^`]*`"#, Color(red: 0.98, green: 0.80, blue: 0.45)) // strings
    let hashComments = ["python", "py", "sh", "bash", "zsh", "shell", "ruby", "rb", "yaml", "yml", "toml", "r", ""]
    paint(hashComments.contains(lang.lowercased()) ? #"(//|#).*$"# : #"//.*$"#,
          Color(white: 0.5), options: .anchorsMatchLines)                                       // comments
    paint(#"/\*[\s\S]*?\*/"#, Color(white: 0.5))
    return a
}
