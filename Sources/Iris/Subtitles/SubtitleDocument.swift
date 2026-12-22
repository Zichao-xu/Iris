import Foundation
import CoreFoundation

/// The editable source, never the renderer's flattened representation.
/// Timing edits preserve styles, drawings, attachments, override tags and encoding.
struct SubtitleDocument: Sendable {
    enum Format: String, Codable, Sendable { case ass, ssa, srt }
    enum Failure: LocalizedError {
        case unreadable, unsupported, noEvents, malformed, beforeZero, encoding
        var errorDescription: String? {
            switch self {
            case .unreadable: "无法读取字幕文件。"
            case .unsupported: "请选择 ASS、SSA 或 SRT 字幕。"
            case .noEvents: "字幕中没有可播放的时间段。"
            case .malformed: "字幕时间格式不完整，无法安全校准。"
            case .beforeZero: "提前后有字幕早于影片起点。请减少提前量，以免丢失台词或特效。"
            case .encoding: "无法保留原字幕编码，未生成新文件。"
            }
        }
    }
    let format: Format
    let original: Data
    let text: String
    let encodingRawValue: UInt
    let prefix: Data
    let requiredFonts: [String]
    let eventCount: Int
    let lastEndMilliseconds: Int64

    init(url: URL) throws {
        try self.init(data: Data(contentsOf: url), extension: url.pathExtension)
    }

    init(data: Data, extension ext: String) throws {
        guard let format = Format(rawValue: ext.lowercased()) else { throw Failure.unsupported }
        self.format = format
        original = data
        let decoded = try Self.decode(data)
        text = decoded.0
        encodingRawValue = decoded.1.rawValue
        prefix = decoded.2
        let spans = try Self.timeSpans(in: text, format: format)
        guard !spans.isEmpty else { throw Failure.noEvents }
        eventCount = spans.count / 2
        lastEndMilliseconds = spans.map(\.milliseconds).max() ?? 0
        requiredFonts = format == .srt ? [] : Self.fonts(in: text)
    }

    /// ASS is centisecond-based; SRT is millisecond-based. Reject truncation at
    /// zero rather than silently changing animation origins or deleting events.
    func shifted(by milliseconds: Int64) throws -> Data {
        guard milliseconds != 0 else { return original }
        let spans = try Self.timeSpans(in: text, format: format)
        let precision: Int64 = format == .srt ? 1 : 10
        let delta = Int64((Double(milliseconds) / Double(precision)).rounded()) * precision
        let source = text as NSString
        let result = NSMutableString(string: text)
        for span in spans.reversed() {
            let (value, overflow) = span.milliseconds.addingReportingOverflow(delta)
            guard !overflow, value >= 0, value < 360_000_000 else { throw Failure.beforeZero }
            result.replaceCharacters(in: span.range, with: Self.formatTime(value, srt: format == .srt,
                separator: source.substring(with: span.range).contains(",") ? "," : "."))
        }
        guard let data = (result as String).data(using: String.Encoding(rawValue: encodingRawValue), allowLossyConversion: false)
        else { throw Failure.encoding }
        // UTF-16 encoders may insert their own BOM. Specific-endian encoders do not.
        return prefix + data
    }

    var fontDisplayNames: [String: String] {
        var result: [String: String] = [:]
        for line in text.components(separatedBy: .newlines) where line.hasPrefix("; Font Subset: ") {
            let parts = line.dropFirst("; Font Subset: ".count).components(separatedBy: " - ")
            if parts.count == 2 { result[parts[0]] = parts[1] + "（配套子集字体）" }
        }
        return result
    }

