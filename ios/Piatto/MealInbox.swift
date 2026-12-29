import CryptoKit
import Network
import Photos
import PhotosUI
import SwiftData
import SwiftUI

/// A photo on its way in, whatever brought it.
struct IncomingPhoto {
    /// Same photo, same key: importing twice does nothing.
    var key: String
    var takenAt: Date
    var data: Data
}

/// Where meal photos come from. Today: an album of the photo library (the glasses' own app saves there) and the mock.
/// A direct link to the glasses gets here when the real ones say which protocol they speak (tools/sensori, prova_occhiali).
protocol MealPhotoSource {
    var name: String { get }
    func photos(after date: Date) async throws -> [IncomingPhoto]
}

/// The album where the glasses' app saves its photos, chosen by the user.
struct AlbumPhotoSource: MealPhotoSource {
    struct Album: Identifiable, Hashable {
        var id: String
        var title: String
        var count: Int
        /// Names used by the apps of this kind of glasses.
        var likely: Bool { ["dpvr", "heycyan", "glasses", "occhiali"].contains { title.lowercased().contains($0) } }
    }

    var name = "Occhiali"
    var album: String
    /// Photos already seen: not read again.
    var known: Set<String> = []

    static func allowed() async -> Bool {
        let status = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        return status == .authorized || status == .limited
    }

    static func albums() -> [Album] {
        var out: [Album] = []
        PHAssetCollection.fetchAssetCollections(with: .album, subtype: .any, options: nil).enumerateObjects { c, _, _ in
            out.append(Album(id: c.localIdentifier, title: c.localizedTitle ?? "Senza nome", count: PHAsset.fetchAssets(in: c, options: nil).count))
        }
        return out.sorted { ($0.likely ? 0 : 1, $0.title) < ($1.likely ? 0 : 1, $1.title) }
    }

    func photos(after date: Date) async throws -> [IncomingPhoto] {
        guard let collection = PHAssetCollection.fetchAssetCollections(withLocalIdentifiers: [album], options: nil).firstObject else { return [] }
        let options = PHFetchOptions()
        options.predicate = NSPredicate(format: "mediaType == %d AND creationDate > %@", PHAssetMediaType.image.rawValue, date as NSDate)
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: true)]
        options.fetchLimit = 20
        var assets: [PHAsset] = []
        PHAsset.fetchAssets(in: collection, options: options).enumerateObjects { asset, _, _ in assets.append(asset) }
        var out: [IncomingPhoto] = []
        for asset in assets where !known.contains(asset.localIdentifier) {
            if let data = await Self.data(of: asset) {
                out.append(IncomingPhoto(key: asset.localIdentifier, takenAt: asset.creationDate ?? .now, data: data))
            }
        }
        return out
    }

    static func data(of asset: PHAsset) async -> Data? {
        let options = PHImageRequestOptions()
        options.deliveryMode = .highQualityFormat
        options.isNetworkAccessAllowed = true
        return await withCheckedContinuation { done in
            PHImageManager.default().requestImageDataAndOrientation(for: asset, options: options) { data, _, _, _ in done.resume(returning: data) }
        }
    }
}

/// Glasses that take a photo every time they are asked: for the tests and for "Prova senza dispositivi".
struct MockGlasses: MealPhotoSource {
    var name = "Occhiali simulati"
    var shots: [Date]

    func photos(after date: Date) async throws -> [IncomingPhoto] {
        shots.filter { $0 > date }.map { IncomingPhoto(key: "finta-\(Int($0.timeIntervalSince1970))", takenAt: $0, data: Self.picture) }
    }

    static var picture: Data {
        UIGraphicsImageRenderer(size: CGSize(width: 368, height: 480)).jpegData(withCompressionQuality: 0.8) { c in
            UIColor.brown.setFill()
            c.fill(CGRect(x: 0, y: 0, width: 368, height: 480))
            UIColor.white.setFill()
            c.cgContext.fillEllipse(in: CGRect(x: 34, y: 90, width: 300, height: 300))
            UIColor.systemRed.setFill()
            c.cgContext.fillEllipse(in: CGRect(x: 94, y: 150, width: 180, height: 180))
        }
    }

    static func recognise(_ image: UIImage) async throws -> FoodAI.Result {
        let pasta = Nutrients(kcal: 157, protein: 5.8, carbs: 30.9, fat: 0.9, fiber: 1.8)
        let sauce = Nutrients(kcal: 55, protein: 1.4, carbs: 6, fat: 2.8, fiber: 1.5)
        return FoodAI.Result(dish: "Pasta al pomodoro (simulata)",
                             items: [FoodAI.Item(name: "Pasta cotta", grams: 200, per100: pasta, confidence: "media"),
                                     FoodAI.Item(name: "Sugo al pomodoro", grams: 90, per100: sauce, confidence: "media")],
                             note: "")
    }
}

