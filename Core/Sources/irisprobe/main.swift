import CoreGraphics
import Foundation
import ImageIO
import IrisCore
import IrisMPV

// irisprobe <folder | file.m2ts | http://user:pass@host/path> <steps...>
// steps: a number waits that many seconds; up down left right enter popup top;
// tap:x,y (0...1); seek:seconds; chapter:n; shot:file.png; stats
let arguments = Array(CommandLine.arguments.dropFirst())
guard let place = arguments.first else { print("irisprobe <disc> <steps…>"); exit(2) }

let isFile = SourceEntry(name: place, isDirectory: false).isVideo
let source: DiscSource
if place.hasPrefix("http"), var parts = URLComponents(string: place) {
    let user = parts.user ?? "", password = parts.password ?? "", path = parts.path
    parts.user = nil; parts.password = nil; parts.path = "/"
    source = WebDAVDiscSource(client: WebDAVClient(server: .init(url: parts.url!, user: user), password: password), path: isFile ? (path as NSString).deletingLastPathComponent : path)
} else {
    source = LocalDiscSource(root: URL(fileURLWithPath: isFile ? (place as NSString).deletingLastPathComponent : place))
}

let engine = MPVEngine(headless: true, log: true)
let name = (place as NSString).lastPathComponent
let player = isFile
    ? DiscPlayer(source: source, file: name, engine: engine)
    : DiscPlayer(source: source, engine: engine)
setvbuf(stdout, nil, _IOLBF, 0)
let started = Date()
@MainActor func report(_ step: String) {
    print(String(format: "%6.2fs  %-14@ title=%d pl=%d menu=%d popup=%d time=%.2f/%.2f video=%.0fx%.0f overlay=%@ gen=%d fail=%@",
                 Date().timeIntervalSince(started), step as NSString, player.title, player.playlist, player.menuVisible ? 1 : 0, player.popupAvailable ? 1 : 0,
                 player.time, player.duration, player.videoSize.width, player.videoSize.height,
                 player.overlay.map { "\($0.width)x\($0.height)" } ?? "-", Int(player.engine.generation), player.failure.map { "\($0)" } ?? "-"))
}

let keys: [String: DiscKey] = ["up": .up, "down": .down, "left": .left, "right": .right, "enter": .enter, "popup": .popup, "top": .topMenu]
for step in arguments.dropFirst() {
    if let seconds = Double(step) { try await Task.sleep(for: .seconds(seconds)) }
    else if let key = keys[step] { player.press(key); try await Task.sleep(for: .milliseconds(600)) }
    else if step == "stats" { print("        ", player.engine.statistics) }
    else {
        let parts = step.split(separator: ":", maxSplits: 1).map(String.init)
        let numbers = parts.last!.split(separator: ",").compactMap { Double($0) }
        switch parts[0] {
        case "tap": player.tap(CGPoint(x: numbers[0], y: numbers[1]))
        case "seek": player.seek(to: numbers[0])
        case "chapter": player.chapter(Int(numbers[0]))
        case "shot":
            if let image = player.overlay, let out = CGImageDestinationCreateWithURL(URL(fileURLWithPath: parts[1]) as CFURL, "public.png" as CFString, 1, nil) {
                CGImageDestinationAddImage(out, image, nil); CGImageDestinationFinalize(out)
            }
        default: print("unknown step \(step)"); exit(2)
        }
        try await Task.sleep(for: .milliseconds(600))
    }
    report(step)
}
player.close()
try await Task.sleep(for: .milliseconds(500))
