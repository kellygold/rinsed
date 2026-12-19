// Everything the window shows: open documents, saved details, settings and the state of the two models.
// The work is in the extensions: AppState+Details, +Models, +Assistant and +Export.

import AppKit
import LocalAuthentication
import PDFKit
import RedactKit
import RedactModels
import RedactAssist
import ModelFetch
import SwiftUI

@MainActor
final class AppState: ObservableObject {
    static let shared = AppState()

    @Published var docs: [Doc] = []
    @Published var selectedID: Doc.ID? { didSet { if selectedID != oldValue { chatOpen = false } } }
    @Published var profile = Profile()
    @Published var showPresets = false
    /// Peek at the untouched page: boxes become outlines. Never affects what is exported.
    @Published var showOriginal = false

    var engine = Engine()
    /// The details sheet is showing values. Needs Touch ID / password every time it opens.
    @Published var detailsUnlocked = false
    /// Your details have been read from the Keychain this launch and are being used for matching.
    /// Until Touch ID / password succeeds the app never reads them, and runs on patterns (and the model) alone.
    @Published var detailsInUse = false
    #if RINSED_APPSTORE
    // The App Store build is signed differently, so macOS treats it as another app: it keeps its own entry.
    let store = ProfileStore(service: "app.rinsed.details.appstore")
    #else
    let store = ProfileStore()
    #endif
    var demoItems: [PresetItem]?   // demo launched with a test profile: nothing is read from or saved to the Keychain
    var askedThisLaunch = false
    var ranLaunchAsk = false
    var autoExported = Set<Doc.ID>()
    /// True when the last attempt to save the details did not succeed, so the editor can say so.
    @Published var saveFailed = false
    /// Set when saved details exist but could not be read. Shown beside "My details".
    @Published var detailsProblem: String?

    /// Test hook:  -ask "<request>"  runs one prompt-bar request on the first document once it has been read.
    func launchAsk(_ d: Doc) {
        guard let q = Hooks.string("ask"), !ranLaunchAsk, model == .ready, detailsInUse, d.id == selectedID else { return }
        ranLaunchAsk = true
        ask(q)
    }

    enum ModelState: Equatable { case missing, loading, ready }
    /// The on-device model that finds names, addresses and IDs nobody listed. The app works without it.
    @Published var model: ModelState = .missing

    /// How much the app does. Each level adds one optional model on top of the one before.
    enum Level: Int, CaseIterable, Identifiable {
        case basic, standard, full
        var id: Int { rawValue }
        var title: String { ["Basic", "Standard", "Full"][rawValue] }
        var summary: String {
            ["Numbers by their shape, plus your own details. Nothing to install.",
             "Adds the AI model: names, addresses and account numbers it has never seen.",
             "Adds the prompt bar: type what to change in plain words."][rawValue]
        }
        var size: String { ["0 MB", "613 MB", "2.9 GB"][rawValue] }
    }
    @Published var level: Level = Level(rawValue: UserDefaults.standard.object(forKey: "level") as? Int ?? Level.full.rawValue) ?? .full {
        didSet {
            guard level != oldValue else { return }
            UserDefaults.standard.set(level.rawValue, forKey: "level")
            if level == .basic { engine.pageDetectors = []; model = .missing; analyzeAll() }
            else if oldValue == .basic { loadModel() }
            if level != .full { let a = assistant; Task { await a?.unload() } }
        }
    }
    var promptBarAvailable: Bool { level == .full && assistantInstalled }

    /// Welcome / set-up sheet: what is installed, what is optional, and how to add it.
    @Published var showSetup = false
    private(set) var needsSetup = false   // decided at launch, presented once the window exists
    @Published var modelNote: String?
    var simulateNoModel: Bool { Hooks.bool("noModel") }

