import Foundation

/// A small Markdown renderer for chat answers on a watch.
///
/// The system parser follows CommonMark's flanking rules, which leave very
/// common Chinese patterns such as `**结论。**后文` unstyled with the asterisks
/// showing. This one handles the handful of things models actually emit —
/// bold, italics, inline code, headings and bullets — and is forgiving about
/// what surrounds the markers.
public enum MarkdownLite {
    public static func render(_ text: String) -> AttributedString {
        var output = AttributedString()
        var inCodeBlock = false
        let lines = text.components(separatedBy: "\n")

        for (index, rawLine) in lines.enumerated() {
            var line = Substring(rawLine)
            var piece: AttributedString

            if line.trimmingCharacters(in: .whitespaces).hasPrefix("```") {
                inCodeBlock.toggle()
                continue // the fence itself is not shown
            }

            if inCodeBlock {
                piece = AttributedString(String(line))
                piece.inlinePresentationIntent = .code
            } else {
                var isHeading = false
                let trimmed = line.drop { $0 == " " || $0 == "\t" }
                if let hashes = headingPrefixLength(trimmed) {
                    line = trimmed.dropFirst(hashes).drop { $0 == " " }
                    isHeading = true
                } else if let marker = trimmed.first, "-*+•".contains(marker),
                          trimmed.dropFirst().first == " " {
                    let indent = String(repeating: " ", count: (line.count - trimmed.count) / 2 * 2)
                    piece = AttributedString(indent + "• ")
                    piece.append(inline(trimmed.dropFirst(2)))
                    appendLine(piece, to: &output, isLast: index == lines.count - 1)
                    continue
                }
                piece = inline(line)
                if isHeading {
                    piece.inlinePresentationIntent = .stronglyEmphasized
                }
            }
            appendLine(piece, to: &output, isLast: index == lines.count - 1)
        }
        return output
    }

    private static func appendLine(_ piece: AttributedString, to output: inout AttributedString, isLast: Bool) {
        output.append(piece)
        if !isLast { output.append(AttributedString("\n")) }
    }

    /// `# ` through `###### ` at the start of a line.
    private static func headingPrefixLength(_ line: Substring) -> Int? {
        let hashes = line.prefix { $0 == "#" }.count
        guard (1...6).contains(hashes), line.dropFirst(hashes).first == " " else { return nil }
        return hashes
    }

    /// Bold (`**x**`), italics (`*x*`) and code (`` `x` ``) within one line.
    static func inline(_ line: Substring) -> AttributedString {
        var output = AttributedString()
        var plain = ""
        var rest = line

        func flush() {
            if !plain.isEmpty {
                output.append(AttributedString(plain))
                plain = ""
            }
        }

        while let character = rest.first {
            if character == "`", let end = rest.dropFirst().firstIndex(of: "`") {
                let code = rest[rest.index(after: rest.startIndex)..<end]
                if !code.isEmpty {
                    flush()
                    var styled = AttributedString(String(code))
                    styled.inlinePresentationIntent = .code
                    output.append(styled)
                    rest = rest[rest.index(after: end)...]
                    continue
                }
            }
            if rest.hasPrefix("**"), let range = rest.dropFirst(2).range(of: "**") {
                let inner = rest[rest.index(rest.startIndex, offsetBy: 2)..<range.lowerBound]
                if !inner.isEmpty, inner.first != " " {
                    flush()
                    var styled = inline(inner)
                    styled.inlinePresentationIntent = .stronglyEmphasized
                    output.append(styled)
                    rest = rest[range.upperBound...]
                    continue
                }
            }
            if character == "*", !rest.hasPrefix("**"),
               let end = rest.dropFirst().firstIndex(of: "*") {
                let inner = rest[rest.index(after: rest.startIndex)..<end]
                // Only when the markers hug the text, so `2 * 3 * 4` is left alone.
                if let first = inner.first, let last = inner.last, first != " ", last != " " {
                    flush()
                    var styled = AttributedString(String(inner))
                    styled.inlinePresentationIntent = .emphasized
                    output.append(styled)
                    rest = rest[rest.index(after: end)...]
                    continue
                }
            }
            plain.append(character)
            rest = rest.dropFirst()
        }
        flush()
        return output
    }
}
