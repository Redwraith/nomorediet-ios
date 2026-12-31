import CoreMotion
import Foundation
import HealthKit
import WatchConnectivity
import WatchKit

/// The accelerometer of the wrist, the same signal the engine was measured on.
final class WristMotion {
    var onSamples: (@MainActor ([MotionSample]) -> Void)?
    private let manager = CMMotionManager()
    private let queue: OperationQueue = {
        let q = OperationQueue()
        q.maxConcurrentOperationCount = 1
        return q
    }()
    /// Only touched on `queue`.
    private var buffer: [MotionSample] = []

    func start() {
        guard manager.isAccelerometerAvailable, !manager.isAccelerometerActive else { return }
        manager.accelerometerUpdateInterval = 1.0 / 50
        manager.startAccelerometerUpdates(to: queue) { [weak self] data, _ in
            guard let self, let data else { return }
            self.buffer.append(MotionSample(t: data.timestamp, x: data.acceleration.x, y: data.acceleration.y, z: data.acceleration.z))
            guard self.buffer.count >= 25 else { return }
            let batch = self.buffer
            self.buffer = []
            DispatchQueue.main.async { MainActor.assumeIsolated { self.onSamples?(batch) } }
        }
    }

    func stop() { manager.stopAccelerometerUpdates() }
}

/// A strength workout: it keeps the app running with the wrist down, measures the heart and closes the rings.
@MainActor
final class WorkoutRunner: NSObject, ObservableObject {
    @Published private(set) var heart = 0
    @Published private(set) var kcal = 0
    /// Without Health the sets still work, but only with the screen on.
    @Published private(set) var problem: String?
    private let store = HKHealthStore()
    private var session: HKWorkoutSession?
    private var builder: HKLiveWorkoutBuilder?
    /// Plan B, without heart rate and rings: the app signed without HealthKit, or Health not allowed.
    private var extended: WKExtendedRuntimeSession?
    private var running = false

    func start() async {
        guard !running else { return }
        running = true
        problem = nil
        kcal = 0
        guard HKHealthStore.isHealthDataAvailable() else { return extend() }
        let heartType = HKQuantityType(.heartRate), energy = HKQuantityType(.activeEnergyBurned)
        do {
            try await store.requestAuthorization(toShare: [HKObjectType.workoutType(), energy], read: [heartType, energy])
            let configuration = HKWorkoutConfiguration()
            configuration.activityType = .traditionalStrengthTraining
            configuration.locationType = .indoor
            let session = try HKWorkoutSession(healthStore: store, configuration: configuration)
            let builder = session.associatedWorkoutBuilder()
            builder.dataSource = HKLiveWorkoutDataSource(healthStore: store, workoutConfiguration: configuration)
            builder.delegate = self
            session.delegate = self
            self.session = session
            self.builder = builder
            session.startActivity(with: .now)
            try await builder.beginCollection(at: .now)
        } catch {
            session?.end()
            session = nil
            builder = nil
            if running { extend() }
        }
    }

    /// Keeps app and sensors alive with the wrist down for up to an hour. It can only start with the app on screen.
    private func extend() {
        guard running, session == nil, extended?.state != .running, extended?.state != .scheduled else { return }
        let new = WKExtendedRuntimeSession()
        new.delegate = self
        extended = new
        new.start()
    }

    /// Back on screen: an expired session starts again.
    func resume() { if running, session == nil { extend() } }

    fileprivate func ended(_ old: WKExtendedRuntimeSession, failed: Bool) {
        guard extended === old else { return }
        extended = nil
        if running, failed { problem = "Conto solo con lo schermo acceso." }
    }

    func stop() async {
        running = false
        problem = nil
        extended?.invalidate()
        extended = nil
        guard let session, let builder else { return }
        self.session = nil
        self.builder = nil
        session.end()
        do {
            try await builder.endCollection(at: .now)
            _ = try await builder.finishWorkout()
        } catch {
            problem = "Allenamento non salvato in Salute."
        }
        heart = 0
    }

    fileprivate func update(heart: Double?, kcal: Double?) {
        if let heart { self.heart = Int(heart.rounded()) }
        if let kcal { self.kcal = Int(kcal.rounded()) }
    }
}

