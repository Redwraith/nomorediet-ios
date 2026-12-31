import AppIntents
import ImageIO
import Photos
import PhotosUI
import SwiftData
import SwiftUI
import UserNotifications

/// The app's database, opened once and shared by the screens and by the actions that run with the app closed.
enum AppData {
    @MainActor static let container: ModelContainer = {
        do {
            return try ModelContainer(for: FoodEntry.self, WeightEntry.self, SavedMeal.self, CustomFood.self, SetLog.self, DayInfo.self)
        } catch { fatalError("Archivio non apribile: \(error)") }
    }()
}

/// What tells a photo taken by the glasses from the others in the library. The G6 has no public protocol, and nobody
/// says in which album its app saves: so Tempra looks at one photo chosen by the user and learns its marks.
struct GlassesSignature: Codable, Equatable {
    var make = ""
    var model = ""
    var width = 0
    var height = 0
    /// Letters of the file name before the numbers: "DPVR_2026…" → "dpvr".
    var prefix = ""

    private static let key = "glasses.signature"
    static var saved: GlassesSignature? {
        get { UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode(Self.self, from: $0) } }
        set { UserDefaults.standard.set(newValue.flatMap { try? JSONEncoder().encode($0) }, forKey: key) }
    }

    init(make: String = "", model: String = "", width: Int = 0, height: Int = 0, filename: String = "") {
        self.make = make.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        self.model = model.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        self.width = width
        self.height = height
        self.prefix = String(filename.lowercased().prefix { !$0.isNumber && $0 != "." })
    }

    init(data: Data, width: Int, height: Int, filename: String) {
        let tiff = CGImageSourceCreateWithData(data as CFData, nil)
            .flatMap { CGImageSourceCopyPropertiesAtIndex($0, 0, nil) as? [CFString: Any] }?[kCGImagePropertyTIFFDictionary] as? [CFString: Any]
        self.init(make: tiff?[kCGImagePropertyTIFFMake] as? String ?? "", model: tiff?[kCGImagePropertyTIFFModel] as? String ?? "",
                  width: width, height: height, filename: filename)
    }

    var fromPhone: Bool { make == "apple" }
    var hasCamera: Bool { !make.isEmpty || !model.isEmpty }
    /// To show the user: "dpvr g6, 3264 × 2448".
    var title: String { ([make, model].filter { !$0.isEmpty }.joined(separator: " ").uppercased() + (hasCamera ? ", " : "") + "\(width) × \(height)") }

    private func sameSize(_ other: GlassesSignature) -> Bool {
        (width == other.width && height == other.height) || (width == other.height && height == other.width)
    }

    /// Cheap check before the photo is read: size or name.
    func mayMatch(_ other: GlassesSignature) -> Bool { sameSize(other) || (!prefix.isEmpty && prefix == other.prefix) }

    /// With a camera written in the photo, that decides. Without one, size and file name must both agree.
    func matches(_ other: GlassesSignature) -> Bool {
        if hasCamera { return make == other.make && model == other.model }
        return !other.hasCamera && sameSize(other) && prefix == other.prefix
    }
}

/// New photos of the library that carry the marks of the glasses, wherever their app saved them.
struct GlassesPhotoSource: MealPhotoSource {
    var name = "Occhiali"
    var signature: GlassesSignature
    /// Photos already seen: not read again.
    var known: Set<String> = []

    static func describe(_ asset: PHAsset) -> GlassesSignature {
        GlassesSignature(width: asset.pixelWidth, height: asset.pixelHeight,
                         filename: PHAssetResource.assetResources(for: asset).first?.originalFilename ?? "")
    }

