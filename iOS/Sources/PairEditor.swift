import SwiftUI
import IrisCore

struct PairEditor: View {
    @Binding var layout: PairLayout
    @Binding var dragging: Bool
    let hasFilm: Bool
    @State private var section = 0

    private var lane: Binding<CaptionLane> { section == 0 ? $layout.lead : $layout.film }
    private func slider(_ label: String, _ value: Binding<Double>, _ range: ClosedRange<Double>) -> some View {
        VStack(spacing: 4) {
            HStack { Text(label); Spacer(); Text("\(Int(value.wrappedValue.rounded()))%").monospacedDigit() }
            Slider(value: value, in: range, step: 1, onEditingChanged: { dragging = $0 }).accessibilityLabel(label)
        }
    }
    private func colors(_ label: String, _ value: Binding<String>) -> some View {
        HStack {
            Text(label); Spacer()
            ForEach(["", "#FFFFFF", "#FFDC63", "#75DFFF", "#FFB4CD", "#000000"], id: \.self) { rgb in
                let c: Color = switch rgb {
                case "#FFFFFF": .white
                case "#FFDC63": .yellow
                case "#75DFFF": .cyan
                case "#FFB4CD": .pink
                default: .black
                }
                Button { value.wrappedValue = rgb } label: {
                    ZStack {
                        Circle().fill(c).frame(width: 22, height: 22)
                        if rgb.isEmpty { Text("原").font(.caption) }
                        Circle().stroke(value.wrappedValue == rgb ? .blue : .white.opacity(0.4), lineWidth: 2)
                    }.frame(width: 26,height: 26)
                }.accessibilityLabel(["":"原色","#FFFFFF":"白色","#FFDC63":"黄色","#75DFFF":"青色","#FFB4CD":"粉色","#000000":"黑色"][rgb]!)
            }
        }.frame(minHeight: 36)
    }
    var body: some View {
        Picker("调整对象", selection: $section) {
            Text("评论字幕").tag(0)
            if hasFilm { Text("正片字幕").tag(1); Text("布局").tag(2) }
        }.pickerStyle(.segmented)
        if section == 2 {
            Toggle("同时显示正片字幕", isOn: $layout.show)
            Toggle("正片字幕置顶", isOn: $layout.upper)
            if !layout.upper { slider("两套字幕间距", $layout.gap, 0...25) }
        } else {
            slider("字号", lane.size, 50...200)
            slider("不透明度", lane.opacity, 0...100)
            slider(section == 1 && layout.upper ? "距顶部增加" : "向上移动", lane.lift, 0...65)
            Picker("字体", selection: lane.font) {
                Text("原字体").tag("")
                Text("黑体").tag("Noto Sans SC")
                Text("宋体").tag("Noto Serif SC")
                Text("楷体").tag("LXGW WenKai Lite")
            }.pickerStyle(.segmented)
            Picker("粗细", selection: lane.bold) {
                Text("原粗细").tag(-1); Text("常规").tag(0); Text("粗体").tag(1)
            }.pickerStyle(.segmented)
            colors("字色",lane.color)
            colors("描边",lane.edge)
            slider("描边粗细",lane.outline,0...300)
            slider("背景不透明度",lane.background,0...100)
            Button("恢复这套字幕的原样") { lane.wrappedValue = CaptionLane() }.frame(minHeight: 38)
        }
        Button("恢复双字幕推荐设置") { layout = PairLayout() }.foregroundStyle(.blue).frame(minHeight: 38)
        Text("只调整对白，保留画面注释和特效。拖动时可直接看画面。").font(.caption).foregroundStyle(.secondary)
    }
}