/// Photos waiting to become meals. They are kept on the iPhone and recognised when there is a connection: a photo taken
/// where the phone does not receive is not lost, and nothing goes into the diary without a tap (unless the user wants it).
@MainActor
final class MealInbox: ObservableObject {
    static let shared = MealInbox(store: .shared)

    let store: SensorStore
    var recognise: (UIImage) async throws -> FoodAI.Result
    @Published private(set) var working = false
    private let network = NWPathMonitor()
    /// The simulated one leaves widgets and reminders alone.
    private let real: Bool

    init(store: SensorStore, real: Bool = true, recognise: ((UIImage) async throws -> FoodAI.Result)? = nil) {
        self.store = store
        self.real = real
        self.recognise = recognise ?? { image in
            try await MealRecognizer.recognize(MealRecognizer.Input(image: image), foods: FoodDatabase.foods)
        }
    }

    static var album: String? {
        get { UserDefaults.standard.string(forKey: "glasses.album") }
        set { UserDefaults.standard.set(newValue, forKey: "glasses.album") }
    }
    /// The dishes go into the diary by themselves, with an "Annulla" in Oggi. It can be turned off.
    static var automatic: Bool { UserDefaults.standard.object(forKey: "glasses.automatic") as? Bool ?? true }
    /// Photos older than the day the glasses were connected are left alone.
    private static var since: Date {
        UserDefaults.standard.object(forKey: "glasses.since") as? Date ?? Calendar.current.startOfDay(for: .now)
    }
    static func connected() { UserDefaults.standard.set(Calendar.current.startOfDay(for: .now), forKey: "glasses.since") }
    /// Added by themselves and not yet looked at by the user.
    @Published private(set) var news = UserDefaults.standard.stringArray(forKey: "glasses.news") ?? [] {
        didSet { if real { UserDefaults.standard.set(news, forKey: "glasses.news") } }
    }

    /// Coming back online starts the queue again, without opening anything.
    func watchNetwork() {
        network.pathUpdateHandler = { [weak self] path in
            guard path.status == .satisfied else { return }
            Task { @MainActor in await self?.process() }
        }
        network.start(queue: .global(qos: .utility))
    }

    /// When the app opens: new photos from the album, then the recognition of what is waiting.
    func refresh() async {
        if PHPhotoLibrary.authorizationStatus(for: .readWrite) != .notDetermined {
            let known = Set(store.fetch(MealPhoto.self).map(\.key))
            var sources: [MealPhotoSource] = []
            if let album = Self.album { sources.append(AlbumPhotoSource(album: album, known: known)) }
            if let signature = GlassesSignature.saved { sources.append(GlassesPhotoSource(signature: signature, known: known)) }
            // photos carry the hour they were taken, not the one they were transferred: look back two days, never before the connection
            let from = max(Self.since, Date.now.addingTimeInterval(-48 * 3600))
            for source in sources {
                if let new = try? await source.photos(after: from), !new.isEmpty { add(notDirect(new), from: source.name) }
            }
        }
        await process()
    }

    /// The big copy of a shot that already came over Bluetooth, imported later by the glasses' app: not a second meal.
    func notDirect(_ photos: [IncomingPhoto]) -> [IncomingPhoto] {
        let direct = store.fetch(MealPhoto.self).filter { $0.source == GlassesLink.source }.map(\.takenAt)
        return photos.filter { photo in !direct.contains { abs($0.timeIntervalSince(photo.takenAt)) < 60 } }
    }

