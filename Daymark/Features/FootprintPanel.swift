import SwiftUI
import MapKit
import UniformTypeIdentifiers

extension RouteExport {
    var type: UTType {
        switch self {
        case .csv: .commaSeparatedText
        case .geojson: UTType(filenameExtension: rawValue) ?? .json
        default: UTType(filenameExtension: rawValue) ?? .xml
        }
    }
}

struct FootprintDocument: FileDocument {
    static var readableContentTypes: [UTType] { RouteExport.allCases.map(\.type) }
    let bytes: Data
    init(_ bytes: Data) { self.bytes = bytes }
    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else { throw JournalError.invalid }
        bytes = data
    }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { FileWrapper(regularFileWithContents: bytes) }
}

extension RoutePoint {
    var coordinate: CLLocationCoordinate2D { .init(latitude: latitude, longitude: longitude) }
    var locationLabel: String { String(format: "%.4f, %.4f", latitude, longitude) }
    var dateLabel: String {
        let date = timestamp.addingTimeInterval(Double(offset))
        let c = Self.calendar.dateComponents([.year,.month,.day,.hour,.minute], from: date)
        return String(format:"%04d/%02d/%02d %02d:%02d", c.year!, c.month!, c.day!, c.hour!, c.minute!)
    }
}

extension FootprintPlace {
    var label: String? {
        events.last(where: { $0.text.hasPrefix("地点 · ") }).map { String($0.text.dropFirst(5).prefix(35)) }
    }
}

struct FootprintPanel: View {
    @Environment(Library.self) private var library
    let point: RoutePoint
    let place: FootprintPlace
    @State private var busy = false
    @State private var address = ""
    @State private var nearby = [String]()
    @Binding var note: String
    @State private var issue = ""
    @State private var saving = false
    @State private var lookup = false

    var body: some View {
        VStack(alignment: .leading, spacing: DS.gap) {
            Text(place.label ?? point.locationLabel).font(.headline)
            Text("\(point.dateLabel) · \(point.kind.title) · ±\(Int(point.accuracy)) m").font(.subheadline)
            if let sample = point.sample {
                Text([sample.device, sample.coordinateSystem,
                      sample.altitude.map { String(format: "海拔 %.0f m", $0) },
                      sample.speed.map { String(format: "%.1f km/h", $0 * 3.6) },
                      sample.course.map { String(format: "航向 %.0f°", $0) }]
                    .compactMap { $0 }.joined(separator: " · ")).font(.caption)
            }
            if let first = place.points.first, let last = place.points.last {
                Text("所选期间 · 约 \(place.visits) 次到访 · \(place.events.count) 条相关记忆")
                Text("首次 \(first.dateLabel)  最近 \(last.dateLabel)").font(.caption)
                if place.dwell > 0 {
                    Text("有到离记录的停留合计约 \(Int(place.dwell / 60)) 分钟").font(.caption)
                }
            }
            if !address.isEmpty { Text(address) }
            if !nearby.isEmpty { Text("附近候选 · " + nearby.joined(separator: "、")).font(.subheadline) }
            Button(busy ? "正在查询…" : "向 Apple 查询地址和附近地点") { lookup = true }
                .disabled(busy)
                .confirmationDialog("向 Apple 地图服务发送这一个坐标？结果仅供参考，不写入档案。", isPresented: $lookup, titleVisibility: .visible) {
                    Button("查询") { busy = true }
                }
                .task(id: busy) { if busy { await resolve() } }
            HStack {
                TextField("为这里写下名称或描述", text: $note).textFieldStyle(.roundedBorder)
                Button("记到时间线") {
                    let text = note.trimmingCharacters(in: .whitespacesAndNewlines)
                    saving = true
                    Task {
                        defer { saving = false }
                        do {
                            try await library.journal.add(.text, text: "地点 · " + text, date: point.timestamp)
                            note = ""
                            await library.refresh()
                        } catch { issue = "未保存，请重试。" }
                    }
                }.disabled(saving || note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            if !issue.isEmpty { Text(issue).foregroundStyle(.secondary) }
            if !place.events.isEmpty {
                Text("按打点前后 10 分钟推测，非已确认的位置").font(.caption).foregroundStyle(.secondary)
                ForEach(place.events.sorted { $0.occurredAt > $1.occurredAt }) { event in
                    NavigationLink { EventDetail(event: event) } label: {
                        HStack {
                            if event.isPhoto { FeedPhoto(event: event, square: true).frame(width: 48, height: 48) }
                            else { Image(systemName: event.source.icon) }
                            VStack(alignment: .leading) {
                                Text(event.text.isEmpty ? event.source.title : event.text).lineLimit(2)
                                Text(event.occurredAt.formatted()).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Image(systemName: "chevron.right")
                        }
                    }.buttonStyle(.plain)
                }
            }
        }.frame(maxWidth: .infinity, alignment: .leading).padding(DS.inset)
            .background(DS.surface, in: RoundedRectangle(cornerRadius: DS.radius))
    }

    private func resolve() async {
        defer { busy = false }
        issue = ""
        let location = CLLocation(latitude: point.latitude, longitude: point.longitude)
        do {
            if #available(iOS 26, macOS 26, *) {
                let result = try await MKReverseGeocodingRequest(location: location)?.mapItems.first
                address = result?.address?.fullAddress ?? result?.name ?? ""
            } else {
                let p = try await CLGeocoder().reverseGeocodeLocation(location).first
                address = [p?.locality,p?.subLocality,p?.name].compactMap { $0 }.joined(separator: " ")
            }
        } catch { issue = "地址查询失败。" }
        guard !Task.isCancelled else { return }
        do {
            let request = MKLocalPointsOfInterestRequest(center: point.coordinate, radius: 300)
            let result = try await MKLocalSearch(request: request).start()
            nearby = Array(result.mapItems.compactMap(\.name).prefix(6))
            if nearby.isEmpty && address.isEmpty { issue = "没有找到附近地点。" }
        } catch { issue = "附近地点暂不可用。" }
    }
}
