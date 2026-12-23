import CoreText
import Foundation

/// Native ASS can break at spaces but leave an entire Chinese clause wider
/// than the screen. Only reflow plain speech that cannot fit at its actual size.
enum SubtitleWrapping {
    static func prepare(_ source: URL, width: Double) async -> URL {
        guard width > 0, let original = try? String(contentsOf: source, encoding: .utf8) else { return source }
        let fonts = source.deletingLastPathComponent().appendingPathComponent("fonts")
        let face = fonts.appendingPathComponent("NotoSansCJKsc-Regular.otf")
        let font: CTFont
        if let provider = CGDataProvider(url: face as CFURL), let cg = CGFont(provider) {
            font = CTFontCreateWithGraphicsFont(cg, 1, nil, nil)
        } else {
            font = CTFontCreateWithName("PingFangSC-Regular" as CFString, 1, nil)
        }
        var lines = original.components(separatedBy: "\n")
        var changed = false
        for index in lines.indices where lines[index].hasPrefix("Dialogue:") {
            if Task.isCancelled { return source }
            let fields = lines[index].split(separator: ",", maxSplits: 9, omittingEmptySubsequences: false)
            guard fields.count == 10, fields[8].isEmpty else { continue }
            let text = String(fields[9])
            // Leave drawings, karaoke, positioned signs and other inline styling to libass.
            guard !text.contains("{") else { continue }
            let result = text.components(separatedBy: #"\N"#).map {
                wrap($0, font: font, width: width)
            }.joined(separator: #"\N"#)
            if result != text {
                lines[index] = fields.prefix(9).joined(separator: ",") + "," + result
                changed = true
            }
        }
        guard changed, !Task.isCancelled else { return source }
        let url = source.deletingLastPathComponent().appendingPathComponent(UUID().uuidString).appendingPathExtension(source.pathExtension)
        do {
            try lines.joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8)
            return url
        } catch { return source }
    }

    static func wrap(_ text: String, font: CTFont, width: Double) -> String {
        guard !text.isEmpty, width > 0 else { return text }
        let attributes = [NSAttributedString.Key(kCTFontAttributeName as String): font]
        let string = NSAttributedString(string: text, attributes: attributes)
        let typesetter = CTTypesetterCreateWithAttributedString(string)
        let length = string.length
        guard CTTypesetterSuggestLineBreak(typesetter, 0, width) < length else { return text }
        let line = CTTypesetterCreateLine(typesetter, CFRangeMake(0, length))
        let total = CTLineGetTypographicBounds(line, nil, nil, nil)
        // Balance genuinely overlong lines instead of leaving one word alone.
        let target = min(width, ceil(total / max(2, ceil(total / width))))
        var parts: [String] = []
        var start = 0
        while start < length {
            let fits = CTTypesetterSuggestLineBreak(typesetter, start, width)
            let count = start + fits == length ? fits : CTTypesetterSuggestLineBreak(typesetter, start, target)
            guard count > 0 else { return text }
            parts.append((text as NSString).substring(with: NSRange(location: start, length: count)))
            start += count
        }
        return parts.joined(separator: #"\N"#)
    }
}