    var hasEmbeddedFonts: Bool { text.range(of: #"(?im)^\s*\[fonts\]\s*$"#, options: .regularExpression) != nil }

    var displayAspectRatio: Double {
        guard format != .srt else { return 16.0 / 9.0 }
        var x = 0.0, y = 0.0
        for line in text.components(separatedBy: .newlines) {
            if line.lowercased().hasPrefix("playresx:"), let value = Double(line.dropFirst(9).trimmingCharacters(in: .whitespaces)) { x = value }
            if line.lowercased().hasPrefix("playresy:"), let value = Double(line.dropFirst(9).trimmingCharacters(in: .whitespaces)) { y = value }
        }
        // Scope subtitles are authored for the active picture inside Blu-ray's
        // 16:9 frame. Legacy 4:3 script resolutions are coordinate systems.
        let aspect = y > 0 ? x/y : 0
        return aspect > 16.0/9.0 && aspect <= 3 ? aspect : 16.0/9.0
    }

    func rendererData() -> Data {
        guard format == .srt else { return Data(text.utf8) }
        var output = """
        [Script Info]
        ScriptType: v4.00+
        PlayResX: 1920
        PlayResY: 1080
        [V4+ Styles]
        Format: Name, Fontname, Fontsize, PrimaryColour, SecondaryColour, OutlineColour, BackColour, Bold, Italic, Underline, StrikeOut, ScaleX, ScaleY, Spacing, Angle, BorderStyle, Outline, Shadow, Alignment, MarginL, MarginR, MarginV, Encoding
        Style: Default,PingFang SC,48,&H00FFFFFF,&H000000FF,&H00000000,&H00000000,0,0,0,0,100,100,0,0,1,2,1,2,40,40,40,1
        [Events]
        Format: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text

        """
        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        let separated = normalized.replacingOccurrences(of: #"\n[ \t]*\n"#, with: "\n\n", options: .regularExpression)
        for block in separated.components(separatedBy: "\n\n") {
            let lines = block.components(separatedBy: "\n")
            guard let index = lines.firstIndex(where: { $0.contains("-->") }) else { continue }
            let timestamps = lines[index].components(separatedBy: "-->")
            guard timestamps.count == 2,
                let start = try? Self.time(timestamps[0].trimmingCharacters(in: .whitespaces)),
                let end = try? Self.time(timestamps[1].trimmingCharacters(in: .whitespaces).components(separatedBy: " ")[0]) else { continue }
            var body = lines.dropFirst(index+1).joined(separator: "\n")
                .replacingOccurrences(of: #"\"#, with: "\\\u{2060}")
                .replacingOccurrences(of: "{", with: #"\{"#).replacingOccurrences(of: "}", with: #"\}"#)
            for tag in ["i", "b", "u"] {
                body = body.replacingOccurrences(of: "<\(tag)>", with: "{\\\(tag)1}", options: .caseInsensitive)
                    .replacingOccurrences(of: "</\(tag)>", with: "{\\\(tag)0}", options: .caseInsensitive)
            }
            body = body.replacingOccurrences(of: #"<[^>]*>"#, with: "", options: .regularExpression)
                .replacingOccurrences(of: "&lt;", with: "<").replacingOccurrences(of: "&gt;", with: ">")
                .replacingOccurrences(of: "&nbsp;", with: #"\h"#).replacingOccurrences(of: "&amp;", with: "&")
                .replacingOccurrences(of: "\n", with: #"\N"#)
            output += "Dialogue: 0,\(Self.formatTime(start, srt: false, separator: ".")),\(Self.formatTime(end, srt: false, separator: ".")),Default,,0,0,0,,\(body)\n"
        }
        return Data(output.utf8)
    }

    private struct Span { let range: NSRange; let milliseconds: Int64 }

    private static func timeSpans(in text: String, format: Format) throws -> [Span] {
        let source = text as NSString
        var spans: [Span] = []
        if format == .srt {
            let expression = try NSRegularExpression(pattern: #"(?m)^\s*(\d+:\d{2}:\d{2}[,.]\d{3})\s*-->\s*(\d+:\d{2}:\d{2}[,.]\d{3})[^\r\n]*$"#)
            for match in expression.matches(in: text, range: NSRange(location: 0, length: source.length)) {
                let start = try time(source.substring(with: match.range(at: 1)))
                let end = try time(source.substring(with: match.range(at: 2)))
                guard end > start else { throw Failure.malformed }
                spans += [Span(range: match.range(at: 1), milliseconds: start), Span(range: match.range(at: 2), milliseconds: end)]
            }
            let arrows = text.components(separatedBy: "-->").count - 1
            guard arrows == spans.count / 2 else { throw Failure.malformed }
        } else {
            var section = ""
            var fields = ["layer", "start", "end", "style", "name", "marginl", "marginr", "marginv", "effect", "text"]
            source.enumerateSubstrings(in: NSRange(location: 0, length: source.length), options: .byLines) { line, lineRange, _, _ in
                guard let line else { return }
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                if trimmed.hasPrefix("[") { section = trimmed.lowercased(); return }
                guard section == "[events]" else { return }
                if trimmed.lowercased().hasPrefix("format:") {
                    fields = trimmed.dropFirst(7).split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
                    return
                }
                guard trimmed.lowercased().hasPrefix("dialogue:") || trimmed.lowercased().hasPrefix("comment:") else { return }
                guard let colon = line.firstIndex(of: ":") else { return }
                let body = String(line[line.index(after: colon)...])
                let pieces = body.split(separator: ",", maxSplits: max(0, fields.count - 1), omittingEmptySubsequences: false)
                guard pieces.count == fields.count,
                      let a = fields.firstIndex(of: "start"), let b = fields.firstIndex(of: "end"),
                      let start = try? time(String(pieces[a]).trimmingCharacters(in: .whitespaces)),
                      let end = try? time(String(pieces[b]).trimmingCharacters(in: .whitespaces)), end > start else {
                    spans.append(Span(range: NSRange(location: NSNotFound, length: 0), milliseconds: -1)); return
                }
                let bodyStart = (line as NSString).range(of: ":").location + 1
                var offset = bodyStart
                for (index, piece) in pieces.enumerated() {
                    let raw = String(piece)
                    if index == a || index == b {
                        let local = (raw as NSString).range(of: raw.trimmingCharacters(in: .whitespaces))
                        spans.append(Span(range: NSRange(location: lineRange.location + offset + local.location, length: local.length), milliseconds: index == a ? start : end))
                    }
                    offset += (raw as NSString).length + 1
                }
            }
            guard !spans.contains(where: { $0.milliseconds < 0 }) else { throw Failure.malformed }
            spans.sort { $0.range.location < $1.range.location }
        }
        return spans
    }

    private static func time(_ value: String) throws -> Int64 {
        let parts = value.replacingOccurrences(of: ",", with: ".").split(separator: ":")
        guard parts.count == 3, let h = Int64(parts[0]), let m = Int64(parts[1]), let sec = Double(parts[2]),
              h >= 0, h < 100, m >= 0, m < 60, sec.isFinite, sec >= 0, sec < 60 else { throw Failure.malformed }
        return h * 3_600_000 + m * 60_000 + Int64((sec * 1000).rounded())
    }

    private static func formatTime(_ ms: Int64, srt: Bool, separator: String) -> String {
        if srt { return String(format: "%02lld:%02lld:%02lld%@%03lld", ms / 3_600_000, ms / 60_000 % 60, ms / 1000 % 60, separator, ms % 1000) }
        return String(format: "%lld:%02lld:%02lld.%02lld", ms / 3_600_000, ms / 60_000 % 60, ms / 1000 % 60, ms % 1000 / 10)
    }

    private static func decode(_ data: Data) throws -> (String, String.Encoding, Data) {
        let boms: [(Data, String.Encoding)] = [(Data([0xEF,0xBB,0xBF]), .utf8), (Data([0xFF,0xFE]), .utf16LittleEndian), (Data([0xFE,0xFF]), .utf16BigEndian)]
        for (bom, encoding) in boms where data.starts(with: bom) {
            guard let text = String(data: data.dropFirst(bom.count), encoding: encoding) else { throw Failure.unreadable }
            return (text, encoding, bom)
        }
        let gb = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)))
        for encoding in [String.Encoding.utf8, gb] {
            if let text = String(data: data, encoding: encoding) { return (text, encoding, Data()) }
        }
        throw Failure.unreadable
    }

    private static func fonts(in text: String) -> [String] {
        var section = "", fields: [String] = [], names = Set<String>()
        for raw in text.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("[") { section = line.lowercased() }
            if section.hasPrefix("[v4") {
                if line.hasPrefix("Format:") { fields = line.dropFirst(7).split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces).lowercased() } }
                if line.hasPrefix("Style:"), let index = fields.firstIndex(of: "fontname") {
                    let values = line.dropFirst(6).split(separator: ",", omittingEmptySubsequences: false)
                    if index < values.count { names.insert(values[index].trimmingCharacters(in: .whitespaces)) }
                }
            }
        }
        if let regex = try? NSRegularExpression(pattern: #"\\fn([^\\}]+)"#) {
            let source = text as NSString
            for match in regex.matches(in: text, range: NSRange(location: 0, length: source.length)) { names.insert(source.substring(with: match.range(at: 1)).trimmingCharacters(in: .whitespaces)) }
        }
        return names.filter { !$0.isEmpty }.sorted()
    }
}
