import Foundation

extension JournalChecks {
    static func routeChecks(_ dir: URL) async throws {
        let boundary = ISO8601DateFormatter().date(from: "2026-12-17T19:00:00Z")!
        func sample(_ seconds: Double, _ kind: RoutePoint.Kind = .movement, _ lat: Double = 30) -> RoutePoint {
            RoutePoint(id: UUID(), timestamp: boundary.addingTimeInterval(seconds), offset: 28800,
                       latitude: lat, longitude: 110, accuracy: 100, kind: kind)
        }
        let previous = sample(-1)
        let current = sample(0)
        precondition(previous.day != current.day && previous.clock == "次日 02:59" && current.clock == "03:00")
        precondition(previous.day == RoutePoint.day(boundary, offset: -18000))
        let source = Journal(root: dir.appendingPathComponent("phone"))
        try await source.load()
        await rejects { try await source.importRoute(sample(10, .movement, 100)) }
        for point in [previous, current, current, sample(60), sample(90,.arrival), sample(150,.departure), sample(300,.movement,30.01)] {
            try await source.importRoute(point)
        }
        let rows = await source.events
        precondition(rows.count == 5 && rows.allSatisfy { $0.routePoint != nil && !$0.canAnalyze })
        let first = rows[0]
        await rejects { _ = try await source.enqueue(first) }
        let snapshot = try await source.export()
        let fields = try JSONSerialization.jsonObject(with: snapshot) as! [String:Any]
        precondition(fields["version"] as? Int == 8)
        let restored = Journal(root: dir.appendingPathComponent("restored"))
        try await restored.load()
        try await restored.restore(snapshot)
        let roundTrip = try await restored.export()
        precondition(snapshot == roundTrip)
        let receiver = Journal(root: dir.appendingPathComponent("desktop"))
        try await receiver.load()
        let legacy = SyncIndex(version: 1, hashes: [:], blocked: [])
        let skipped = try await source.delta(for: legacy)
        precondition(skipped.isEmpty)
        let updates = try await source.delta(for: receiver.syncIndex())
        _ = try await receiver.merge(updates, from: dir)
        let received = await receiver.events
        precondition(received.map(\.routePoint) == rows.map(\.routePoint))
        try await receiver.delete([current.id])
        let ignored = try await source.delta(for: receiver.syncIndex())
        precondition(ignored.isEmpty)
        let arrival = sample(60, .arrival)
        let departure = sample(1800, .departure)
        let far = sample(10_000, .movement, 30.1)
        let gap = [arrival,departure,far]
        let index = FootprintIndex(all: gap, selected: gap, events: rows)
        precondition(index.paths.count == 2 && index.places.count == 2 && index.distance == 0)
        precondition(index.places[0].dwell == 1740 && index.places[0].visits == 1)
        precondition(RoutePoint.nearest(to: boundary, in: gap) == arrival)
        precondition(RoutePoint.nearest(to: boundary.addingTimeInterval(3600), in: gap) == nil)
        precondition(RoutePoint.cleaned([arrival,sample(66,.movement,58),departure]) == [arrival,departure])
        var rich = sample(50000)
        rich.sample = RouteSampleInfo(device: "iPhone", source: "CoreLocation", coordinateSystem: "WGS84",
                                      altitude: 22.5, verticalAccuracy: 5, speed: 0, course: 95)
        try await source.importRoute(rich)
        let archive9 = try await source.export()
        let store9 = Journal(root: dir.appendingPathComponent("v9"))
        try await store9.load()
        try await store9.restore(archive9)
        let point9 = await store9.events.first?.routePoint
        precondition(point9 == rich)
        var oldPeer = try await restored.syncIndex()
        oldPeer.acceptsSamples = nil
        let oldDelta = try await source.delta(for: oldPeer)
        precondition(oldDelta.isEmpty)
        let newDelta = try await source.delta(for: restored.syncIndex())
        precondition(newDelta.count == 1 && newDelta[0].event.routePoint == rich)
        let features = try JSONSerialization.jsonObject(with: RouteExport.geojson.data(gap)) as! [String:Any]
        let geo = features["features"] as! [[String:Any]]
        let geometry = geo[0]["geometry"] as! [String:Any]
        precondition(geo.count == 3 && geometry["coordinates"] as! [Double] == [110,30])
        let gpx = String(decoding: try RouteExport.gpx.data(gap), as: UTF8.self)
        let kml = String(decoding: try RouteExport.kml.data(gap), as: UTF8.self)
        let csv = String(decoding: try RouteExport.csv.data([rich]), as: UTF8.self)
        precondition(gpx.components(separatedBy: "<trkseg>").count == 3)
        precondition(kml.contains("110.0,30.0") && csv.contains("22.5") && csv.contains("WGS84"))
        print("PASS — gap splitting, clusters, dwell, nearest memory, filtering, v9, GPX/GeoJSON/KML/CSV")
        print("PASS — 03:00 route grouping, offsets, sampling, v8 restore, sync, AI exclusion, deletion")
    }
}
