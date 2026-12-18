import SwiftUI

struct PhotoAssistant: View {
    let event: LifeEvent
    @Environment(Library.self) private var library
    @AppStorage("assistantX") private var x = 1.0
    @AppStorage("assistantY") private var y = 0.82
    @GestureState private var offset: CGSize = .zero
    @State private var request: Request?
    #if os(macOS)
    private var recipient: String { "使用已保存的接口" }
    #else
    @State private var target: APIProfile?
    private var recipient: String { (try? target?.endpoint().host) ?? "未配置" }
    #endif
    private struct Request: Identifiable {
        let id = UUID()
        let base: Analysis?
        #if os(macOS)
        let direct: Bool
        #else
        let destination: APIProfile?
        #endif
    }
    private var record: ProcessingRecord? { library.service.records[event.id] }
    private func open(_ quick: Bool) {
        guard request == nil else { return }
        #if os(macOS)
        request = Request(base: record?.latest(for: event), direct: quick && record?.hasActiveJob != true)
        #else
        request = Request(base: record?.latest(for: event), destination: quick && record?.hasActiveJob != true ? target : nil)
        #endif
    }
    var body: some View {
        GeometryReader { proxy in
            let inset = AssistantGlass.diameter / 2 + DS.gap
            let width = max(1, proxy.size.width - 2 * inset)
            let height = max(1, proxy.size.height - 2 * inset)
            let drag = DragGesture(minimumDistance: 7, coordinateSpace: .global)
                .updating($offset) { value, state, _ in state = value.translation }
                .onEnded { value in
                    x = min(1, max(0, x + value.translation.width / width))
                    y = min(1, max(0, y + value.translation.height / height))
                }
            let tap = TapGesture(count: 2).onEnded { open(true) }
                .exclusively(before: TapGesture().onEnded { open(false) })
            AssistantGlass()
            .contentShape(Circle())
            .gesture(drag.exclusively(before: tap))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("外部 AI，" + recipient)
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { open(false) }
            .accessibilityAction(named: "直接发送照片和说明") { open(true) }
            .position(x: inset + min(width, max(0, x * width + offset.width)),
                      y: inset + min(height, max(0, y * height + offset.height)))
        }
        #if os(macOS)
        .daymarkSheet(item: $request) { request in
            SendPreview(event: event, base: request.base, direct: request.direct)
        }
        #else
        .task { target = try? ProfileStore.read() }
        .daymarkSheet(item: $request) { request in
            SendPreview(event: event, base: request.base, quickTarget: request.destination)
        }
        #endif
    }
}

private struct AssistantGlass: View {
    static let diameter: CGFloat = 58
    @Environment(\.daymarkTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @Environment(\.scenePhase) private var phase

    @ViewBuilder private var lens: some View {
        if opaque {
            Circle().fill(theme.swatch)
        } else if #available(iOS 26, macOS 26, *) {
            Circle().fill(.clear).glassEffect(.regular.tint(theme.swatch.opacity(0.76)).interactive(), in: Circle())
        } else {
            Circle().fill(.ultraThinMaterial).overlay(Circle().fill(theme.swatch.opacity(0.78)))
        }
    }

    var body: some View {
        ZStack {
            lens
            GlassHighlights(animated: !reduceMotion && phase == .active, tint: theme.swatch)
                .allowsHitTesting(false)
            Image(systemName: "sparkle")
                .font(.system(size: 25, weight: .semibold))
                .foregroundStyle(.white)
                .shadow(color: .black.opacity(0.26), radius: 2, y: 1)
        }
        .frame(width: Self.diameter, height: Self.diameter)
        .shadow(color: theme.swatch.opacity(0.32), radius: 9, y: 5)
        .shadow(color: .black.opacity(0.12), radius: 3, y: 2)
    }
}

private struct GlassHighlights: View {
    let animated: Bool
    let tint: Color
    // Separate speeds and radial motion produce overlapping waves without rotating the lens.
    private var lights: [Color] {
        var hue: CGFloat = 0
        #if os(macOS)
        NSColor(tint).usingColorSpace(.sRGB)?.getHue(&hue, saturation: nil, brightness: nil, alpha: nil)
        #else
        UIColor(tint).getHue(&hue, saturation: nil, brightness: nil, alpha: nil)
        #endif
        return [-0.19, 0.15, -0.065, 0.055].map { offset in
            Color(hue: (Double(hue) + offset + 1).truncatingRemainder(dividingBy: 1),
                  saturation: 0.82, brightness: 1)
        }
    }