    func photos(after date: Date) async throws -> [IncomingPhoto] {
        let options = PHFetchOptions()
        options.predicate = NSPredicate(format: "mediaType == %d AND creationDate > %@", PHAssetMediaType.image.rawValue, date as NSDate)
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        options.fetchLimit = 150
        var assets: [PHAsset] = []
        PHAsset.fetchAssets(with: options).enumerateObjects { asset, _, _ in assets.append(asset) }
        var out: [IncomingPhoto] = []
        for asset in assets where !known.contains(asset.localIdentifier) && !asset.mediaSubtypes.contains(.photoScreenshot) {
            let quick = Self.describe(asset)
            guard signature.mayMatch(quick), let data = await AlbumPhotoSource.data(of: asset) else { continue }
            var full = GlassesSignature(data: data, width: asset.pixelWidth, height: asset.pixelHeight, filename: "")
            full.prefix = quick.prefix
            guard signature.matches(full) else { continue }
            out.append(IncomingPhoto(key: asset.localIdentifier, takenAt: asset.creationDate ?? .now, data: data))
            if out.count == 12 { break }
        }
        return out.reversed()
    }
}

/// Reads the new photos of the glasses, recognises them and writes them in the diary. Run by the app when it opens and,
/// with an automation in Comandi Rapidi, also when the glasses' app is closed: Tempra does not come to the front.
/// No dialog: Siri would read it aloud. What was added arrives as a silent notification.
struct ReadGlassesPhotosIntent: AppIntent {
    static var title: LocalizedStringResource = "Leggi le foto degli occhiali"
    static var description = IntentDescription("Prende le foto nuove fatte con gli occhiali, riconosce i piatti e li aggiunge al diario.")
    static var openAppWhenRun = false

    @MainActor
    func perform() async throws -> some IntentResult {
        let inbox = MealInbox.shared
        await inbox.refresh()
        let added = inbox.saveReady(context: AppData.container.mainContext)
        guard !added.isEmpty else {
            let waiting = inbox.pending.count
            if waiting > 0 { await GlassesLink.shared.tell("Ho trovato \(waiting) foto da controllare in Tempra.") }
            return .result()
        }
        let text = added.map { "\($0.dish), \($0.kcal.it()) kcal" }.joined(separator: ". ")
        await GlassesLink.shared.tell("Aggiunto al diario: \(text)")
        return .result()
    }
}

/// Profilo → Occhiali smart: three steps, each with its own tick.
struct GlassesView: View {
    @ObservedObject private var inbox = MealInbox.shared
    @AppStorage("glasses.automatic") private var automatic = true
    @State private var signature = GlassesSignature.saved
    @State private var access = PHPhotoLibrary.authorizationStatus(for: .readWrite)
    @State private var sample: [PhotosPickerItem] = []
    @State private var problem: String?
    @State private var checking = false
    @State private var showAlbum = false
    @State private var album = MealInbox.album ?? ""
    @State private var albums: [AlbumPhotoSource.Album] = []
    private static let store = URL(string: "https://apps.apple.com/app/id6757377517")!

