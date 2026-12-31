import HealthKit
import SwiftUI
import WatchKit

@main
struct TempraWatchApp: App {
    @WKApplicationDelegateAdaptor(WatchDelegate.self) private var delegate
    @StateObject private var model = WatchModel.shared
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup { root.environmentObject(model).environmentObject(model.workout).environmentObject(model.runner).tint(Steel.accent) }
            .onChange(of: scenePhase) { _, phase in if phase == .active { model.runner.resume(); model.workout.expire(); model.askPlan() } }
    }

    @ViewBuilder private var root: some View {
        #if DEBUG
        if WatchDemo.active, ["list", "item"].contains(WatchDemo.screen) { WatchDemoPage() } else { RootView() }
        #else
        RootView()
        #endif
    }
}

final class WatchDelegate: NSObject, WKApplicationDelegate {
    func applicationDidFinishLaunching() { WatchModel.shared.launch() }

    /// "Inizia sull'Apple Watch" on the iPhone.
    func handle(_ workoutConfiguration: HKWorkoutConfiguration) { WatchModel.shared.start() }
}

/// Puts together the session, the sensors, the workout that keeps the app awake and the iPhone.
@MainActor
final class WatchModel: ObservableObject {
    static let shared = WatchModel()
    let workout: WatchWorkout
    let runner = WorkoutRunner()
    private let motion = WristMotion()
    private let link = PhoneLink()
    private var clock: Timer?

    private init() {
        #if DEBUG
        workout = WatchDemo.active ? WatchDemo.workout() : WatchWorkout()
        #else
        workout = WatchWorkout()
        #endif
        workout.onSend = { [weak self] in self?.link.send($0) }
        workout.onSets = { [weak self] in self?.link.send($0) }
        workout.onEvent = { [weak self] event in self?.feel(event) }
        link.onPlan = { [weak self] in self?.workout.receive($0) }
        motion.onSamples = { [weak self] in self?.workout.add($0) }
    }

    func launch() {
        #if DEBUG
        if WatchDemo.active { return WatchDemo.play(workout) }
        #endif
        link.activate()
    }

    func askPlan() {
        #if DEBUG
        if WatchDemo.active { return }
        #endif
        link.ask()
    }

    /// The session, from the first exercise with sets left or from the one chosen in the list.
    func start(at item: WatchPlan.Item? = nil) {
        let fresh = workout.phase == .idle || workout.phase == .finished
        guard fresh || item != nil else { return }
        workout.start(at: item)
        guard fresh else { return }
        guard workout.phase == .ready else { return }
        clock?.invalidate()
        clock = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.workout.tick() }
        }
        WKInterfaceDevice.current().play(.start)
        Task {
            // the workout is what lets the sensors run with the wrist down
            await runner.start()
            if workout.isRunning, workout.phase != .finished { motion.start() }
        }
    }

    /// "Fine allenamento", or the last set of the day.
    func stop() {
        if workout.phase != .finished { workout.stop() }
        release()
    }

    private func release() {
        motion.stop()
        clock?.invalidate()
        clock = nil
        link.finished()
        Task { await runner.stop() }
    }

    private func feel(_ event: WatchWorkout.Event) {
        let device = WKInterfaceDevice.current()
        switch event {
        case .began: device.play(.start)
        case .logged: device.play(.stop)
        case .stillOpen: device.play(.retry)
        case .restOver: device.play(.notification)
        case .finished:
            device.play(.success)
            release()
        }
    }
}