    var body: some View {
        let palette = lights
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: !animated)) { tick in
            let time = animated ? tick.date.timeIntervalSinceReferenceDate : 0
            Canvas { context, size in
                let disk = Path(ellipseIn: CGRect(origin: .zero, size: size))
                let r = size.width / 2
                let center = CGPoint(x: r, y: r)
                context.fill(disk, with: .color(tint.opacity(0.48)))
                for (index, color) in palette.enumerated() {
                    let i = Double(index)
                    let pulse = sin(time * (1.38 + i * 0.17) + i * 2.3)
                    let angle = i * 1.57 + (index.isMultiple(of: 2) ? 0.86 : -0.58) * time
                        + 0.72 * sin(time * (0.81 + 0.08 * i) + i)
                    let distance = r * (0.90 + 0.13 * pulse)
                    let point = CGPoint(x: r + cos(angle) * distance, y: r + sin(angle) * distance)
                    let glow = Gradient(colors: [.white.opacity(0.82), color, color.opacity(0.55), color.opacity(0)])
                    context.fill(disk, with: .radialGradient(glow, center: point, startRadius: 0,
                                                             endRadius: r * (0.93 + 0.21 * pulse)))
                }
                let core = Gradient(colors: [tint, tint.opacity(0.7), tint.opacity(0)])
                context.fill(disk, with: .radialGradient(core, center: center, startRadius: 0, endRadius: r))
                let shade = Gradient(colors: [.black.opacity(0.26), .black.opacity(0.16), .clear])
                context.fill(disk, with: .radialGradient(shade, center: center, startRadius: 0, endRadius: r * 0.8))
            }
        }
        .overlay {
            Circle().strokeBorder(LinearGradient(colors: [.white, .white.opacity(0.12), .white.opacity(0.76)],
                                                 startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 1)
        }
    }
}

struct PromptSettings: View {
    @AppStorage("photoPromptRules") private var data = Data()
    @State private var tag = ""
    @State private var text = ""
    private var overrides: [String:String] {
        (try? JSONDecoder().decode([String:String].self, from: data)) ?? [:]
    }
    private var key: String? {
        let keys = PhotoRules.tags([tag])
        return keys.count == 1 && tag.count <= 25 ? keys.first : nil
    }
    private func save(_ value: String?) {
        guard let key else { return }
        var updated = overrides
        updated[key] = value
        if let bytes = try? JSONEncoder().encode(updated) { data = bytes }
        tag = ""
        text = ""
    }
    var body: some View {
        Form {
            Section {
                TextField("标签，如 咖啡", text: $tag)
                TextField("匹配后追加的要求", text: $text, axis: .vertical).lineLimit(3...8)
                Button("保存标签提示词") { save(text) }
                    .disabled(key == nil || text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || text.count > 500)
                if let key, overrides[key] != nil {
                    Button(PhotoPrompt.defaults[key] == nil ? "删除自定义规则" : "恢复默认规则", role: .destructive) { save(nil) }
                }
            } footer: {
                Text("一次填写一个标签，提示词最多 500 字。仅保存在本机，外发照片时会附上所有匹配的要求。请勿填入密钥或隐私信息。")
            }
            Section("点选规则进行修改") {
                let rules = PhotoPrompt.rules(data)
                ForEach(rules.keys.sorted(), id: \.self) { name in
                    Button {
                        tag = name
                        text = rules[name] ?? ""
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("#" + name).bold()
                            Text(verbatim: rules[name] ?? "").font(.subheadline).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            Section("所有照片的基础提示词") { Text(PhotoPrompt.general).font(.callout) }
        }.pageTitle("标签提示词")
    }
}

struct PhotoResultEditor: View {
    @Binding var text: String
    let saving: Bool
    let save: () -> Void
    var body: some View {
        Section {
            TextEditor(text: $text).frame(minHeight: 290)
            Button("保存到记录", action: save)
                .disabled(saving || text.count > 24000 || text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        } header: { Text("编辑 AI 结果") } footer: {
            Text("动机和想法仅供参考。保存修订会保留原回答，原照片与记录文字不变。")
        }
    }
}