    var body: some View {
        Form {
            Section {
                step(1, "Scatta con gli occhiali", "Collegali all'app DPVR e trasferisci una foto sull'iPhone. Se l'app lo chiede, falla salvare in Foto.", done: signature != nil)
                Link("Apri l'app DPVR sull'App Store", destination: Self.store).font(.subheadline.weight(.semibold))
            }
            Section {
                step(2, "Fai leggere le foto a Tempra", access == .limited ? "Hai dato accesso solo ad alcune foto: quelle nuove non le vedo. Scegli \"Accesso completo\"." : "Serve l'accesso completo, altrimenti non vedo quelle nuove. Guardo solo quelle degli occhiali.",
                     done: access == .authorized)
                if access != .authorized {
                    Button(access == .notDetermined ? "Consenti" : "Apri le Impostazioni") { allow() }.glassProminentButton().controlSize(.small)
                }
            }
            Section {
                step(3, "Mostrami una foto degli occhiali", signature.map { "Riconosciuti: \($0.title)" } ?? "Ne basta una: imparo a distinguerle dalle altre.", done: signature != nil)
                PhotosPicker(selection: $sample, maxSelectionCount: 1, matching: .images, photoLibrary: .shared()) {
                    Label(signature == nil ? "Scegli la foto" : "Scegline un'altra", systemImage: "photo.on.rectangle.angled")
                }
                .disabled(access != .authorized)
                .accessibilityIdentifier("glasses-sample")
                if let problem { Text(problem).font(.footnote).foregroundStyle(Theme.bronze) }
            }
            if signature != nil || !album.isEmpty {
                Section {
                    Toggle("Aggiungi i piatti al diario da solo", isOn: $automatic)
                    Button { check() } label: { if checking { ProgressView() } else { Label("Controlla adesso", systemImage: "arrow.clockwise") } }.disabled(checking)
                    NavigationLink { MealInboxView(inbox: inbox) } label: { LabeledContent("Foto da controllare", value: "\(inbox.pending.count)") }
                } footer: {
                    Text("Tempra controlla ogni volta che la apri: scarta le foto senza cibo, riconosce i piatti e li mette nel pasto giusto in base all'ora. In Oggi vedi cosa ha aggiunto e puoi annullare.")
                }
                Section {
                    Text("1. Comandi Rapidi → Automazione → + → App → scegli DPVR → \"Viene chiusa\" → Esegui immediatamente.").font(.subheadline)
                    Text("2. Aggiungi l'azione di Tempra \"Leggi le foto degli occhiali\".").font(.subheadline)
                    Button("Apri Comandi Rapidi") { UIApplication.shared.open(URL(string: "shortcuts://")!) }
                } header: { Text("Senza nemmeno aprire Tempra") } footer: {
                    Text("Così, quando chiudi l'app degli occhiali dopo il trasferimento, il piatto finisce nel diario da solo.")
                }
            }
            GlassesLinkSection()
            Section {
                DisclosureGroup("Usa un album invece del riconoscimento", isExpanded: $showAlbum) {
                    Picker("Album", selection: $album) {
                        Text("Nessuno").tag("")
                        ForEach(albums) { Text("\($0.title) (\($0.count))").tag($0.id) }
                    }
                    .onChange(of: album) { _, id in MealInbox.album = id.isEmpty ? nil : id; if !id.isEmpty { check() } }
                }
                if signature != nil {
                    Button("Scollega gli occhiali", role: .destructive) { GlassesSignature.saved = nil; signature = nil; MealInbox.album = nil; album = "" }
                }
            }
        }
        .navigationTitle("Occhiali smart")
        .onAppear { access = PHPhotoLibrary.authorizationStatus(for: .readWrite) }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
            access = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        }
        .onChange(of: showAlbum) { _, open in if open, access == .authorized { albums = AlbumPhotoSource.albums() } }
        .onChange(of: sample) { _, items in if let item = items.first { sample = []; Task { await learn(item) } } }
    }

    private func step(_ n: Int, _ title: String, _ text: String, done: Bool) -> some View {
        HStack(alignment: .top, spacing: 14) {
            BlockBadge(label: "\(n)", size: 34, done: done)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.headline)
                Text(text).font(.subheadline).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }

    private func allow() {
        if access == .notDetermined {
            Task { _ = await AlbumPhotoSource.allowed(); access = PHPhotoLibrary.authorizationStatus(for: .readWrite) }
        } else if let url = URL(string: UIApplication.openSettingsURLString) {
            UIApplication.shared.open(url)
        }
    }

    private func learn(_ item: PhotosPickerItem) async {
        problem = nil
        guard let id = item.itemIdentifier, let asset = PHAsset.fetchAssets(withLocalIdentifiers: [id], options: nil).firstObject,
              let data = await AlbumPhotoSource.data(of: asset) else {
            problem = "Non riesco a leggere questa foto. Provane un'altra."
            return
        }
        var found = GlassesSignature(data: data, width: asset.pixelWidth, height: asset.pixelHeight, filename: "")
        found.prefix = GlassesPhotoSource.describe(asset).prefix
        guard !found.fromPhone else {
            problem = "Questa l'hai scattata con l'iPhone. Scegline una fatta con gli occhiali."
            return
        }
        DebugLog.shared.add("info", "occhiali", "Imparati: \(found.title), nome \"\(found.prefix)\"")
        GlassesSignature.saved = found
        MealInbox.connected()
        signature = found
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        check()
    }

    private func check() {
        checking = true
        Task {
            await inbox.refresh()
            inbox.saveReady(context: AppData.container.mainContext)
            checking = false
        }
    }
}
