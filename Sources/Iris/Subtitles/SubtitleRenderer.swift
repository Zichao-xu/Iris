import Foundation
import CASSBridge

struct SubtitleBitmap: Sendable {
    let bytes: Data
    let x: Int, y: Int, width: Int, height: Int
    let canvasWidth: Int, canvasHeight: Int
}
struct SubtitleRenderResult: Sendable {
    let changed: Bool
    let bitmap: SubtitleBitmap?
    let nextUpdateMilliseconds: Int64
}

/// The only rendering contract the subtitle session knows. Engine-specific
/// pointers and font caches never escape this actor or enter the library.
protocol SubtitleRendering: Sendable {
    func prepare(data: Data, fontsDirectory: URL) async throws -> UUID
    func render(token: UUID, width: Int, height: Int, milliseconds: Int64, frameInterval: Int) async throws -> SubtitleRenderResult
    func discard(_ token: UUID) async
}

extension SubtitleRendering {
    func render(token: UUID, width: Int, height: Int, milliseconds: Int64) async throws -> SubtitleRenderResult {
        try await render(token: token, width: width, height: height, milliseconds: milliseconds, frameInterval: 41)
    }
}

actor ASSSubtitleRenderer: SubtitleRendering {
    enum Failure: LocalizedError {
        case initialize, load, render
        var errorDescription: String? {
            switch self {
            case .initialize: "字幕渲染引擎未能初始化。视频播放不受影响。"
            case .load: "无法载入字幕特效，请检查字幕格式。"
            case .render: "字幕画面生成失败。请减小窗口或重新载入字幕。"
            }
        }
    }
    private var states: [UUID: OpaquePointer] = [:]
    isolated deinit { for pointer in states.values { assbridge_destroy(pointer) } }
    func prepare(data: Data, fontsDirectory: URL) throws -> UUID {
        guard let pointer = fontsDirectory.path.withCString({ assbridge_create($0) }) else { throw Failure.initialize }
        let result = data.withUnsafeBytes { raw in
            assbridge_load(pointer, raw.bindMemory(to: CChar.self).baseAddress, data.count)
        }
        guard result == 0 else { assbridge_destroy(pointer); throw Failure.load }
        let token = UUID()
        states[token] = pointer
        return token
    }
    func render(token: UUID, width: Int, height: Int, milliseconds: Int64, frameInterval: Int) throws -> SubtitleRenderResult {
        guard let pointer = states[token] else { throw Failure.load }
        assbridge_set_frame_interval(pointer, Int32(frameInterval))
        let status = assbridge_render(pointer, Int32(width), Int32(height), milliseconds)
        guard status >= 0 else { throw Failure.render }
        let next = assbridge_next_update(pointer, milliseconds)
        guard status > 0 else { return .init(changed: false, bitmap: nil, nextUpdateMilliseconds: next) }
        let w = Int(assbridge_width(pointer)), h = Int(assbridge_height(pointer))
        guard w > 0, h > 0, let bytes = assbridge_pixels(pointer) else {
            return .init(changed: true, bitmap: nil, nextUpdateMilliseconds: next)
        }
        return .init(changed: true, bitmap: SubtitleBitmap(bytes: Data(bytes: bytes, count: w*h*4),
            x: Int(assbridge_x(pointer)), y: Int(assbridge_y(pointer)), width: w, height: h, canvasWidth: width, canvasHeight: height),
            nextUpdateMilliseconds: next)
    }
    func discard(_ token: UUID) {
        if let pointer = states.removeValue(forKey: token) { assbridge_destroy(pointer) }
    }
}
