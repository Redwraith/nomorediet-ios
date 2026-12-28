import SwiftUI

/// The same tempered steel as on the iPhone, on black: the watch has no light mode.
enum Steel {
    static let straw = Color(red: 0.95, green: 0.75, blue: 0.39)
    static let bronze = Color(red: 0.88, green: 0.51, blue: 0.28)
    static let violet = Color(red: 0.65, green: 0.42, blue: 0.84)
    static let blue = Color(red: 0.36, green: 0.61, blue: 0.92)
    static let accent = Color(red: 0.58, green: 0.76, blue: 0.96)
    static let action = LinearGradient(colors: [Color(red: 0.70, green: 0.33, blue: 0.16), Color(red: 0.49, green: 0.24, blue: 0.62), Color(red: 0.16, green: 0.39, blue: 0.73)],
                                       startPoint: .leading, endPoint: .trailing)
    /// The colours over `span` of the circle; past the end it goes back to straw, or the round cap of the start turns blue.
    static func ring(_ span: Double) -> AngularGradient {
        AngularGradient(stops: [.init(color: straw, location: 0), .init(color: bronze, location: span / 3), .init(color: violet, location: span * 2 / 3),
                                .init(color: blue, location: span * 0.96), .init(color: blue, location: (1 + span) / 2), .init(color: straw, location: (1 + span) / 2 + 0.001)],
                        center: .center)
    }
}

extension Font {
    static func display(_ size: CGFloat) -> Font { .system(size: size, weight: .heavy).width(.expanded) }
}

struct ActionStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline).foregroundStyle(.white)
            .frame(maxWidth: .infinity, minHeight: 44)
            .background(Steel.action, in: Capsule())
            .scaleEffect(configuration.isPressed ? 0.95 : 1)
            .animation(.spring(response: 0.2, dampingFraction: 0.7), value: configuration.isPressed)
    }
}

struct Badge: View {
    var text: String
    var body: some View {
        Text(text).font(.system(size: 13, weight: .heavy).width(.expanded))
            .padding(.horizontal, 7).padding(.vertical, 3)
            .background(Color.white.opacity(0.16), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
    }
}

struct RootView: View {
    @EnvironmentObject private var workout: WatchWorkout
    @State private var page = 1

    var body: some View {
        switch workout.phase {
        case .idle: HomeView()
        case .finished: DoneView()
        case .exercise, .rest:
            TabView(selection: $page) {
                ControlsView(page: $page).tag(0)
                Group {
                    if case let .rest(from, until) = workout.phase { RestView(from: from, until: until) } else { ExerciseView() }
                }
                .tag(1)
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
        }
    }
}

/// Today's session and one button.
struct HomeView: View {
    @EnvironmentObject private var model: WatchModel
    @EnvironmentObject private var workout: WatchWorkout

    var body: some View {
        if let day = workout.day {
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    Text(day.name).font(.display(22)).lineLimit(1).minimumScaleFactor(0.6)
                    Text(day.focus).font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    Button { model.start() } label: { Label("Inizia", systemImage: "play.fill") }
                        .buttonStyle(ActionStyle())
                        .padding(.vertical, 2)
                    ForEach(day.items) { item in
                        HStack(alignment: .firstTextBaseline, spacing: 7) {
                            Badge(text: item.label)
                            VStack(alignment: .leading, spacing: 0) {
                                Text(item.name).font(.footnote.weight(.semibold)).lineLimit(2)
                                Text("\(item.sets) × \(item.range) · \(item.kg.kg) kg").font(.caption2).foregroundStyle(.secondary)
                            }
                        }
                    }
                    if let days = workout.plan?.days, days.count > 1 {
                        Button("Un altro giorno") { workout.choose(day: workout.dayIndex + 1) }.font(.footnote)
                    }
                }
                .padding(.horizontal, 4)
            }
        } else {
            VStack(spacing: 8) {
                Image(systemName: "iphone.gen3").font(.title2).foregroundStyle(Steel.accent)
                Text("Apri Tempra sull'iPhone").font(.headline)
                Text("La scheda arriva qui da sola.").font(.footnote).foregroundStyle(.secondary)
            }
            .multilineTextAlignment(.center)
        }
    }
}

/// The set being done: reps counted by the wrist, load with the crown, one button.
struct ExerciseView: View {
    @EnvironmentObject private var workout: WatchWorkout
    @EnvironmentObject private var runner: WorkoutRunner
    @FocusState private var field: Field?
    @State private var editing = false
    enum Field { case reps, kg }

