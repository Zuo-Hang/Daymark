import Foundation

extension JournalChecks {
    static func checkLife(_ folder: URL) async throws {
        let root = folder.appendingPathComponent("life")
        let journal = Journal(root: root)
        try await journal.load()
        let date = Date(timeIntervalSince1970: 1_777_000_000)
        let candidates = OrderLine.candidates(["鸡蛋 × 12枚", "西红柿 500g","订单编号 123456789", "配送费","￥22.00","黑胡椒"])
        precondition(candidates.count == 3 && candidates.allSatisfy { !$0.selected })
        precondition(candidates[0].amount == "12" && candidates[0].unit == "枚" && candidates[1].amount == "500")
        precondition(candidates[2].amount.isEmpty)
        for bad in ["-2","3e7","1.2.3","0","2千克","NaN","inf"] { precondition(Ingredient.parse(bad) == nil) }
        let batch = try candidates[0].ingredient(order: true)
        let stock = LifeEvent.entry("鸡蛋 · 12枚", date: date,
                                    details: LifeDetails(kind: .stock, label: "食材入库", ingredient: batch))
        try await journal.appendLife([stock])
        await rejects { try await journal.appendLife([stock]) }
        let family = UUID()
        let r1 = LifeEvent.entry("炒蛋", date: date, details: LifeDetails(kind: .recipe, label: "番茄炒蛋",
            recipe: RecipeVersion(family: family, version: 1, parent: nil)))
        let r2 = LifeEvent.entry("先炒番茄", date: date, details: LifeDetails(kind: .recipe, label: "番茄炒蛋",
            recipe: RecipeVersion(family: family, version: 2, parent: r1.id)))
        try await journal.appendLife([r1,r2])
        let cooking = LifeEvent.entry("开始", date: date, details: LifeDetails(kind: .cooking, label: "炒蛋",
                                                        session: CookingSession(recipeID: r1.id)))
        try await journal.appendLife([cooking])
        try await journal.setTimer(cooking.id, timer: KitchenTimer(step: "焖煮", due: date.addingTimeInterval(90)))
        try await journal.load()
        let active = await journal.events.first { $0.id == cooking.id }
        precondition(active?.life?.session?.timer?.step == "焖煮")
        let photo = try await journal.add(.photo, text: "菜品", date: date, media: Data([1,2]))
        func finish(_ n: Decimal) async throws {
            try await journal.finishCooking(cooking.id, at: date.addingTimeInterval(180), uses: [Usage(id: stock.id,amount: n)],
                                       notes: "这次正好", rating: 4, related: [photo])
        }
        await rejects { try await finish(13) }
        await rejects { try await finish(-1) }
        let original = await journal.events
        precondition(Inventory(original).remaining(stock.id) == 12)
        try await finish(3)
        await rejects { try await finish(3) }
        let complete = await journal.events
        precondition(Inventory(complete).remaining(stock.id) == 9)
        let dish = complete.first { $0.id == cooking.id }!
        precondition(dish.life?.session?.recipeID == r1.id && dish.life?.session?.timer == nil && !dish.isCooking)
        let idea = LifeEvent.entry("下次少加盐", date: date, details: LifeDetails(kind: .thought,label:"反思",related:[dish.id]))
        let walk = LifeEvent.entry("散步", date: date, details: LifeDetails(kind: .activity,label:"运动",rating:5))
        try await journal.appendLife([idea,walk])
        let archive = try await journal.export()
        let restored = Journal(root: folder.appendingPathComponent("second-life"))
        try await restored.load()
        try await restored.restore(archive)
        let copy = try await restored.export()
        precondition(copy == archive)
        try await restored.delete([photo,r1.id])
        let noPhoto = await restored.events
        precondition(noPhoto.first(where: { $0.id == cooking.id })?.life?.related == [])
        precondition(noPhoto.first(where: { $0.id == r2.id })?.life?.recipe?.parent == nil)
        try await restored.delete([cooking.id])
        let after = await restored.events
        precondition(Inventory(after).remaining(stock.id) == 12)
        precondition(after.first(where: { $0.id == idea.id })?.life?.related == [])
        try await journal.delete([stock.id])
        let removed = await journal.events
        precondition(removed.first(where: { $0.id == cooking.id })?.life?.session?.used == [])
        print("PASS — OCR candidates, recipe lineage, timer restart, ratings, inventory rollback, duplicate protection, linked deletion and v5 restore")
    }
}
