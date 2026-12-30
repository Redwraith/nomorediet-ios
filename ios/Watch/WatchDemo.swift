#if DEBUG
import SwiftUI

/// `-demo -screen exercise`: an invented session, for the pictures of the workflow. Never in the released app.
@MainActor
enum WatchDemo {
    static let arguments = ProcessInfo.processInfo.arguments
    static var active: Bool { arguments.contains("-demo") }
    static var screen: String {
        guard let i = arguments.firstIndex(of: "-screen"), i + 1 < arguments.count else { return "home" }
        return arguments[i + 1]
    }

    static func workout() -> WatchWorkout {
        let workout = WatchWorkout(defaults: nil)
        func item(_ label: String, _ block: Int, _ name: String, _ range: String, _ kg: Double, _ rest: Int, _ counting: WatchPlan.Counting) -> WatchPlan.Item {
            .init(label: label, block: block, name: name, range: range, sets: 3, target: 10, kg: kg, step: 2.5, rest: rest, counting: counting)
        }
        let upper = WatchPlan.Day(name: "Giorno 1", focus: "Upper A · petto e dorso", items: [
            item("A1", 0, "Panca piana manubri presa neutra", "6–10", 26, 120, .daVerificare),
            item("A2", 0, "Lat machine presa neutra", "6–10", 55, 120, .daVerificare),
            item("B1", 1, "Alzate laterali al cavo", "12–15", 7.5, 75, .misurato),
            item("B2", 1, "Curl su panca inclinata", "12–15", 10, 75, .misurato),
        ])
        workout.receive(WatchPlan(date: WatchPlan.dayId(.now), days: [upper], today: 0))
        return workout
    }

    static func play(_ workout: WatchWorkout) {
        guard screen != "home" else { return }
        if screen == "item", let item = workout.day?.items.first { workout.change(item, kg: 28.5) }
        if screen == "live" {
            // the engine itself, on eight reps of a simulated wrist
            let signal = SimulatedSignal.signal(sets: [.init(reps: 8)], hz: 25, rest: 20, seed: 3)
            let until = signal.truth[0].end + 0.5, begin = Date.now.addingTimeInterval(-until)
            workout.start(now: begin)
            workout.begin(now: begin)
            workout.add(signal.samples.filter { $0.t < until })
            return
        }
        workout.start()
        guard screen != "ready" else { return }
        guard screen != "exercise" else { return workout.begin() }
        for k in 0..<2 {
            workout.begin(now: .now.addingTimeInterval(Double(k) * 4 - 8))
            workout.finishSet(now: .now.addingTimeInterval(Double(k) * 4 - 6))
        }
        if ["done", "list", "item"].contains(screen) { workout.stop() }
    }
}

/// The parts of the list that a picture of the first screen does not reach.
struct WatchDemoPage: View {
    @EnvironmentObject private var workout: WatchWorkout

    var body: some View {
        if let day = workout.day {
            NavigationStack {
                if WatchDemo.screen == "item" { ItemView(id: day.items[0].id) {} } else { ScrollView { DayList(day: day).padding(.horizontal, 4) } }
            }
        }
    }
}
#endif
