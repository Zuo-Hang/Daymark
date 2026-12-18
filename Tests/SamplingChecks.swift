import Foundation

extension JournalChecks {
    static func samplingChecks(_ root: URL) async throws {
        precondition(RouteMode.initial(saved: nil, previouslyEnabled: false) == .adaptive)
        precondition(RouteMode.initial(saved: nil, previouslyEnabled: true) == .saver)
        precondition(RouteMode.initial(saved: "precise", previouslyEnabled: true) == .precise)
        func plan(_ mode: RouteMode, _ motion: RouteMotion = .unknown, battery: Double = 1,
                  charging: Bool = false, lowPower: Bool = false, reduced: Bool = false) -> RoutePlan {
            RoutePlan.make(mode, motion: motion, battery: battery, charging: charging, lowPower: lowPower, reduced: reduced)
        }
        precondition(!plan(.saver).continuous && !plan(.adaptive,.still).continuous)
        precondition(plan(.adaptive,.foot).spacing == 45 && plan(.adaptive,.bike).spacing == 80)
        precondition(plan(.adaptive,.car).spacing == 150 && plan(.adaptive,.fast).spacing == 750)
        precondition(plan(.daily).spacing == 150 && plan(.fine).spacing == 40 && plan(.precise).spacing == 8)
        precondition(plan(.adaptive,.foot,battery:0.15,charging:true).spacing == 30)
        precondition(!plan(.precise,battery:0.19).continuous && !plan(.fine,reduced:true).continuous)
        precondition(!plan(.adaptive,.car,charging:true,lowPower:true).continuous)
        precondition(RouteMotion.estimate(speed: 1.2,activity:nil) == .foot)
        precondition(RouteMotion.estimate(speed: 5,activity:nil) == .bike)
        precondition(RouteMotion.estimate(speed: 10,activity:.car) == .car)
        precondition(RouteMotion.estimate(speed: 58,activity:.car) == .fast)
        let time = Date(timeIntervalSince1970: 1_800_000_000)
        func sample(_ meters: Double, _ seconds: Double) -> RoutePoint {
            RoutePoint(id: UUID(), timestamp: time.addingTimeInterval(seconds), offset: 0,
                       latitude: meters / 111195, longitude: 0, accuracy: 5, kind: .movement,
                       sample: RouteSampleInfo(device:"iPhone", source:"CoreLocation", coordinateSystem:"WGS84"))
        }
        let start = sample(0,0), near = sample(10,10), turn = sample(50,40), back = sample(0,80)
        precondition(plan(.precise).accepts(near, after:start, event:false))
        precondition(!plan(.fine).accepts(near, after:start, event:false))
        precondition(plan(.fine).accepts(near, after:start, event:true))
        precondition(plan(.adaptive,.foot).accepts(turn, after:start, event:false))
        precondition(plan(.adaptive,.foot).accepts(back, after:turn, event:false))
        precondition(!plan(.saver).accepts(turn, after:start, event:false))
        let journal = Journal(root:root)
        try await journal.load()
        try await journal.importRoutes([back,turn,start,near,turn,sample(1,0)])
        try await journal.importRoutes([turn,start])
        let stored = await journal.events.compactMap(\.routePoint)
        precondition(stored.count == 4 && stored.first == back && stored.contains(near))
        try await journal.delete([turn.id])
        try await journal.importRoutes([turn])
        let remaining = await journal.events.count
        precondition(remaining == 3)
        print("PASS — adaptive sampling, low battery, coarse authorization, event capture, dense tracks and return trips")
    }
}
