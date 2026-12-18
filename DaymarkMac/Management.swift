import SwiftUI

struct ManagementPage<Content: View>: View {
    @ViewBuilder let content: () -> Content
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20, content: content)
                .frame(maxWidth: 744).padding(.horizontal, 26).padding(.vertical, 22)
                .frame(maxWidth: .infinity)
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .toggleStyle(.switch)
    }
}

struct ManagementGroup<Content: View>: View {
    let title: String
    @ViewBuilder let content: () -> Content
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !title.isEmpty {
                Text(title).font(.system(size: 14, weight: .semibold))
                    .padding(.leading, 4).accessibilityAddTraits(.isHeader)
            }
            VStack(alignment: .leading, spacing: 0, content: content)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16)
                .background(Color(nsColor: .controlBackgroundColor).opacity(0.85), in: .rect(cornerRadius: 14))
                .overlay { RoundedRectangle(cornerRadius: 14).strokeBorder(.primary.opacity(0.085)) }
        }
    }
}

struct ManagementRow<Control: View>: View {
    @Environment(\.daymarkTheme) private var theme
    let title: String
    let icon: String
    var note: String = ""
    var color: Color?
    @ViewBuilder let control: () -> Control
    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: icon).font(.system(size: 15, weight: .medium))
                .foregroundStyle(color ?? theme.accent).frame(width: 32, height: 32)
                .background((color ?? theme.accent).opacity(0.10), in: .rect(cornerRadius: 9))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.system(size: 13, weight: .medium))
                if !note.isEmpty {
                    Text(note).font(.system(size: 12)).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }.multilineTextAlignment(.leading)
            Spacer(minLength: 4)
            control().controlSize(.regular)
        }.padding(.vertical, 10).contentShape(Rectangle())
    }
}

struct ManagementLink<Destination: View>: View {
    let title: String
    let icon: String
    var note = ""
    var detail = ""
    @ViewBuilder let destination: () -> Destination
    @State private var hovered = false
    var body: some View {
        NavigationLink(destination: destination) {
            ManagementRow(title: title, icon: icon, note: note) {
                if !detail.isEmpty { Text(detail).foregroundStyle(.secondary).monospacedDigit() }
                Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(.secondary)
            }
            .background { RoundedRectangle(cornerRadius: 9).fill(.primary.opacity(hovered ? 0.045 : 0)).padding(.horizontal, -9).padding(.vertical, 3) }
        }.buttonStyle(.plain).onHover { hovered = $0 }
    }
}

struct MacStorage: View {
    @Environment(\.daymarkTheme) private var theme
    let events: [LifeEvent]
    var body: some View {
        let counts = events.reduce(into: [CaptureKind:Int]()) { counts, item in
            if item.routePoint == nil { counts[item.source, default: 0] += 1 }
        }
        let bytes = events.reduce(Int64.zero) { $0 + Int64($1.bytes) }
        VStack(spacing: 15) {
            HStack(alignment: .firstTextBaseline) {
                Text("资料库").font(.headline)
                Text(counts.values.reduce(0,+).formatted()).font(.system(size: 26, weight: .semibold, design: .rounded))
                Text("条记录").foregroundStyle(.secondary)
                Spacer()
                Label("原始媒体 " + (bytes == 0 ? "0 KB" : ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)),
                      systemImage: "externaldrive").foregroundStyle(.secondary)
            }
            Divider()
            HStack(spacing: 0) {
                ForEach(CaptureKind.allCases, id: \.self) { kind in
                    if kind != CaptureKind.allCases.first { Divider().frame(height: 32) }
                    VStack(spacing: 6) {
                        Label(kind.title, systemImage: kind.icon).font(.system(size: 12)).foregroundStyle(theme.accent)
                        Text(counts[kind, default: 0].formatted()).font(.system(size: 18, weight: .semibold, design: .rounded))
                            .lineLimit(1).minimumScaleFactor(0.65)
                    }.frame(maxWidth: .infinity).accessibilityElement(children: .combine)
                }
            }
        }.padding(.horizontal, 20).padding(.vertical, 16)
            .background {
                RoundedRectangle(cornerRadius: 16).fill(Color(nsColor: .controlBackgroundColor))
                    .overlay { RoundedRectangle(cornerRadius: 16).fill(LinearGradient(colors: [theme.swatch.opacity(0.17), theme.swatch.opacity(0.025)], startPoint: .topLeading, endPoint: .bottomTrailing)) }
                    .overlay { RoundedRectangle(cornerRadius: 16).strokeBorder(theme.accent.opacity(0.16)) }
            }
    }
}

struct MacPalette: View {
    @AppStorage(DaymarkTheme.preferenceKey) private var selected = DaymarkTheme.purple
    var body: some View {
        ManagementRow(title: "主色调", icon: "paintpalette", note: selected.title) {
            HStack(spacing: 6) {
                ForEach(DaymarkTheme.allCases) { choice in
                    Button { selected = choice } label: {
                        Circle().fill(choice.swatch).frame(width: 23, height: 23)
                            .overlay {
                                if selected == choice {
                                    Image(systemName: "checkmark").font(.system(size: 11, weight: .bold)).foregroundStyle(choice.ink)
                                    Circle().stroke(choice.accent, lineWidth: 1.5).padding(-3)
                                }
                            }.frame(width: 34, height: 34).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).help(choice.title).accessibilityLabel(choice.title)
                    .accessibilityAddTraits(selected == choice ? .isSelected : [])
                }
            }
        }
    }
}
