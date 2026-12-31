import HealthKit
import SwiftData
import SwiftUI
import WatchConnectivity

/// The iPhone's side of the watch app: sends today's plan, writes the sets that arrive. Nothing to configure: when the
/// watch app is there, it starts by itself.
@MainActor
final class WatchLink: NSObject, ObservableObject {
    static let shared = WatchLink()
    @Published private(set) var paired = false
    @Published private(set) var installed = false
    @Published private(set) var message: String?
    private var sent: Data?
    private var scheduled = false
    private var changes: NSObjectProtocol?

    /// At launch, also when the watch wakes the app in the background.
    func activate() {
        guard WCSession.isSupported() else { return }
        if changes == nil {
            changes = NotificationCenter.default.addObserver(forName: PlanStore.changed, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.refresh() }
            }
        }
        WCSession.default.delegate = self
        WCSession.default.activate()
    }

    /// Something of the plan or of today's sets changed.
    func refresh() {
        guard installed, !scheduled else { return }
        scheduled = true
        Task {
            try? await Task.sleep(for: .milliseconds(400))
            scheduled = false
            send()
        }
    }

    private func send() {
        guard installed, WCSession.default.activationState == .activated else { return }
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys      // the same plan is always the same bytes
        guard let data = try? encoder.encode(WatchPlan.current(context: AppData.container.mainContext)), data != sent else { return }
        do {
            try WCSession.default.updateApplicationContext([WatchPlan.key: data])
            sent = data
            // the context can take its time: with Tempra open at the wrist the plan also goes straight there
            if WCSession.default.isReachable, data.count < 60_000 {
                WCSession.default.sendMessage([WatchPlan.key: data], replyHandler: nil) { _ in }
            }
        } catch {
            DebugLog.shared.add("error", "watch", "Scheda non inviata: \(error.localizedDescription)")
        }
    }

    /// Opens the watch app on today's session.
    func startOnWatch() {
        send()
        let configuration = HKWorkoutConfiguration()
        configuration.activityType = .traditionalStrengthTraining
        configuration.locationType = .indoor
        HKHealthStore().startWatchApp(with: configuration) { ok, error in
            let text = ok ? "Aperta sull'orologio: puoi lasciare qui il telefono." : "Non riesco ad aprirla da qui: apri Tempra sull'orologio."
            if let error { DebugLog.shared.add("error", "watch", error.localizedDescription) }
            Task { @MainActor in self.message = text }
        }
    }

    fileprivate func state(paired: Bool, installed: Bool) {
        self.paired = paired
        let new = installed && !self.installed
        self.installed = installed
        if new { sent = nil }
        send()
    }

    /// Sets of a jump set changed at the wrist: the same setting as − and + in the session.
    func apply(_ edit: WatchSetsEdit) {
        guard let day = WorkoutPlan.days.first(where: { $0.name == edit.day }) else { return }
        let now = AutoPlan.slots(day, phase: Progression.phase()).filter { $0.label.prefix { !$0.isNumber } == edit.block }.map(\.exercise.sets).max()
        guard let now, now != edit.sets else { return }
        SessionRules.setAdjustment(SessionRules.adjustment(day: edit.day, block: edit.block) + edit.sets - now, day: edit.day, block: edit.block)
    }

    fileprivate func receive(edit data: Data?) {
        if let data, let edit = try? JSONDecoder().decode(WatchSetsEdit.self, from: data) { apply(edit) }
    }

    fileprivate func receive(set data: Data?, finished: Bool, asked: Bool) {
        if let data, let set = try? JSONDecoder().decode(WatchSet.self, from: data) {
            AutoSets.shared.add(watch: set, context: AppData.container.mainContext)
        }
        if finished { Supplements.workoutFinished() }
        if asked { sent = nil }
        send()
    }
}

extension WatchLink: WCSessionDelegate {
    nonisolated func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState, error: Error?) { tell(session) }
    nonisolated func sessionWatchStateDidChange(_ session: WCSession) { tell(session) }
    nonisolated func sessionDidBecomeInactive(_ session: WCSession) {}
    // another watch: start again with that one
    nonisolated func sessionDidDeactivate(_ session: WCSession) { session.activate() }
    nonisolated func session(_ session: WCSession, didReceiveUserInfo userInfo: [String: Any] = [:]) { tell(userInfo) }
    nonisolated func session(_ session: WCSession, didReceiveMessage message: [String: Any]) { tell(message) }

    private nonisolated func tell(_ session: WCSession) {
        let paired = session.isPaired, installed = session.isWatchAppInstalled
        DispatchQueue.main.async { MainActor.assumeIsolated { self.state(paired: paired, installed: installed) } }
    }

    // DispatchQueue.main keeps the order of arrival: a correction must not come before its set
    private nonisolated func tell(_ info: [String: Any]) {
        let edit = info[WatchSetsEdit.key] as? Data
        let set = info[WatchSet.key] as? Data, finished = info[WatchSet.finishKey] != nil, asked = info[WatchSet.askKey] != nil
        DispatchQueue.main.async { MainActor.assumeIsolated {
            self.receive(edit: edit)
            self.receive(set: set, finished: finished, asked: asked)
        } }
    }
}

