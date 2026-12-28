import AppKit

/// An answer in a chat, with its Markdown applied. At a scale of 1 it looks as in the answer panel.
public func chatText(_ text: String, partial: Bool, scale: CGFloat) -> NSAttributedString {
    scaled(answerText(displayable(text), markdown: true, partial: partial), by: scale)
}

/// Scales the fonts and the space around them.
private func scaled(_ text: NSAttributedString, by scale: CGFloat) -> NSAttributedString {
    let result = NSMutableAttributedString(attributedString: text)
    let all = NSRange(location: 0, length: text.length)
    text.enumerateAttribute(.font, in: all) { value, range, _ in
        guard let font = value as? NSFont else { return }
        let larger = NSFont(descriptor: font.fontDescriptor, size: font.pointSize * scale) ?? font
        result.addAttribute(.font, value: larger, range: range)
    }
    text.enumerateAttribute(.kern, in: all) { value, range, _ in
        if let space = value as? NSNumber { result.addAttribute(.kern, value: space.doubleValue * scale, range: range) }
    }
    text.enumerateAttribute(.paragraphStyle, in: all) { value, range, _ in
        guard let old = value as? NSParagraphStyle, let style = old.mutableCopy() as? NSMutableParagraphStyle
        else { return }
        style.lineSpacing *= scale
        style.paragraphSpacingBefore *= scale
        style.paragraphSpacing *= scale
        style.headIndent *= scale
        style.tabStops = old.tabStops.map { NSTextTab(textAlignment: $0.alignment, location: $0.location * scale) }
        result.addAttribute(.paragraphStyle, value: style, range: range)
    }
    return result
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
                    inline(line[heading.range.upperBound...], size: main ? 21 : 16, weight: .bold),
                    before: result.length > 0 ? (main ? 16 : 8) : 0, after: main ? 10 : 6))
        } else if let bullet = line.prefixMatch(of: #/[-*•]\s+/#) {
            let item = NSMutableAttributedString(
                string: "•\t", attributes: style(size: 15, color: .secondaryLabelColor))
            item.append(inline(line[bullet.range.upperBound...], size: 15))
            result.append(paragraph(item, after: 8, indent: 18))
        } else if let number = line.prefixMatch(of: #/(\d{1,3}[.)])\s+/#) {
            let item = NSMutableAttributedString(string: number.1 + "\t", attributes: style(size: 15))
            item.append(inline(line[number.range.upperBound...], size: 15))
            result.append(paragraph(item, after: 8, indent: number.1.count > 2 ? 32 : 24))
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

/// Makes room for the background of code where there is no space, as in Japanese.
private func separate(_ text: NSMutableAttributedString, from next: String) {
    guard text.string.last?.isWhitespace == false, next.first?.isWhitespace == false else { return }
    let last = (text.string as NSString).rangeOfComposedCharacterSequence(at: text.length - 1)
    text.addAttribute(.kern, value: 6, range: last)
}

private func inline(_ text: Substring, size: CGFloat, weight: NSFont.Weight = .regular) -> NSAttributedString {
    let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
    guard let parsed = try? AttributedString(markdown: String(text), options: options) else {
        return NSAttributedString(string: String(text), attributes: style(size: size, weight: weight))
    }
    let result = NSMutableAttributedString()
    var afterCode = false
    for run in parsed.runs {
        let intent = run.inlinePresentationIntent ?? []
        // Semibold is hard to tell from regular text in Japanese.
        let weight = intent.contains(.stronglyEmphasized) ? .bold : weight
        var attributes = style(size: size, weight: weight)
        if intent.contains(.code) {
            attributes[.font] = NSFont.monospacedSystemFont(ofSize: size, weight: weight)
            attributes[.backgroundColor] = NSColor.quaternaryLabelColor
        }
        let text = String(parsed[run.range].characters)
        if intent.contains(.code) || afterCode { separate(result, from: text) }
        afterCode = intent.contains(.code)
        result.append(NSAttributedString(string: text, attributes: attributes))
    }
    return result
}
