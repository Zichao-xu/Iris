import Foundation

/// Merges only explicitly confirmed timelines. No font rewriting or silent
/// duration-based episode joins. Single files bypass this operation entirely.
enum SubtitleComposer {
    enum Failure: LocalizedError {
        case incompatible, offsets, styleConflict, attachmentConflict
        var errorDescription: String? {
            switch self {
            case .incompatible: "多文件合并需要相同格式、画幅、渲染设置和样式字段的 ASS/SSA 字幕。可以分别加载这些文件。"
            case .offsets: "请确认每份字幕在光盘中的开始时间，第一份从 0 秒开始。"
            case .styleConflict: "字幕包含同名但不同的样式，无法无损合并。请先统一样式或分别加载。"
            case .attachmentConflict: "字幕含有不同的字体或图像附件，请分别加载，避免丢失特效资源。"
            }
        }
    }

    static func merge(urls: [URL], offsetsMilliseconds: [Int64]) throws -> (Data, SubtitleDocument.Format) {
        guard urls.count > 1, urls.count == offsetsMilliseconds.count, offsetsMilliseconds.first == 0,
              zip(offsetsMilliseconds, offsetsMilliseconds.dropFirst()).allSatisfy({ $0 <= $1 }) else { throw Failure.offsets }
        let sources = try urls.map(SubtitleDocument.init(url:))
        guard let first = sources.first, first.format != .srt, sources.allSatisfy({ $0.format == first.format }) else { throw Failure.incompatible }
        let shifted = try zip(sources, offsetsMilliseconds).map { document, offset in
            try SubtitleDocument(data: document.shifted(by: offset), extension: document.format.rawValue).text
        }
        let parts = shifted.map(sections)
        let styleKey = first.format == .ssa ? "[v4 styles]" : "[v4+ styles]"
        let firstParts = parts[0]
        func format(_ lines: [String]?) -> String? { lines?.first { $0.lowercased().hasPrefix("format:") } }
        func renderingProperties(_ lines: [String]?) -> [String: String] {
            let keys: Set<String> = ["scripttype", "playresx", "playresy", "layoutresx", "layoutresy", "wrapstyle", "scaledborderandshadow", "collisions", "timer", "ycbcr matrix", "playdepth"]
            var properties: [String: String] = [:]
            for line in lines ?? [] {
                let pair = line.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
                guard pair.count == 2 else { continue }
                let key = pair[0].trimmingCharacters(in: .whitespaces).lowercased()
                if keys.contains(key) { properties[key] = pair[1].trimmingCharacters(in: .whitespaces) }
            }
            return properties
        }
        for part in parts.dropFirst() {
            guard format(part[styleKey]) == format(firstParts[styleKey]),
                  format(part["[events]"]) == format(firstParts["[events]"]),
                  renderingProperties(part["[script info]"]) == renderingProperties(firstParts["[script info]"]) else { throw Failure.incompatible }
            for key in ["[fonts]", "[graphics]"] where part[key] != nil && part[key] != firstParts[key] { throw Failure.attachmentConflict }
        }
        let styleFields = (format(firstParts[styleKey]) ?? "").dropFirst(7).split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
        guard let nameIndex = styleFields.firstIndex(of: "name") else { throw Failure.incompatible }
        var styles: [String: String] = [:], styleOrder: [String] = [], events: [String] = []
        for part in parts {
            for line in part[styleKey] ?? [] where line.hasPrefix("Style:") {
                let fields = line.dropFirst(6).split(separator: ",", omittingEmptySubsequences: false)
                guard fields.count > nameIndex else { throw Failure.incompatible }
                let name = fields[nameIndex].trimmingCharacters(in: .whitespaces)
                if let previous = styles[name], previous != line { throw Failure.styleConflict }
                if styles[name] == nil { styles[name] = line; styleOrder.append(name) }
            }
            events += (part["[events]"] ?? []).filter { !$0.lowercased().hasPrefix("format:") }
        }
        // Use the original first document as the skeleton, retaining all other
        // sections including encoded fonts, graphics and editor metadata.
        var lines: [String] = [], section = "", emittedStyles = false, emittedEvents = false
        for line in shifted[0].components(separatedBy: "\n") {
            let clean = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if clean.hasPrefix("[") { section = clean.lowercased(); lines.append(line); continue }
            if section == styleKey {
                if !emittedStyles {
                    lines += [format(firstParts[styleKey]) ?? ""] + styleOrder.compactMap { styles[$0] }
                    emittedStyles = true
                }
            } else if section == "[events]" {
                if !emittedEvents { lines += [format(firstParts["[events]"]) ?? ""] + events; emittedEvents = true }
            } else { lines.append(line) }
        }
        guard emittedEvents else { throw SubtitleDocument.Failure.noEvents }
        let data = Data(lines.joined(separator: "\n").utf8)
        _ = try SubtitleDocument(data: data, extension: first.format.rawValue)
        return (data, first.format)
    }

    static func suggestedOffsets(fileCount: Int, disc: DiscTechnicalInfo) -> [Int64] {
        let chapters = disc.mainChapterStarts.filter { $0 > 1 && $0 < disc.mainDuration - 1 }
        return (0..<fileCount).map { index in
            guard index > 0, disc.mainDuration > 0 else { return 0 }
            let target = disc.mainDuration * Double(index) / Double(fileCount)
            return Int64(((chapters.min(by: { abs($0 - target) < abs($1 - target) }) ?? target) * 1000).rounded())
        }
    }
    private static func sections(_ text: String) -> [String: [String]] {
        var result: [String: [String]] = [:], section = ""
        for line in text.components(separatedBy: "\n") {
            let clean = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if clean.hasPrefix("[") { section = clean.lowercased(); result[section] = [] }
            else { result[section, default: []].append(line.trimmingCharacters(in: .newlines)) }
        }
        return result
    }
}
