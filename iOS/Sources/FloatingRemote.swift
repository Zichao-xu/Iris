import SwiftUI
import IrisCore

enum RemotePage { case dot, mini, full, quick }

struct FloatingRemote<Quick: View>: View {
    @Binding var page: RemotePage
    @Binding var dotBounds: CGRect
    @Environment(\.playerCamera) private var camera
    let transport: CGFloat
    let menu: Bool
    let popup: Bool
    let colours: Bool
    let enabled: Bool
    let delay: Duration
    let press: (DiscKey) -> Void
    @ViewBuilder let quick: () -> Quick

    @AppStorage("remote.wide.right") private var wideRight = true
    @AppStorage("remote.tall.right") private var tallRight = true
    @AppStorage("remote.wide.y") private var wideY = 0.5
    @AppStorage("remote.tall.y") private var tallY = 1.0
    @AppStorage("remote.pin") private var pin = false
    @AppStorage("remote.swipe") private var swipe = false
    @GestureState private var drag = CGSize.zero
    @State private var idle = false
    @State private var measured = CGSize.zero
    @State private var pulses = 0
    @State private var automatic = false
    private let unit = PlayerCamera.target

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width, h = geo.size.height
            let wide = w > h
            let right = wide ? wideRight : tallRight
            let edge = min(w, page == .dot ? unit : measured.width)
            let margin = min(h/2, (page == .dot ? unit : measured.height)/2)
            let bottom = h-margin-(page == .dot ? transport : 0)
            let preferredY = max(margin, min(bottom, h * (wide ? wideY : tallY)))
            let zone = camera.local(to: geo.frame(in: .global))
            let onSensorSide = right == camera.right && !zone.isNull
            let y = page == .dot && onSensorSide ? dotCenter(preferredY, height: h, zone: zone) : preferredY
            let intersects = onSensorSide && y + margin > zone.minY && y - margin < zone.maxY
            let clearance = intersects ? zone.width : 0
            let x = right ? w-edge/2 : edge/2
            let move = DragGesture(coordinateSpace: .global)
                .updating($drag) { v, state, _ in state = v.translation }
                .onEnded { v in
                    let side = x + v.translation.width > w/2
                    let fraction = min(1, max(0, (y+v.translation.height)/max(1,h)))
                    if wide { wideRight = side; wideY = fraction }
                    else { tallRight = side; tallY = fraction }
                    pulses += 1
                }
            if page != .dot {
                Color.clear.contentShape(Rectangle()).ignoresSafeArea().onTapGesture { page = .dot }
            }
            Group {
                if page == .dot {
                    let faded = idle && drag == .zero
                    Image(systemName: "dpad.fill").font(.title2)
                        .frame(width: unit, height: unit).background(.ultraThinMaterial, in: Circle())
                        .offset(x: faded ? (right ? 1 : -1) * unit/3 : 0)
                        .opacity(faded ? 0.32 : 0.85).contentShape(Rectangle())
                        .gesture(move.exclusively(before: LongPressGesture().exclusively(before: TapGesture()))
                            .onEnded { v in
                                switch v {
                                case .second(.first): page = .quick
                                case .second(.second): page = .mini
                                default: break
                                }
                            })
                        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { dotBounds = $0 }
                        .onDisappear { dotBounds = .null }
                        .accessibilityElement().accessibilityLabel("悬浮遥控器").accessibilityAddTraits(.isButton)
                        .accessibilityAction { page = .mini }
                        .accessibilityAction(named: "观影快捷设置") { page = .quick }
                        .task(id: pulses) {
                            idle = false
                            do { try await Task.sleep(for: delay); idle = true } catch {}
                        }
                } else {
                    VStack(spacing: 0) {
                        HStack(spacing: 0) {
                            key("固定", pin ? "pin.fill" : "pin") { pin.toggle() }
                            Capsule().fill(.secondary).frame(width: unit, height: 5)
                                .frame(maxWidth: .infinity).frame(height: unit).contentShape(Rectangle()).gesture(move)
                            key("收起", "xmark") { page = .dot }
                        }.clearCamera()
                        ViewThatFits(in: .vertical) {
                            content.fixedSize(horizontal: false, vertical: true)
                            ScrollView { content }
                        }
                    }
                    .padding(.horizontal, 8).padding(.bottom, 8)
                    .frame(width: min(w, clearance + (page == .quick ? unit*6 : page == .full ? unit*5+16 : unit*4+16)))
                    .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 22))
                    .onGeometryChange(for: CGSize.self) { $0.size } action: { measured = $0 }
                }
            }
            .position(x: min(w-edge/2,max(edge/2,x+drag.width)),
                      y: min(h-margin,max(margin,y+drag.height)))
        }
        .padding(8)
        .foregroundStyle(.white)
        .sensoryFeedback(.impact(weight: .light), trigger: pulses)
        .animation(.default, value: idle)
        .onChange(of: menu, initial: true) { _, active in
            if active && enabled && page != .quick {
                if page == .dot { page = .mini }
                automatic = true
            }
            if !active && automatic && !pin { page = .dot }
            if !active { automatic = false }
        }
        .onChange(of: page) { _, next in
            if next == .dot || next == .quick { automatic = false }
        }
    }

    private func dotCenter(_ y: CGFloat, height: CGFloat, zone: CGRect) -> CGFloat {
        let radius = unit/2
        guard y + radius > zone.minY, y - radius < zone.maxY else { return y }
        return y <= zone.midY ? max(radius, zone.minY-radius) : min(height-radius, zone.maxY+radius)
    }

    @ViewBuilder private var content: some View {
        if page == .quick {
            VStack(spacing: 12) {
                Text("观影快捷设置").font(.headline)
                VStack(spacing: 12) { quick() }.frame(maxWidth: .infinity).clearCamera()
                Toggle("手势方向板", isOn: $swipe).clearCamera()
                Button("返回方向键") { page = .mini }.frame(maxWidth: .infinity).clearCamera()
            }.buttonStyle(.bordered).font(.subheadline)
        } else {
            VStack(spacing: 0) {
                VStack(spacing: 0) {
                    if swipe {
                        Text("滑动选方向\n轻点确定 · 长按设置").font(.footnote).multilineTextAlignment(.center)
                            .frame(maxWidth: .infinity).frame(height: unit*3)
                            .background(.white.opacity(0.1), in: RoundedRectangle(cornerRadius: 12))
                            .gesture(DragGesture().exclusively(before: LongPressGesture().exclusively(before: TapGesture()))
                                .onEnded { value in
                                    switch value {
                                    case .first(let v):
                                        let d = v.translation
                                        send(abs(d.width) > abs(d.height) ? (d.width > 0 ? .right : .left) : (d.height > 0 ? .down : .up))
                                    case .second(.first): page = .quick
                                    case .second(.second): send(.enter)
                                    }
                                })
                    } else {
                        key("上", "chevron.up") { send(.up) }
                        HStack(spacing: 8) {
                            key("左", "chevron.left") { send(.left) }
                            key("确定", "checkmark.circle.fill") { send(.enter) }
                            key("右", "chevron.right") { send(.right) }
                        }
                        key("下", "chevron.down") { send(.down) }
                    }
                }.frame(maxWidth: .infinity).clearCamera()
                HStack(spacing: 0) {
                    key("主菜单", "opticaldisc") { send(.topMenu) }
                    if popup { key("弹出或关闭菜单", "menucard") { send(.popup) } }
                    key("观影快捷设置", "slider.horizontal.3") { page = .quick }
                    key("数字键", page == .full ? "chevron.compact.up" : "number") { page = page == .full ? .mini : .full }
                }.frame(maxWidth: .infinity).clearCamera()
                if page == .full {
                    if colours {
                        HStack {
                            colour("红", .red, .red)
                            colour("绿", .green, .green)
                            colour("黄", .yellow, .yellow)
                            colour("蓝", .blue, .blue)
                        }.frame(maxWidth: .infinity).clearCamera()
                    }
                    ForEach(0..<2) { row in
                        HStack(spacing: 0) {
                            ForEach(1...5, id: \.self) { column in
                                let digit = (row*5+column)%10
                                Button {
                                    if let key = DiscKey(rawValue: DiscKey.zero.rawValue + UInt32(digit)) { send(key) }
                                } label: {
                                    Text(String(digit)).frame(maxWidth: .infinity, minHeight: unit).contentShape(Rectangle())
                                }
                            }
                        }.clearCamera()
                    }
                }
            }
        }
    }

    private func colour(_ name: String, _ tint: Color, _ code: DiscKey) -> some View {
        Button { send(code) } label: {
            Capsule().fill(tint).frame(width: unit, height: 16).frame(height: unit).contentShape(Rectangle())
        }.accessibilityLabel(name)
    }

    private func send(_ key: DiscKey) { pulses += 1; press(key) }
    private func key(_ name: String, _ icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).font(.title3).frame(width: unit, height: unit).contentShape(Rectangle())
        }.accessibilityLabel(name)
    }
}