    var body: some View {
        if let item = workout.item {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    Badge(text: item.label)
                    Text("Serie \(workout.number()) di \(item.sets)").font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                    if runner.heart > 0 {
                        Label("\(runner.heart)", systemImage: "heart.fill").font(.caption2.monospacedDigit()).foregroundStyle(.red).labelStyle(.titleAndIcon)
                    }
                }
                Text(item.name).font(.headline).lineLimit(2).minimumScaleFactor(0.75).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                HStack(spacing: 6) {
                    pill(.reps, "\(workout.shownReps)", workout.live != nil ? "conto" : "rip.")
                        .digitalCrownRotation(Binding(get: { Double(workout.shownReps) }, set: { workout.set(reps: Int($0.rounded())) }),
                                              from: 1, through: 60, by: 1, sensitivity: .low, isContinuous: false, isHapticFeedbackEnabled: true)
                    pill(.kg, workout.kg.kg, "kg")
                        .digitalCrownRotation(Binding(get: { workout.kg }, set: { workout.set(kg: ($0 / item.step).rounded() * item.step) }),
                                              from: 0, through: 400, by: item.step, sensitivity: .low, isContinuous: false, isHapticFeedbackEnabled: true)
                }
                Button { workout.finishSet() } label: { Text("Fatta") }.buttonStyle(ActionStyle())
                foot(item)
            }
            .padding(.horizontal, 4)
            .onAppear { field = .kg }
            .onChange(of: item.id) { field = .kg }
            .sheet(isPresented: $editing) { EditView() }
        }
    }

    @ViewBuilder private func foot(_ item: WatchPlan.Item) -> some View {
        Group {
            if let last = workout.last {
                Button { editing = true } label: { Text("Ultima: \(last.reps) × \(last.kg.kg) kg · correggi").lineLimit(1).minimumScaleFactor(0.7) }
                    .buttonStyle(.plain)
            } else if item.counting == .no {
                Text("Qui le ripetizioni le segni tu").lineLimit(1).minimumScaleFactor(0.7)
            } else {
                Text(runner.problem ?? "Le ripetizioni le conto io").lineLimit(runner.problem == nil ? 1 : 3).minimumScaleFactor(0.7)
            }
        }
        .font(.caption2).foregroundStyle(.secondary).frame(maxWidth: .infinity)
    }

    /// Tap it, then turn the crown.
    private func pill(_ id: Field, _ value: String, _ unit: String) -> some View {
        let counting = id == .reps && workout.live != nil
        return HStack(alignment: .firstTextBaseline, spacing: 3) {
            Text(value).font(.display(32)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.5).contentTransition(.numericText())
                .foregroundStyle(counting ? Steel.straw : .white)
            Text(unit).font(.caption2).foregroundStyle(.secondary).fixedSize()
        }
        .padding(.horizontal, 6)
        .frame(maxWidth: .infinity, minHeight: 46)
        .background(Color.white.opacity(0.1), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(field == id ? Steel.straw : .clear, lineWidth: 2) }
        .contentShape(Rectangle())
        .focusable()
        .focused($field, equals: id)
        .onTapGesture { field = id }
        .animation(.snappy(duration: 0.2), value: value)
    }
}

/// The rest runs down by itself; a tap on the wrist when it is over.
struct RestView: View {
    var from: Date
    var until: Date
    @EnvironmentObject private var workout: WatchWorkout
    @State private var editing = false

    var body: some View {
        VStack(spacing: 6) {
            if let next = workout.item {
                VStack(spacing: 0) {
                    Text("Poi \(next.label)").font(.caption2).foregroundStyle(.secondary)
                    Text(next.name).font(.footnote.weight(.semibold)).lineLimit(2).minimumScaleFactor(0.8).multilineTextAlignment(.center)
                }
            }
            ZStack {
                TimelineView(.periodic(from: .now, by: 1)) { time in
                    let left = max(0, min(1, until.timeIntervalSince(time.date) / max(1, until.timeIntervalSince(from))))
                    ZStack {
                        Circle().stroke(Color.white.opacity(0.12), lineWidth: 8)
                        Circle().trim(from: 0, to: left).stroke(Steel.ring(1), style: StrokeStyle(lineWidth: 8, lineCap: .round)).rotationEffect(.degrees(-90))
                            .animation(.linear(duration: 1), value: left)
                    }
                }
                VStack(spacing: 2) {
                    if until > .now {
                        Text(timerInterval: Date.now...until, countsDown: true).font(.display(26)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.6)
                            .multilineTextAlignment(.center)
                    }
                    if let last = workout.last {
                        Button { editing = true } label: { Text("\(last.reps) × \(last.kg.kg)").font(.caption2.weight(.semibold)).foregroundStyle(Steel.accent) }
                            .buttonStyle(.plain).accessibilityLabel("Correggi l'ultima serie")
                    }
                }
                .padding(.horizontal, 14)
            }
            .aspectRatio(1, contentMode: .fit)
            .padding(4)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .padding(.horizontal, 4)
        // in the corners the ring leaves free
        .overlay(alignment: .bottomLeading) { corner("+15") { workout.addRest(15) }.accessibilityLabel("Aggiungi 15 secondi") }
        .overlay(alignment: .bottomTrailing) { corner(nil) { workout.skipRest() }.accessibilityLabel("Salta il recupero") }
        .sheet(isPresented: $editing) { EditView() }
    }

    private func corner(_ text: String?, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Group { if let text { Text(text) } else { Image(systemName: "forward.fill") } }
                .font(.footnote.weight(.bold)).foregroundStyle(Steel.accent)
                .frame(width: 42, height: 42).background(Color.white.opacity(0.14), in: Circle())
        }
        .buttonStyle(.plain)
    }
}