extension WorkoutRunner: HKWorkoutSessionDelegate, HKLiveWorkoutBuilderDelegate {
    nonisolated func workoutSession(_ workoutSession: HKWorkoutSession, didChangeTo toState: HKWorkoutSessionState, from fromState: HKWorkoutSessionState, date: Date) {}
    nonisolated func workoutSession(_ workoutSession: HKWorkoutSession, didFailWithError error: Error) {}
    nonisolated func workoutBuilderDidCollectEvent(_ workoutBuilder: HKLiveWorkoutBuilder) {}
    nonisolated func workoutBuilder(_ workoutBuilder: HKLiveWorkoutBuilder, didCollectDataOf collectedTypes: Set<HKSampleType>) {
        let beats = workoutBuilder.statistics(for: HKQuantityType(.heartRate))?.mostRecentQuantity()?.doubleValue(for: .count().unitDivided(by: .minute()))
        let kcal = workoutBuilder.statistics(for: HKQuantityType(.activeEnergyBurned))?.sumQuantity()?.doubleValue(for: .kilocalorie())
        Task { @MainActor in self.update(heart: beats, kcal: kcal) }
    }
}

extension WorkoutRunner: WKExtendedRuntimeSessionDelegate {
    nonisolated func extendedRuntimeSessionDidStart(_ extendedRuntimeSession: WKExtendedRuntimeSession) {}
    nonisolated func extendedRuntimeSessionWillExpire(_ extendedRuntimeSession: WKExtendedRuntimeSession) {}
    nonisolated func extendedRuntimeSession(_ extendedRuntimeSession: WKExtendedRuntimeSession, didInvalidateWith reason: WKExtendedRuntimeSessionInvalidationReason, error: Error?) {
        let failed = error != nil
        DispatchQueue.main.async { MainActor.assumeIsolated { self.ended(extendedRuntimeSession, failed: failed) } }
    }
}

/// The plan comes from the iPhone, the sets go to it. Sets travel in the system's own queue: with the iPhone in the
/// locker they arrive later, in order, and none is lost.
final class PhoneLink: NSObject, WCSessionDelegate {
    var onPlan: (@MainActor (WatchPlan) -> Void)?
    private var asked = Date.distantPast

    func activate() {
        guard WCSession.isSupported() else { return }
        WCSession.default.delegate = self
        WCSession.default.activate()
    }

    func send(_ set: WatchSet) {
        guard WCSession.default.activationState == .activated, let data = try? JSONEncoder().encode(set) else { return }
        WCSession.default.transferUserInfo([WatchSet.key: data])
    }

    func send(_ edit: WatchSetsEdit) {
        guard WCSession.default.activationState == .activated, let data = try? JSONEncoder().encode(edit) else { return }
        WCSession.default.transferUserInfo([WatchSetsEdit.key: data])
    }

    func finished() {
        guard WCSession.default.activationState == .activated else { return }
        WCSession.default.transferUserInfo([WatchSet.finishKey: true])
    }

    /// Tempra comes back on the screen: the plan may have changed since. It wakes Tempra on the iPhone, which answers.
    func ask() {
        guard WCSession.default.activationState == .activated, WCSession.default.isReachable, Date.now.timeIntervalSince(asked) > 10 else { return }
        asked = .now
        WCSession.default.sendMessage([WatchSet.askKey: true], replyHandler: nil) { _ in }
    }

    private func deliver(_ info: [String: Any]) {
        guard let data = info[WatchPlan.key] as? Data, let plan = try? JSONDecoder().decode(WatchPlan.self, from: data) else { return }
        DispatchQueue.main.async { MainActor.assumeIsolated { self.onPlan?(plan) } }
    }

    func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState, error: Error?) {
        deliver(session.receivedApplicationContext)
        DispatchQueue.main.async { self.ask() }
    }

    func session(_ session: WCSession, didReceiveApplicationContext applicationContext: [String: Any]) { deliver(applicationContext) }
    func session(_ session: WCSession, didReceiveMessage message: [String: Any]) { deliver(message) }
    func sessionReachabilityDidChange(_ session: WCSession) { DispatchQueue.main.async { self.ask() } }
}
