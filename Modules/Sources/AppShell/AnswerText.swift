import AppKit

/// An answer in a chat, with its Markdown applied.
public func chatText(_ text: String, partial: Bool) -> NSAttributedString {
    answerText(displayable(text), markdown: true, partial: partial)
}

/// The answer in a size for reading. `markdown` applies headings, lists, code blocks and inline styles, and leaves other
/// text alone.
/// `partial` text is still arriving, so markup that isn’t complete at its end is hidden.
func answerText(_ text: String, markdown: Bool, partial: Bool = false) -> NSAttributedString {
    guard markdown else { return paragraph(NSAttributedString(string: text, attributes: style(size: 15))) }
    let result = NSMutableAttributedString()
    let lines = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
    let last = lines.lastIndex { !$0.allSatisfy(\.isWhitespace) }
    var fence: String?
    var code = [Substring]()
    func endCode() {
        if !code.isEmpty {
            if result.length > 0 { result.append(NSAttributedString(string: "\n")) }
            result.append(block(code))
        }
        fence = nil
        code = []
    }
    for (index, source) in lines.enumerated() {
        let trimmed = source.trimmingCharacters(in: .whitespaces)
        if let open = fence {
            if trimmed.hasPrefix(open), trimmed.allSatisfy({ $0 == open.first }) {
                endCode()
            } else if !(partial && index == last && !trimmed.isEmpty && open.hasPrefix(trimmed)) {
                code.append(source)
            }
            continue
        }
        if let start = trimmed.prefixMatch(of: #/`{3,}(?=[^`]*$)|~{3,}/#) {
            fence = String(start.output)
            continue
        }
        let line = partial && index == last ? closed(trimmed) : trimmed
        guard !line.isEmpty else { continue }
        if result.length > 0 { result.append(NSAttributedString(string: "\n")) }
        if let heading = line.prefixMatch(of: #/(\#{1,6})\s+/#) {
            let main = heading.1.count < 3
            result.append(
                paragraph(
                    inline(line[heading.range.upperBound...], size: main ? 21 : 16, weight: .semibold),
                    before: result.length > 0 ? 8 : 0, after: main ? 10 : 6))
        } else if let bullet = line.prefixMatch(of: #/[-*•]\s+/#) {
            let item = NSMutableAttributedString(
                string: "•\t", attributes: style(size: 15, color: .secondaryLabelColor))
            item.append(inline(line[bullet.range.upperBound...], size: 15))
            result.append(paragraph(item, after: 8, indent: 18))
        } else {
            result.append(paragraph(inline(line[...], size: 15), after: 14))
        }
    }
    endCode()
    return result
}

/// The lines of a code block as they are, with space only after the last one.
private func block(_ lines: [Substring]) -> NSAttributedString {
    func text(_ lines: ArraySlice<Substring>, _ end: String) -> NSAttributedString {
        NSAttributedString(
            string: lines.joined(separator: "\n") + end,
            attributes: [
                .font: NSFont.monospacedSystemFont(ofSize: 15, weight: .regular), .foregroundColor: NSColor.labelColor,
            ])
    }
    let result = NSMutableAttributedString()
    if lines.count > 1 { result.append(paragraph(text(lines.dropLast(), "\n"))) }
    result.append(paragraph(text(lines.suffix(1), ""), after: 14))
    return result
}

/// Completes the markup of a line that has only partly arrived.
private func closed(_ line: String) -> String {
    if line.wholeMatch(of: #/[\#\-*•`~]+/#) != nil { return "" }
    guard line.components(separatedBy: "**").count.isMultiple(of: 2) else { return line }
    return line.hasSuffix("**") ? String(line.dropLast(2)) : line + "**"
}

private func style(
    size: CGFloat, weight: NSFont.Weight = .regular, color: NSColor = .labelColor
) -> [NSAttributedString.Key: Any] {
    [.font: NSFont.systemFont(ofSize: size, weight: weight), .foregroundColor: color]
}

/// Lines after the first start at `indent`, below the text of a list item instead of its bullet.
private func paragraph(
    _ text: NSAttributedString, before: CGFloat = 0, after: CGFloat = 0, indent: CGFloat = 0
) -> NSAttributedString {
    let style = NSMutableParagraphStyle()
    style.lineSpacing = 5
    style.paragraphSpacingBefore = before
    style.paragraphSpacing = after
    style.headIndent = indent
    if indent > 0 { style.tabStops = [NSTextTab(textAlignment: .left, location: indent)] }
    let result = NSMutableAttributedString(attributedString: text)
    result.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: result.length))
    return result
}

private func inline(_ text: Substring, size: CGFloat, weight: NSFont.Weight = .regular) -> NSAttributedString {
    let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
    guard let parsed = try? AttributedString(markdown: String(text), options: options) else {
        return NSAttributedString(string: String(text), attributes: style(size: size, weight: weight))
    }
    let result = NSMutableAttributedString()
    for run in parsed.runs {
        // Semibold is hard to tell from regular text in Japanese.
        let bold = run.inlinePresentationIntent?.contains(.stronglyEmphasized) == true
        result.append(
            NSAttributedString(
                string: String(parsed[run.range].characters),
                attributes: style(size: size, weight: bold ? .bold : weight)))
    }
    return result
}