/// The last set, corrected with the crown: the count learns from it.
struct EditView: View {
    @EnvironmentObject private var workout: WatchWorkout
    @Environment(\.dismiss) private var dismiss
    @State private var reps = 0.0
    @State private var kg = 0.0
    @FocusState private var field: Bool?

    var body: some View {
        ScrollView {
            VStack(spacing: 8) {
                Text(workout.last?.exercise ?? "").font(.footnote.weight(.semibold)).lineLimit(2).multilineTextAlignment(.center)
                HStack(spacing: 6) {
                    box("\(Int(reps.rounded()))", "rip.", true)
                        .digitalCrownRotation($reps, from: 1, through: 60, by: 1, sensitivity: .low, isContinuous: false, isHapticFeedbackEnabled: true)
                    box(kg.kg, "kg", false)
                        .digitalCrownRotation($kg, from: 0, through: 400, by: 0.5, sensitivity: .medium, isContinuous: false, isHapticFeedbackEnabled: true)
                }
                Button { workout.correctLast(reps: Int(reps.rounded()), kg: (kg * 2).rounded() / 2); dismiss() } label: { Text("Salva") }.buttonStyle(ActionStyle())
                Button("Non era una serie", role: .destructive) { workout.deleteLast(); dismiss() }.font(.footnote)
            }
        }
        .onAppear {
            reps = Double(workout.last?.reps ?? 10)
            kg = workout.last?.kg ?? 0
            field = true
        }
    }

    private func box(_ value: String, _ unit: String, _ id: Bool) -> some View {
        VStack(spacing: 0) {
            Text(value).font(.display(24)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.5)
            Text(unit).font(.caption2).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity).padding(.vertical, 6)
        .background(Color.white.opacity(0.1), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(field == id ? Steel.straw : .clear, lineWidth: 2) }
        .focusable()
        .focused($field, equals: id)
        .onTapGesture { field = id }
    }
}

/// Swipe right during the session.
struct ControlsView: View {
    @Binding var page: Int
    @EnvironmentObject private var model: WatchModel
    @EnvironmentObject private var workout: WatchWorkout

    var body: some View {
        VStack(spacing: 8) {
            Button { workout.skipExercise(); page = 1 } label: { Label("Cambia esercizio", systemImage: "arrow.uturn.right") }
            Button(role: .destructive) { page = 1; model.stop() } label: { Label("Fine allenamento", systemImage: "stop.fill") }
        }
        .font(.footnote.weight(.semibold))
    }
}

struct DoneView: View {
    @EnvironmentObject private var model: WatchModel
    @EnvironmentObject private var workout: WatchWorkout
    @EnvironmentObject private var runner: WorkoutRunner

    var body: some View {
        let kg = workout.session.reduce(0) { $0 + $1.kg * Double($1.reps) }
        ScrollView {
            VStack(spacing: 6) {
                ZStack {
                    Circle().trim(from: 0, to: 0.74).stroke(Steel.ring(0.74), style: StrokeStyle(lineWidth: 9, lineCap: .round)).rotationEffect(.degrees(137))
                    VStack(spacing: 0) {
                        Text(kg.it()).font(.display(24)).lineLimit(1).minimumScaleFactor(0.5)
                        Text("kg sollevati").font(.caption2).foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 14)
                }
                .frame(width: 112, height: 112).padding(5)
                Text(workout.session.isEmpty ? "Per oggi è tutto fatto" : "Bravo, ce l'hai fatta!").font(.headline)
                Text("\(workout.session.count) serie" + (runner.kcal > 0 ? " · \(runner.kcal) kcal" : "")).font(.footnote).foregroundStyle(.secondary)
                Button { workout.close() } label: { Text("Fine") }.buttonStyle(ActionStyle())
            }
            .multilineTextAlignment(.center)
        }
    }
}