    func add(_ photos: [IncomingPhoto], from source: String) {
        for photo in photos {
            let key = photo.key
            guard store.fetch(where: #Predicate<MealPhoto> { $0.key == key }).isEmpty, let image = UIImage(data: photo.data),
                  // a small one stays as it is: writing it again only loses detail
                  let small = max(image.size.width, image.size.height) <= 1568 ? photo.data : image.thumbnailJPEG(maxSide: 1568) else { continue }
            store.context.insert(MealPhoto(key: key, source: source, takenAt: photo.takenAt, image: small))
        }
        store.save()
    }

    /// One at a time, oldest first. Without a connection the queue stops and stays as it is.
    func process() async {
        guard !working else { return }
        working = true
        defer { working = false }
        let waiting = MealPhoto.Status.attesa.rawValue
        for photo in store.fetch(sort: [SortDescriptor(\MealPhoto.takenAt)], where: #Predicate<MealPhoto> { $0.statusRaw == waiting }) {
            guard let image = photo.image.flatMap({ UIImage(data: $0) }) else {
                photo.status = .scartata
                continue
            }
            do {
                let result = try await recognise(image)
                photo.dish = result.dish
                photo.note = result.note
                photo.items = result.items.map { SavedMeal.Item(name: $0.name, grams: $0.grams, per100: $0.per100) }
                photo.status = .pronta
            } catch let failure as FoodAI.Failure {
                switch failure {
                case .notFood:
                    photo.status = .scartata
                    photo.note = failure.localizedDescription
                case .network, .noKey, .badKey:
                    photo.note = failure.localizedDescription
                    store.save()
                    return
                case .refused, .empty, .server: failed(photo, failure)
                }
            } catch is URLError {
                store.save()
                return
            } catch {
                failed(photo, error)
            }
            store.save()
        }
        store.save()
    }

    private func failed(_ photo: MealPhoto, _ error: Error) {
        photo.attempts += 1
        photo.note = error.localizedDescription
        if photo.attempts >= 3 { photo.status = .daRivedere }
    }

    func retry(_ photo: MealPhoto) {
        photo.attempts = 0
        photo.status = .attesa
        store.save()
        Task { await process() }
    }

    func discard(_ photo: MealPhoto) {
        photo.status = .scartata
        photo.image = nil
        store.save()
    }

    /// Into the diary, on the day and at the meal when the photo was taken.
    func save(_ photo: MealPhoto, items: [SavedMeal.Item]? = nil, slot: MealSlot? = nil, context: ModelContext) {
        let items = items ?? photo.items
        guard photo.status != .salvata, !items.isEmpty else { return }
        let day = DayId.string(photo.takenAt), slot = slot ?? MealSlot.at(photo.takenAt)
        let thumb = photo.image.flatMap { UIImage(data: $0) }?.thumbnailJPEG()
        for (i, item) in items.enumerated() where item.grams > 0 {
            let entry = FoodEntry(day: day, slot: slot, name: item.name, grams: item.grams, per100: item.per100, photo: i == 0 ? thumb : nil)
            entry.createdAt = photo.takenAt
            context.insert(entry)
        }
        try? context.save()
        photo.items = items
        photo.status = .salvata
        photo.image = nil
        store.save()
        if real { Sync.afterFoodChange(context: context, day: day) }
    }

    /// Everything recognised goes into the diary, when the user wants it so. Returns what was added.
    @discardableResult
    func saveReady(context: ModelContext) -> [MealPhoto] {
        guard Self.automatic else { return [] }
        let ready = pending.filter { $0.status == .pronta && $0.kcal > 0 }
        for photo in ready {
            save(photo, context: context)
            news.append(photo.key)
        }
        return ready
    }

    var newsPhotos: [MealPhoto] {
        guard !news.isEmpty else { return [] }
        return store.fetch(sort: [SortDescriptor(\MealPhoto.takenAt, order: .reverse)]).filter { news.contains($0.key) }
    }

    func seen() { news = [] }

    /// Takes back what a photo wrote in the diary.
    func undo(_ photo: MealPhoto, context: ModelContext) {
        let day = DayId.string(photo.takenAt), at = photo.takenAt
        let names = Set(photo.items.map(\.name))
        for entry in (try? context.fetch(FetchDescriptor<FoodEntry>(predicate: #Predicate { $0.day == day }))) ?? []
        where abs(entry.createdAt.timeIntervalSince(at)) < 0.5 && names.contains(entry.name) { context.delete(entry) }
        try? context.save()
        photo.status = .scartata
        news.removeAll { $0 == photo.key }
        store.save()
        if real { Sync.afterFoodChange(context: context, day: day) }
    }

    /// Still to be dealt with, newest first.
    var pending: [MealPhoto] {
        let closed = [MealPhoto.Status.salvata.rawValue, MealPhoto.Status.scartata.rawValue]
        return store.fetch(sort: [SortDescriptor(\MealPhoto.takenAt, order: .reverse)]).filter { !closed.contains($0.statusRaw) }
    }

    static func key(of data: Data) -> String { SHA256.hash(data: data).prefix(12).map { String(format: "%02x", $0) }.joined() }
}

/// In Oggi, only when the glasses brought something: what was added (with Annulla), or what is waiting.
struct MealInboxBanner: View {
    @ObservedObject private var inbox = MealInbox.shared
    @ObservedObject private var store = SensorStore.shared
    @Environment(\.modelContext) private var context
    @State private var showing = false

    var body: some View {
        let added = inbox.newsPhotos
        if !added.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Label("Aggiunto dagli occhiali", systemImage: "eyeglasses").font(.cardTitle)
                    Spacer()
                    Button("Va bene") { withAnimation(.snappy) { inbox.seen() } }.glassButton().controlSize(.small)
                }
                ForEach(added, id: \.key) { photo in
                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(photo.dish).font(.subheadline)
                            Text("\(MealSlot.at(photo.takenAt).title), \(photo.kcal.it()) kcal").font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 4)
                        Button("Annulla", role: .destructive) { withAnimation(.snappy) { inbox.undo(photo, context: context) } }.font(.footnote.weight(.semibold))
                    }
                }
            }
            .padding(16)
            .glassCard(18)
            .accessibilityIdentifier("glasses-news")
        }
        let photos = inbox.pending, ready = photos.filter { $0.status == .pronta }
        if !photos.isEmpty {
            Button { showing = true } label: {
                MenuRow(title: ready.first.map { "\($0.dish), \($0.kcal.it()) kcal" } ?? "Foto in attesa: \(photos.count)",
                        subtitle: ready.isEmpty ? "Le riconosco appena c'è connessione" : "Dagli occhiali: controlla e aggiungi", icon: "eyeglasses")
                    .glassCard(18)
            }
            .buttonStyle(PressStyle())
            .accessibilityIdentifier("meal-inbox")
            .sheet(isPresented: $showing) { MealInboxView(inbox: inbox) }
        }
    }
}

