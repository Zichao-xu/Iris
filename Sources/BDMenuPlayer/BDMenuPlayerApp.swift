import SwiftUI

@main
struct BDMenuPlayerApp: App {
    @StateObject private var model = AppModel()

    var body: some Scene {
        WindowGroup {
            ContentView(model: model)
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1280, height: 720)
        .commands {
            CommandMenu("播放") {
                Button("播放/暂停") { model.playback.togglePause() }
                    .keyboardShortcut(.space, modifiers: [])
                Button("后退 10 秒") { model.playback.seek(by: -10) }
                    .keyboardShortcut("j", modifiers: [])
                Button("前进 10 秒") { model.playback.seek(by: 10) }
                    .keyboardShortcut("l", modifiers: [])
                Button("静音") { model.playback.toggleMute() }
                    .keyboardShortcut("m", modifiers: [])
                Button("打开光盘菜单") { model.playback.navigate(.popup) }
                    .keyboardShortcut("p", modifiers: [])
                Button("关闭光盘菜单") { model.playback.navigate(.popup) }
                    .keyboardShortcut(.delete, modifiers: [])
                Button("菜单向上") { model.playback.navigate(.up) }
                    .keyboardShortcut(.upArrow, modifiers: [])
                Button("菜单向下") { model.playback.navigate(.down) }
                    .keyboardShortcut(.downArrow, modifiers: [])
                Button("菜单向左/后退 10 秒") { model.playback.leftArrowAction() }
                    .keyboardShortcut(.leftArrow, modifiers: [])
                Button("菜单向右/前进 10 秒") { model.playback.rightArrowAction() }
                    .keyboardShortcut(.rightArrow, modifiers: [])
                Button("确认菜单项目") { model.playback.navigate(.activate) }
                    .keyboardShortcut(.return, modifiers: [])
                Divider()
                Button("字幕提前 0.5 秒") { model.subtitles.adjustDelay(by: -500) }
                    .keyboardShortcut("g", modifiers: [])
                Button("字幕延后 0.5 秒") { model.subtitles.adjustDelay(by: 500) }
                    .keyboardShortcut("h", modifiers: [])
                Button("字幕提前 5 秒") { model.subtitles.adjustDelay(by: -5_000) }
                    .keyboardShortcut("g", modifiers: [.shift])
                Button("字幕延后 5 秒") { model.subtitles.adjustDelay(by: 5_000) }
                    .keyboardShortcut("h", modifiers: [.shift])
                Divider()
                Button("上一章") { model.playback.previousChapter() }
                    .keyboardShortcut(.pageUp, modifiers: [])
                Button("下一章") { model.playback.nextChapter() }
                    .keyboardShortcut(.pageDown, modifiers: [])
                Button("停止") { model.playback.stop() }
                    .keyboardShortcut(".", modifiers: [.command])
                Divider()
                Button("切换全屏") { model.playback.toggleFullScreen() }
                    .keyboardShortcut("f", modifiers: [])
            }
            CommandGroup(after: .importExport) {
                Button("选择外挂字幕…") {
                    model.chooseSubtitle()
                }
                .keyboardShortcut("o", modifiers: [.command, .shift])
            }
        }
    }
}
