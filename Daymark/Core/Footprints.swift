import Foundation

struct RouteSampleInfo: Codable, Equatable {
    let device: String
    let source: String
    let coordinateSystem: String
    var altitude: Double?
    var verticalAccuracy: Double?
    var speed: Double?
    var course: Double?

    var valid: Bool {
        !device.isEmpty && device.count <= 80 && source == "CoreLocation" && coordinateSystem == "WGS84"
            && (altitude?.isFinite ?? true) && (verticalAccuracy.map { $0.isFinite && $0 >= 0 } ?? true)
            && (speed.map { $0.isFinite && $0 >= 0 } ?? true) && (course.map { (0..<360).contains($0) } ?? true)
    }
}

extension RoutePoint {
    func distance(to other: Self) -> Double {
        let r = Double.pi / 180
        let h = pow(sin((latitude - other.latitude) * r / 2), 2)
            + cos(latitude * r) * cos(other.latitude * r) * pow(sin((longitude - other.longitude) * r / 2), 2)
        return 12_742_000 * asin(sqrt(min(1, max(0, h))))
    }

    func breaksTrail(after last: Self) -> Bool {
        let dt = timestamp.timeIntervalSince(last.timestamp)
        return day != last.day || dt <= 0 || dt > 7200 || accuracy > 500 || last.accuracy > 500
            || abs(longitude - last.longitude) > 180 || distance(to: last) > dt * 100 + accuracy + last.accuracy
    }

    static func segments(_ points: [Self]) -> [[Self]] {
        var result: [[Self]] = []
        for point in points {
            if let last = result.last?.last, !point.breaksTrail(after: last) {
                result[result.count - 1].append(point)
            } else { result.append([point]) }
        }
        return result
    }

    static func cleaned(_ points: [Self]) -> [Self] {
        let accurate = points.filter { $0.accuracy <= 500 }
        var kept = [Self]()
        for (i,p) in accurate.enumerated() {
            if let previous = kept.last, i + 1 < accurate.count {
                let next = accurate[i + 1]
                if p.breaksTrail(after: previous), next.breaksTrail(after: p),
                   !next.breaksTrail(after: previous) { continue }
                if p.kind != .arrival && p.kind != .departure && p.day == previous.day &&
                    p.timestamp.timeIntervalSince(previous.timestamp) < 900 &&
                    p.distance(to: previous) < min(100, max(25, previous.accuracy)) { continue }
            }
            kept.append(p)
        }
        return kept
    }

    // Binary search on the entire timeline so a date filter cannot change a match.
    static func nearest(to date: Date, in points: [Self]) -> Self? {
        var lo = 0, hi = points.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if points[mid].timestamp < date { lo = mid + 1 } else { hi = mid }
        }
        let p = points[max(0,lo-1)..<min(lo+1,points.count)].min {
            abs($0.timestamp.timeIntervalSince(date)) < abs($1.timestamp.timeIntervalSince(date))
        }
        guard let p, abs(p.timestamp.timeIntervalSince(date)) <= 600 else { return nil }
        return p
    }
}

struct FootprintPlace: Identifiable {
    let center: RoutePoint
    var id: UUID { center.id }
    var points = [RoutePoint]()
    var events = [LifeEvent]()
    var visits = 0
    var dwell: TimeInterval = 0
    var arrival: Date?

    mutating func append(_ point: RoutePoint, memories: [LifeEvent], returned: Bool) {
        if returned || points.isEmpty || points.last?.kind == .departure ||
            (point.kind == .arrival && arrival == nil) {
            visits += 1
        }
        if returned { arrival = nil }
        if point.kind == .arrival { arrival = point.timestamp }
        if point.kind == .departure, let start = arrival {
            dwell += point.timestamp.timeIntervalSince(start)
            arrival = nil
        }
        points.append(point)
        events.append(contentsOf: memories)
    }
}

struct FootprintIndex {
    let points: [RoutePoint]
    let paths: [[RoutePoint]]
    let distance: Double
    let places: [FootprintPlace]
    let links: [UUID:[LifeEvent]]
    let placeIndex: [UUID:Int]