struct MealInboxView: View {
    @ObservedObject var inbox: MealInbox
    @ObservedObject private var store: SensorStore
    @Environment(\.dismiss) private var dismiss

    init(inbox: MealInbox) {
        self.inbox = inbox
        _store = ObservedObject(wrappedValue: inbox.store)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    if inbox.pending.isEmpty {
                        ContentUnavailableView("Nessuna foto in attesa", systemImage: "eyeglasses")
                    }
                    ForEach(inbox.pending, id: \.key) { MealPhotoCard(photo: $0, inbox: inbox) }
                }
                .padding(16)
            }
            .background(AppBackground())
            .navigationTitle("Foto dei pasti")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Fine") { dismiss() } } }
        }
    }
}

private struct MealPhotoCard: View {
    var photo: MealPhoto
    @ObservedObject var inbox: MealInbox
    @Environment(\.modelContext) private var context
    @State private var items: [SavedMeal.Item] = []
    @State private var slot = MealSlot.pranzo

    private var total: Nutrients { items.reduce(Nutrients.zero) { $0 + $1.per100.scaled($1.grams / 100) } }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let data = photo.image, let image = UIImage(data: data) {
                Image(uiImage: image).resizable().scaledToFill().frame(height: 160).frame(maxWidth: .infinity)
                    .clipShape(RoundedRectangle(cornerRadius: 14))
            }
            Text(photo.dish.isEmpty ? "Da riconoscere" : photo.dish).font(.headline)
            Text("\(DayId.label(DayId.string(photo.takenAt))), \(photo.takenAt.formatted(date: .omitted, time: .shortened)) · \(photo.source)")
                .font(.caption).foregroundStyle(.secondary)
            if photo.status == .pronta {
                ForEach(items.indices, id: \.self) { i in
                    HStack {
                        Text(items[i].name).font(.subheadline).frame(maxWidth: .infinity, alignment: .leading)
                        TextField("g", value: $items[i].grams, format: .number.precision(.fractionLength(0)))
                            .keyboardType(.numberPad).multilineTextAlignment(.trailing).textFieldStyle(.roundedBorder).frame(width: 72)
                        Text("g").font(.caption).foregroundStyle(.secondary)
                        // zero grams = not in this meal
                        Button { items[i].grams = 0 } label: { Image(systemName: "xmark.circle") }
                            .buttonStyle(.plain).foregroundStyle(.secondary).accessibilityLabel("Togli \(items[i].name)")
                    }
                }
                Text("\(total.kcal.it()) kcal · P \(total.protein.it()) g · C \(total.carbs.it()) g · G \(total.fat.it()) g")
                    .font(.subheadline.monospacedDigit()).foregroundStyle(Theme.accent)
                Picker("Pasto", selection: $slot) { ForEach(MealSlot.allCases) { Text($0.title).tag($0) } }.pickerStyle(.segmented)
                Button { inbox.save(photo, items: items, slot: slot, context: context) } label: {
                    Label("Aggiungi al diario", systemImage: "checkmark").frame(maxWidth: .infinity)
                }
                .glassProminentButton().disabled(total.kcal <= 0)
            } else if photo.status == .daRivedere {
                Button("Riprova") { inbox.retry(photo) }.glassButton()
            }
            if !photo.note.isEmpty { Text(photo.note).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
            Button("Scarta la foto", role: .destructive) { inbox.discard(photo) }.font(.caption)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .glassCard(18)
        .onAppear { load() }
        .onChange(of: photo.statusRaw) { _, _ in load() }
    }

    private func load() {
        items = photo.items
        slot = MealSlot.at(photo.takenAt)
    }
}
