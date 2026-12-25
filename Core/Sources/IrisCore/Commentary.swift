import Foundation
import JavaScriptCore

public struct CaptionLane: Codable, Equatable, Sendable {
    public var font = "", color = "", edge = ""
    public var size = 100.0, opacity = 100.0, outline = 100.0, background = 0.0, lift = 0.0
    public var bold = -1
    public init() {}
}
public struct PairLayout: Codable, Equatable, Sendable {
    public var lead = CaptionLane(), film = CaptionLane()
    public var gap = 2.0
    public var upper = false, show = true
    public init() { film.size = 80; film.opacity = 75 }
}

// Evaluate only the signed, bundled layout code. Pass subtitle content as strings.
enum CommentaryASS {
    static func compose(_ lead: String, film: String, layout: PairLayout,
                        leadMS: Double, filmMS: Double, aspect: Double) throws -> String {
        guard let script = Bundle.module.url(forResource: "DualASS", withExtension: "js"),
              let js = JSContext() else { throw WebDAVError.notFound }
        js.evaluateScript(try String(contentsOf: script, encoding: .utf8))
        let settings = try JSONSerialization.jsonObject(with: JSONEncoder().encode(layout))
        let output = js.objectForKeyedSubscript("DualASS")?.invokeMethod("compose", withArguments:
            [lead, film, settings, leadMS, filmMS, aspect])
        guard js.exception == nil, let output, output.isString, let text = output.toString(),
              text.contains("Dialogue:") else { throw WebDAVError.notFound }
        return text
    }
}

public struct CommentaryFiles: Sendable {
    let film: MatchedSubtitle?
    public var hasFilm: Bool { film?.url.pathExtension == "ass" }
    func render(lead: MatchedSubtitle, layout: PairLayout, delay: Double, leadDelay: Double, aspect: Double) throws -> URL {
        let fm = FileManager.default
        let source = try String(contentsOf: lead.url, encoding: .utf8)
        let secondary = try hasFilm ? String(contentsOf: film!.url, encoding: .utf8) : ""
        let data = try CommentaryASS.compose(source, film: secondary, layout: layout, leadMS: leadDelay*1000,
            filmMS: ((film?.start ?? 0) - lead.start + delay)*1000, aspect: aspect)
        if let film, hasFilm {
            try? fm.createDirectory(at: lead.fonts, withIntermediateDirectories: true)
            for name in ["NotoSansCJKsc-Regular.otf","NotoSansCJKsc-Bold.otf"] {
                let out = lead.fonts.appendingPathComponent("Film-"+name)
                if !fm.fileExists(atPath: out.path) { try? fm.linkItem(at: film.fonts.appendingPathComponent(name), to: out) }
            }
        }
        let file = lead.url.deletingLastPathComponent().appendingPathComponent("dual-"+UUID().uuidString+".ass")
        try data.write(to: file, atomically: true, encoding: .utf8)
        return file
    }
}