extension WatchPlan {
    /// Today's plan as the session screen of the iPhone shows it: swaps, wave, sets added or removed, loads.
    @MainActor static func current(context: ModelContext, day today: String = DayId.today) -> WatchPlan {
        let phase = Progression.phase()
        let logs = (try? context.fetch(FetchDescriptor<SetLog>(sortBy: [SortDescriptor(\SetLog.createdAt)]))) ?? []
        let done = Dictionary(grouping: logs.filter { $0.day == today }, by: \.exercise)
        let store = SensorStore.shared, marks = store.detected(on: today).filter { $0.status != .eliminata }
        /// The id the watch gave the set; for one written on the iPhone, always the same id made from its time.
        func id(_ log: SetLog) -> UUID {
            let mark = marks.first { $0.exercise == log.exercise && abs($0.logDate.timeIntervalSince(log.createdAt)) < 0.01 }
            if let uid = mark.flatMap({ UUID(uuidString: $0.uid) }) { return uid }
            var bits = log.createdAt.timeIntervalSinceReferenceDate.bitPattern, bytes = [UInt8](repeating: 0, count: 16)
            for i in 0..<8 { bytes[i] = UInt8(truncatingIfNeeded: bits); bits >>= 8 }
            return NSUUID(uuidBytes: bytes) as UUID
        }
        let days = WorkoutPlan.days.map { day in
            Day(name: day.name, focus: day.focus, items: AutoPlan.slots(day, phase: phase).map { slot in
                let e = slot.exercise, mine = done[e.name] ?? []
                let start = LoadAdvisor.start(e, dayName: day.name, logs: logs)
                let kg = mine.last.map { AutoProgress.nextLoad(e, kg: $0.kg, reps: $0.reps) } ?? start.kg
                return Item(label: slot.label, block: slot.block, name: e.name, range: e.reps, sets: e.sets, target: start.reps, kg: kg,
                            step: AutoProgress.step(for: e.name, kg: kg), rest: slot.rest + UserDefaults.standard.integer(forKey: "rest.extra"),
                            counting: SensorSupport.of(e, source: .orologio).forWatch,
                            offset: store.profile(e.name, source: .orologio).offset, dropset: e.dropset != nil, done: mine.count,
                            log: mine.map { Done(id: id($0), reps: $0.reps, kg: $0.kg, at: $0.createdAt) })
            })
        }
        let pick = UserDefaults.standard.object(forKey: "workout.pick." + today) as? Int
        let index = WorkoutPlan.current(logs: logs.suffix(400).map { (day: $0.day, exercise: $0.exercise) }, today: today, pick: pick.flatMap { $0 >= 0 ? $0 : nil })
        return WatchPlan(date: today, days: days, today: index, known: AutoSets.fromWatch)
    }
}

extension SensorSupport {
    var forWatch: WatchPlan.Counting {
        switch self {
        case .misurato: .misurato
        case .daVerificare: .daVerificare
        case .no: .no
        }
    }
}

extension AutoSets {
    /// Sets of the watch already written: they are named in the plan, so the watch stops counting them as its own.
    static var fromWatch: [UUID] {
        get { (UserDefaults.standard.stringArray(forKey: "watch.known") ?? []).compactMap(UUID.init) }
        set { UserDefaults.standard.set(newValue.suffix(150).map(\.uuidString), forKey: "watch.known") }
    }
}

/// In the session, only when the watch app is installed.
struct WatchStartRow: View {
    @ObservedObject private var link = WatchLink.shared

    var body: some View {
        if link.installed {
            VStack(alignment: .leading, spacing: 6) {
                Button { link.startOnWatch() } label: { Label("Conta con l'Apple Watch", systemImage: "applewatch.radiowaves.left.and.right").frame(maxWidth: .infinity) }
                    .glassButton()
                    .accessibilityIdentifier("watch-start")
                if let message = link.message { Text(message).font(.footnote).foregroundStyle(.secondary) }
            }
        }
    }
}
