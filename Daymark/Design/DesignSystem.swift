import SwiftUI

enum DaymarkTheme: String, CaseIterable, Identifiable {
    case blue, purple, tiffany, red, orange, yellow, mint
    static let preferenceKey = "appearance.theme"
    var id: String { rawValue }
    var title: String {
        switch self {
        case .blue: "蓝色"
        case .purple: "紫色"
        case .tiffany: "提夫尼蓝"
        case .red: "红色"
        case .orange: "橙色"
        case .yellow: "黄色"
        case .mint: "薄荷绿"
        }
    }

    // Separate the swatch from reading colors so pale hues stay legible on white.
    private var palette: (swatch: Int, light: Int, dark: Int) {
        switch self {
        case .blue: (0x1667DA, 0x115BC8, 0x76B5FF)
        case .purple: (0x6B3BC7, 0x6B3BC7, 0xBD9EFF)
        case .tiffany: (0x81D8D0, 0x006E72, 0x81D8D0)
        case .red: (0xDA2841, 0xC21F36, 0xFF8290)
        case .orange: (0xFF8A21, 0xA54800, 0xFFAB63)
        case .yellow: (0xFFD336, 0x846100, 0xFFDA54)
        case .mint: (0x75DFAD, 0x087548, 0x75DFAD)
        }
    }
    #if os(iOS)
    private static func rgb(_ value: Int) -> UIColor {
        UIColor(red: CGFloat(value >> 16) / 255, green: CGFloat((value >> 8) & 255) / 255,
                blue: CGFloat(value & 255) / 255, alpha: 1)
    }
    var accent: Color {
        Color(uiColor: UIColor { traits in
            Self.rgb(traits.userInterfaceStyle == .dark ? palette.dark : palette.light)
        })
    }
    var swatch: Color { Color(uiColor: Self.rgb(palette.swatch)) }
    #else
    private static func rgb(_ value: Int) -> NSColor {
        NSColor(srgbRed: CGFloat(value >> 16) / 255, green: CGFloat((value >> 8) & 255) / 255,
                blue: CGFloat(value & 255) / 255, alpha: 1)
    }
    var swatch: Color { Color(nsColor: Self.rgb(palette.swatch)) }
    var accent: Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            Self.rgb(appearance.bestMatch(from: [.darkAqua,.aqua]) == .darkAqua ? palette.dark : palette.light)
        })
    }
    #endif
    var ink: Color {
        switch self {
        case .blue, .purple, .red: .white
        default: .black
        }
    }
}

private struct ThemeKey: EnvironmentKey {
    static let defaultValue = DaymarkTheme.purple
}

extension EnvironmentValues {
    var daymarkTheme: DaymarkTheme {
        get { self[ThemeKey.self] }
        set { self[ThemeKey.self] = newValue }
    }
}

enum DS {
    static let feedGap: CGFloat = 8
    static let badgeSize: CGFloat = 40
    static let thumbnailRadius: CGFloat = 14
    static let gap: CGFloat = 12
    static let inset: CGFloat = 18
    static let radius: CGFloat = 18
    static let control: CGFloat = 44
    static let surface = Color.secondary.opacity(0.08)
    static let title = Font.headline
    static let meta = Font.caption
}
extension View {
    // Keep scrolling content inside the navigation stack’s usable viewport.
    func pageTitle(_ title: String) -> some View {
        clipped()
            .navigationTitle(title)
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(Color(uiColor: .systemBackground), for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            #endif
    }

    func sectionPage(_ title: String) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title).font(.title.bold()).accessibilityAddTraits(.isHeader)
                .padding(.horizontal, DS.inset).padding(.vertical, DS.gap)
            Divider()
            #if os(macOS)
            self.listStyle(.inset).formStyle(.grouped).clipped()
            #else
            self.listStyle(.plain).listSectionSpacing(.compact).clipped()
            #endif
        }.hidePhoneBar()
    }

    func hidePhoneBar() -> some View {
        #if os(iOS)
        toolbar(.hidden, for: .navigationBar)
        #else
        self
        #endif
    }

    func panel() -> some View {
        padding(DS.inset).background(DS.surface, in: RoundedRectangle(cornerRadius: DS.radius))
    }
}
struct EventBadge: View {
    @Environment(\.daymarkTheme) private var theme
    let event: LifeEvent
    private var color: Color {
        if event.life?.kind == .thought { return .orange }
        if event.life != nil { return .teal }
        switch event.source {
        case .photo, .camera: return .indigo
        case .audio: return .pink
        case .video, .file: return .teal
        case .text: return theme.accent
        }
    }
    var body: some View {
        Image(systemName: event.life?.kind.symbol ?? event.source.icon)
            .font(.system(size: 18, weight: .semibold))
            .foregroundStyle(color)
            .frame(width: DS.badgeSize, height: DS.badgeSize)
            .background(color.opacity(0.12), in: Circle())
            .accessibilityHidden(true)
    }
}

extension Color {
    static var daymarkBackground: Color {
        #if os(macOS)
        Color(nsColor: .windowBackgroundColor)
        #else
        Color(uiColor: .systemBackground)
        #endif
    }
}

extension View {
    func daymarkSheet<Content: View>(isPresented: Binding<Bool>, @ViewBuilder content: @escaping () -> Content) -> some View {
        #if os(macOS)
        sheet(isPresented: isPresented) { DesktopSheet(content: content()) }
        #else
        sheet(isPresented: isPresented, content: content)
        #endif
    }

    func daymarkSheet<Item: Identifiable, Content: View>(item: Binding<Item?>, @ViewBuilder content: @escaping (Item) -> Content) -> some View {
        #if os(macOS)
        sheet(item: item) { value in DesktopSheet(content: content(value)) }
        #else
        sheet(item: item, content: content)
        #endif
    }
}