    static let modelFolderName = "gliner2-pii"
    static let modelSizeText = "613 MB"
    var installedModelURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Rinsed/models/\(Self.modelFolderName)")
    }
    /// True when the model in use is the copy the app installed itself, so the app may remove it.
    var modelIsRemovable: Bool { model == .ready && FileManager.default.fileExists(atPath: installedModelURL.appendingPathComponent("tokenizer.json").path) }

    // MARK: prompt assistant (optional second model)

    static let assistantSizeText = "2.3 GB"
    @Published var assistantInstalled = false
    @Published var assistantNote: String?
    @Published var promptBusy = false
    /// One exchange in a document's chat: what was asked, what happened, and how to take it back.
    struct ChatTurn: Identifiable {
        let id = UUID()
        var request: String
        var reply: String?                       // nil while the model is working
        var previous: [Finding.ID: Bool] = [:]   // what each changed item was before, for Undo
        var marks: [Finding.ID: Int] = [:]       // each item's change count just after this exchange set it
        var undone = false
    }
    /// Every document has its own conversation. It lasts until the app closes.
    @Published var chats: [Doc.ID: [ChatTurn]] = [:]
    @Published var chatOpen = false
    /// What a typed request applies to in a document with several pages: the page in view, or all of them.
    @Published var chatWholeDocument = false
    @Published var chatProgress: String?
    var chat: [ChatTurn] { selectedID.flatMap { chats[$0] } ?? [] }
    var assistant: Assistant?
    var conversation: (doc: Doc.ID?, ids: [Finding.ID], turns: [Assistant.Turn]) = (nil, [], [])
    var unloadTask: Task<Void, Never>?
    var modelUnloadTask: Task<Void, Never>?
    var installedAssistantURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Rinsed/models/assistant")
    }
    @Published var assistantChecking = false
    enum AssistantSource { case none, launchOption, downloaded, chosen, bundled }
    @Published var assistantSource = AssistantSource.none
    var assistantIsRemovable: Bool { assistantSource == .downloaded || assistantSource == .chosen }

    /// 0…1 while the assistant model is downloading, nil otherwise.
    @Published var assistantDownload: Double?
    var fetcher: ModelFetcher?

    /// 0…1 while the detection model is downloading, nil otherwise.
    @Published var modelDownload: Double?
    var modelFetcher: ModelFetcher?
    #if RINSED_APPSTORE
    /// The App Store build has no permission to use the network, so it cannot download: models come from a folder.
    static let canDownload = false
    #else
    static let canDownload = true
    #endif
    /// Where the model files are listed for someone fetching them in a browser.
    static let modelsPage = URL(string: "https://rinsed.app/models/")!
    var modelCanDownload: Bool { Self.canDownload && ModelManifest.gliner2PII.isPublished }


    var selected: Doc? { docs.first { $0.id == selectedID } }

    init() {
        let defaults = UserDefaults.standard
        // Which kinds are hidden by default is not a secret and lives in ordinary preferences, so it works while locked.
        // First run: other people's names (payees, employers) are found but left visible; everything else is hidden.
        // The "never hide" list is real text from documents, so it is kept with the details, sealed, not here.
        profile.visibleKinds = defaults.stringArray(forKey: "visibleKinds") ?? ["otherName"]
        if let pp = Hooks.string("profile"),
           let p = try? JSONDecoder().decode(Profile.self, from: Data(contentsOf: URL(fileURLWithPath: pp))) {
            demoItems = p.items
        }
        loadModel()
        findAssistant()
        // First launch, or the model has gone missing: explain what is and isn't installed instead of failing quietly.
        needsSetup = !defaults.bool(forKey: "welcomed") || (model == .missing && level != .basic)
        if let paths = Hooks.string("doc") {
            let urls = paths.split(separator: ",").map { URL(fileURLWithPath: String($0)) }
            Task { self.add(urls) }
        }
    }
    /// When the saved copy this session loaded (or last wrote) was written; nil if nothing was saved then.
    var savedStamp: Date?
    var unlockRequest = 0

    func pickFiles() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.pdf]
        panel.allowsMultipleSelection = true
        if panel.runModal() == .OK { add(panel.urls) }
    }

    func add(_ urls: [URL]) {
        var firstNew: Doc.ID?
        for u in urls where u.pathExtension.lowercased() == "pdf" {
            if let existing = docs.first(where: { $0.url == u }) { firstNew = firstNew ?? existing.id; continue }
            guard let data = try? Data(contentsOf: u), let pdf = PDFDocument(data: data) else { continue }
            let d = Doc(url: u, data: data, doc: pdf)
            docs.append(d); firstNew = firstNew ?? d.id
            analyze(d)
        }
        if let firstNew { selectedID = firstNew }
        if firstNew != nil, !detailsInUse, !askedThisLaunch { useDetails() }  // one prompt per launch; declining is fine
    }

    func remove(_ d: Doc) {
        let i = docs.firstIndex { $0.id == d.id } ?? 0
        docs.removeAll { $0.id == d.id }
        if selectedID == d.id { selectedID = docs.isEmpty ? nil : docs[min(i, docs.count - 1)].id }
    }

    /// Reads every page three ways (text, form fields, OCR) and runs the detectors. All on this Mac.
    func analyze(_ d: Doc) {
        d.status = .reading(0); d.pagesDone = 0; d.problem = nil
        d.pass += 1
        let pass = d.pass
        refreshProgress()
        let engine = engine, profile = profile, box = d.box
        let needImages = d.pageSizes.isEmpty
        Task.detached(priority: .userInitiated) {
            let compiled = CompiledProfile(profile)
            var sizes: [CGSize] = [], found: [Finding] = []
            var contents: [PageContent] = []
            let n = box.doc.pageCount
            var unreadable: Int?
            let reader = Engine.ReadAhead(engine, box.doc)   // the next pages' text is recognised while this one is searched
            for i in 0..<n {
                // Every page must be drawn and read, in order. A page that cannot be is a reason to stop, not to skip:
                // skipping would put the next page's boxes on the wrong page.
                guard let p = box.doc.page(at: i) else { unreadable = i + 1; break }
                if needImages { sizes.append(Engine.Geometry(p).size) }
                guard let content = await reader.page(i), content.complete, let hits = try? engine.detect(content, profile: compiled) else { unreadable = i + 1; break }
                contents.append(content)
                found += hits
                // Reading a page uses big short-lived buffers (the page at text-recognition size, the model's working
                // memory). Hand the freed ones back to the system now, or a long document climbs to several gigabytes.
                malloc_zone_pressure_relief(nil, 0)
                let done = Double(i + 1) / Double(max(n, 1))
                // only the newest pass reports progress; an older one stops here instead of fighting over the bar
                let current = await MainActor.run { () -> Bool in
                    guard d.pass == pass else { return false }
                    d.status = .reading(done); d.pagesDone = i + 1; self.refreshProgress()
                    if Self.trace { FileHandle.standardError.write(Data("progress pass \(pass) page \(i + 1)\n".utf8)) }
                    return true
                }
                if !current { return }
            }
            if n == 0 || unreadable != nil {
                let why = n == 0 ? (box.doc.isLocked ? "This PDF is password-protected. Unlock it and save a copy first." : "This PDF has no pages.")
                                 : "Page \(unreadable!) could not be read, so this document cannot be redacted safely."
                await MainActor.run {
                    guard d.pass == pass else { return }
                    d.status = .failed; d.problem = why; self.refreshProgress()
                }
                return
            }
            found = engine.repeats(in: contents, of: found, profile: compiled)
            let thumb = needImages ? await d.images.thumbnail(0) : nil
            let result = (thumb, sizes, found, contents)
            await MainActor.run {
                guard d.pass == pass else { return }
                if needImages { d.thumb = result.0; d.pageSizes = result.1 }
                d.contents = result.3
                let visible = Set(self.profile.visibleKinds)
                // A re-scan (details unlocked, model finished loading) must keep everything already decided on this
                // document, including what was done while it ran. The same item keeps its id, so choices, chat history
                // and undo still point at it. A choice only carries over to an item made of exactly the same parts:
                // one that has gained a part (a surname found on the second reading) starts hidden again.
                d.findings = d.findings.rescanned(with: result.2, visibleKinds: visible)
                d.revision += 1
                d.status = .ready
                self.refreshProgress()
                self.launchAsk(d)
                // Test hook:  -exportTo <folder>  saves each document there once it has been read, through the same path as the Export button.
                if let dir = Hooks.string("exportTo"), self.model != .loading, self.autoExported.insert(d.id).inserted {
                    self.write(d, to: URL(fileURLWithPath: dir).appendingPathComponent(Self.redactedName(d)))
                }
            }
        }
    }

    func analyzeAll() { docs.forEach(analyze) }

    static let trace = ProcessInfo.processInfo.environment["RINSED_TRACE"] != nil   // counts only, never document text
    /// Overall progress while anything is still being read: "2 of 5 documents · page 31 of 80". nil when idle.
    @Published var progress: String?
    func refreshProgress() {
        let reading = docs.filter { if case .reading = $0.status { return true } else { return false } }
        scheduleModelUnload(idle: reading.isEmpty)
        guard !reading.isEmpty else { progress = nil; return }
        let pages = docs.reduce(0) { $0 + $1.pageCount }
        let readingIDs = Set(reading.map(\.id))
        let done = docs.reduce(0) { $0 + (readingIDs.contains($1.id) ? $1.pagesDone : $1.pageCount) }
        let docsPart = docs.count > 1 ? "\(docs.count - reading.count) of \(docs.count) documents · " : ""
        progress = "\(docsPart)page \(min(done + 1, pages)) of \(pages)"
    }

    /// The export under way to each destination path. The next one to the same path waits for it, and Export All
    /// does not hand the path to another document.
    var exportsInProgress: [String: (n: Int, task: Task<Void, Never>)] = [:]
    var exportsStarted = 0
}