    init(all: [RoutePoint], selected: [RoutePoint], events: [LifeEvent]) {
        points = selected
        paths = RoutePoint.segments(selected)
        distance = paths.reduce(0) { sum, path in
            sum + zip(path, path.dropFirst()).reduce(0.0) { $0 + $1.0.distance(to: $1.1) }
        }
        let ids = Set(selected.map(\.id))
        var memories = [UUID:[LifeEvent]]()
        for event in events where event.routePoint == nil {
            guard let point = RoutePoint.nearest(to: event.occurredAt, in: all), ids.contains(point.id) else { continue }
            memories[point.id, default: []].append(event)
        }
        links = memories
        var groups = [FootprintPlace]()
        var lookup = [UUID:Int]()
        var previous: Int?
        // Spatial grid bounds the number of candidates on long histories.
        struct Cell: Hashable { let x: Int; let y: Int }
        var grid = [Cell:[Int]]()
        for p in selected {
            let x = Int(floor(p.longitude * 200)), y = Int(floor(p.latitude * 500))
            let span = min(180, Int(ceil(0.28 / max(0.001, cos(p.latitude * .pi / 180)))))
            var match: Int?
            var best = 150.0
            if p.accuracy <= 500 {
                for i in (x-span)...(x+span) {
                    for j in (y-1)...(y+1) {
                        for k in grid[Cell(x:i,y:j)] ?? [] {
                            let d = groups[k].center.distance(to: p)
                            if d < best { match = k; best = d }
                        }
                    }
                }
            }
            let index = match ?? groups.count
            if match == nil {
                groups.append(FootprintPlace(center: p))
                if p.accuracy <= 500 { grid[Cell(x:x,y:y), default: []].append(index) }
            }
            groups[index].append(p, memories: memories[p.id] ?? [], returned: previous != index)
            lookup[p.id] = index
            previous = index
        }
        places = groups
        placeIndex = lookup
    }
}

enum RouteExport: String, CaseIterable {
    case gpx, geojson, kml, csv
    func data(_ points: [RoutePoint]) throws -> Data {
        guard points.allSatisfy(\.valid) else { throw JournalError.invalid }
        let iso = ISO8601DateFormatter()
        func time(_ p: RoutePoint) -> String { iso.string(from: p.timestamp) }
        func position(_ p: RoutePoint) -> String { "\(p.longitude),\(p.latitude)" }
        let xml = "<?xml version=\"1.0\" encoding=\"UTF-8\"?>"
        switch self {
        case .geojson:
            let features = points.map { p -> [String:Any] in
                var info: [String:Any] = ["timestamp":time(p),"accuracy":p.accuracy,"offset":p.offset,"kind":p.kind.rawValue]
                if let sample = p.sample {
                    info["sample"] = try? JSONSerialization.jsonObject(with: JSONEncoder().encode(sample))
                }
                return ["type":"Feature","id":p.id.uuidString,"properties":info,
                        "geometry":["type":"Point","coordinates":[p.longitude,p.latitude]] as [String:Any]]
            }
            return try JSONSerialization.data(withJSONObject: ["type":"FeatureCollection","features":features] as [String:Any])
        case .csv:
            let rows = points.map { p -> String in
                let extra = [p.sample?.altitude,p.sample?.verticalAccuracy,p.sample?.speed,p.sample?.course]
                    .map { $0.map { String($0) } ?? "" }
                let base = [p.id.uuidString,time(p),String(p.offset),String(p.latitude),String(p.longitude),String(p.accuracy),p.kind.rawValue]
                return (base + extra + [p.sample?.source ?? "",p.sample?.coordinateSystem ?? ""]).joined(separator: ",")
            }
            return Data((["id,timestamp,offset,latitude,longitude,accuracy,kind,altitude,verticalAccuracy,speed,course,source,coordinateSystem"] + rows).joined(separator: "\r\n").utf8)
        case .gpx:
            let segments = RoutePoint.segments(points).map { path in
                "<trkseg>" + path.map { p in
                    let ele = p.sample?.altitude.map { "<ele>\($0)</ele>" } ?? ""
                    return "<trkpt lat=\"\(p.latitude)\" lon=\"\(p.longitude)\">\(ele)<time>\(time(p))</time></trkpt>"
                }.joined() + "</trkseg>"
            }.joined()
            return Data((xml + "<gpx version=\"1.1\" creator=\"Daymark\" xmlns=\"http://www.topografix.com/GPX/1/1\"><trk>" + segments + "</trk></gpx>").utf8)
        case .kml:
            let pins = points.map { "<Placemark><TimeStamp><when>\(time($0))</when></TimeStamp><Point><coordinates>\(position($0))</coordinates></Point></Placemark>" }.joined()
            let lines = RoutePoint.segments(points).filter { $0.count > 1 }.map {
                "<Placemark><LineString><coordinates>" + $0.map(position).joined(separator: " ") + "</coordinates></LineString></Placemark>"
            }.joined()
            return Data((xml + "<kml xmlns=\"http://www.opengis.net/kml/2.2\"><Document>" + pins + lines + "</Document></kml>").utf8)
        }
    }
}
