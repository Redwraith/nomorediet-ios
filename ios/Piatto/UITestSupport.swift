#if DEBUG
import Foundation
import HealthKit
import SwiftData
import SwiftUI

/// Hooks for the simulator UI tests (Debug builds only, never in the .ipa):
/// `-uiTesting` skips onboarding with a test profile, `-seedHealth` writes sample steps and weight into the
/// simulator's Health so the sync can be tested end to end.
enum UITestSupport {
    static let arguments = ProcessInfo.processInfo.arguments
    static var active: Bool { arguments.contains("-uiTesting") || demo }
    static var seedHealth: Bool { arguments.contains("-seedHealth") }
    static var seeded = false
    /// `-demo -tab allenamento -page ai`: sample data and a screen already open, for the screenshots of the workflow.
    static var demo: Bool { arguments.contains("-demo") }
    static func value(_ name: String) -> String? {
        guard let i = arguments.firstIndex(of: name), i + 1 < arguments.count else { return nil }
        return arguments[i + 1]
    }

    @MainActor static func openDemo(_ app: AppState, context: ModelContext) {
        guard demo else { return }
        seedDemo(context)
        startSession(context)
        switch value("-tab") {
        case "progressi": app.tab = .progressi
        case "allenamento": app.tab = .allenamento
        case "coach": app.tab = .coach
        case "profilo": app.tab = .profilo
        default: app.tab = .oggi
        }
        if arguments.contains("-session") { app.openWorkout = true }
        if let mode = value("-food").flatMap(AddFoodView.Mode.init) { app.sheet = .addFood(.pranzo, mode) }
    }

    /// Four weeks of an invented person: meals, weight, sessions.
    @MainActor private static func seedDemo(_ context: ModelContext) {
        guard ((try? context.fetchCount(FetchDescriptor<SetLog>())) ?? 0) == 0 else { return }
        PlanStore.shared.customDays = WorkoutPlan.nomoredietDays
        PlanStore.shared.source = .custom
        let table = FoodDatabase.foods
        for back in 0..<28 {
            let day = DayId.shift(DayId.today, by: -back)
            context.insert(WeightEntry(day: day, kg: 82.4 + Double(back) * 0.09 + (back % 3 == 0 ? 0.4 : -0.2), source: "prova"))
            let slots: [MealSlot] = back == 0 ? [.colazione, .pranzo] : MealSlot.allCases
            for (i, slot) in slots.enumerated() {
                for k in 0..<2 {
                    let food = table[(back * 7 + i * 13 + k * 31) % table.count]
                    context.insert(FoodEntry(day: day, slot: slot, name: food.name, grams: food.portion, per100: food.per100))
                }
            }
        }
        for back in [21, 14, 7] {
            for (offset, plan) in WorkoutPlan.nomoredietDays.enumerated() {
                let day = DayId.shift(DayId.today, by: -back + offset)
                guard day < DayId.today else { continue }
                for e in plan.blocks.flatMap(\.exercises) {
                    for n in 1...3 { context.insert(SetLog(day: day, exercise: e.name, index: n, reps: 10 - n % 2, kg: Double(60 - back), rir: 2)) }
                }
            }
        }
        try? context.save()
    }

    /// The first set of today's session, for the picture of a session under way.
    @MainActor private static func startSession(_ context: ModelContext) {
        let today = DayId.today
        guard arguments.contains("-session"), let first = WorkoutPlan.nomoredietDays.first?.blocks.first,
              ((try? context.fetchCount(FetchDescriptor<SetLog>(predicate: #Predicate { $0.day == today }))) ?? 0) == 0 else { return }
        for e in first.exercises { context.insert(SetLog(day: today, exercise: e.name, index: 1, reps: 9, kg: 50, rir: 2)) }
        try? context.save()
    }

    static func apply() {
        guard active else { return }
        var profile = ProfileStore.shared.profile
        if !profile.onboarded {
            profile.name = "Test"
            profile.onboarded = true
        }
        profile.useHealth = !demo
        if demo { profile.name = "Alex"; profile.targetKg = 78; profile.weightKg = 82.4 }
        ProfileStore.shared.profile = profile
    }

    static func healthSamples(steps: HKQuantityType, mass: HKQuantityType) -> [HKSample] {
        let cal = Calendar.current
        var out: [HKSample] = []
        for day in 0..<7 {
            guard let start = cal.date(byAdding: .day, value: -day, to: cal.startOfDay(for: .now))?.addingTimeInterval(9 * 3600) else { continue }
            let count = Double(6000 + day * 750)
            out.append(HKQuantitySample(type: steps, quantity: HKQuantity(unit: .count(), doubleValue: count),
                                        start: start, end: start.addingTimeInterval(3600)))
        }
        for (day, kg) in [(0, 85.4), (3, 85.9)] {
            if let date = cal.date(byAdding: .day, value: -day, to: .now) {
                out.append(HKQuantitySample(type: mass, quantity: HKQuantity(unit: .gramUnit(with: .kilo), doubleValue: kg), start: date, end: date))
            }
        }
        return out
    }
}
#endif

import SwiftUI

extension View {
    /// `-bottom`: the picture of the end of a long page.
    @ViewBuilder func demoAnchor() -> some View {
        #if DEBUG
        if UITestSupport.arguments.contains("-bottom") { defaultScrollAnchor(.bottom) } else { self }
        #else
        self
        #endif
    }
}
