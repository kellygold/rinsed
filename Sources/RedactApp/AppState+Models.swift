// The two optional models: finding, downloading, adding from a folder and removing them.

import AppKit
import LocalAuthentication
import PDFKit
import RedactKit
import RedactModels
import RedactAssist
import ModelFetch
import SwiftUI

@MainActor
extension AppState {
    static func isModelFolder(_ url: URL) -> Bool {
        let fm = FileManager.default
        guard fm.fileExists(atPath: url.appendingPathComponent("tokenizer.json").path) else { return false }
        return ((try? fm.contentsOfDirectory(atPath: url.path)) ?? []).contains { $0.hasSuffix(".onnx") }
    }

    func loadModel() {
        guard !simulateNoModel, level != .basic else { model = .missing; return }
        let candidates = [Hooks.string("modelDir").map { URL(fileURLWithPath: $0) },
                          installedModelURL,
                          Bundle.main.resourceURL?.appendingPathComponent(Self.modelFolderName)]
        guard let folder = candidates.compactMap({ $0 }).first(where: Self.isModelFolder) else { model = .missing; return }
        model = .loading
        Task.detached(priority: .userInitiated) {
            let detector = try? Gliner2Detector(folder: folder, labels: Gliner2Detector.full)
            await MainActor.run {
                guard let detector else { self.model = .missing; self.modelNote = "The model files couldn't be loaded."; return }
                guard self.level != .basic else { self.model = .missing; return }   // switched to Basic while it loaded
                self.engine.pageDetectors = [detector]
                self.model = .ready
                self.modelNote = nil
                self.analyzeAll()  // anything opened while it was loading gets a second, fuller pass
            }
        }
    }

    /// The detection model's memory is given back after five minutes with nothing being read. Reading a page
    /// loads it again.
    func scheduleModelUnload(idle: Bool) {
        modelUnloadTask?.cancel(); modelUnloadTask = nil
        guard idle else { return }
        let detectors = engine.pageDetectors.compactMap { $0 as? Gliner2Detector }
        guard detectors.contains(where: \.isLoaded) else { return }
        modelUnloadTask = Task {
            try? await Task.sleep(for: .seconds(Self.modelIdleSeconds))
            guard !Task.isCancelled else { return }
            detectors.forEach { $0.unload() }
            malloc_zone_pressure_relief(nil, 0)
        }
    }
    static let modelIdleSeconds: Double = ProcessInfo.processInfo.environment["RINSED_MODEL_IDLE"].flatMap(Double.init) ?? 300

    /// The assistant's 2–3 GB of memory is given back after five idle minutes; the next request reloads it in under a second.
    func scheduleAssistantUnload() {
        unloadTask?.cancel()
        unloadTask = Task { [assistant] in
            try? await Task.sleep(for: .seconds(300))
            if !Task.isCancelled { await assistant?.unload() }
        }
    }

    func findAssistant() {
        assistant = nil; assistantInstalled = false; assistantSource = .none
        let d = UserDefaults.standard
        guard !Hooks.bool("noAssistant") else { return }
        let candidates: [(URL?, AssistantSource)] = [
            (Hooks.string("assistantDir").map { URL(fileURLWithPath: $0) }, .launchOption),
            (installedAssistantURL, .downloaded),
            (d.string(forKey: "assistantFolder").map { URL(fileURLWithPath: $0) }, .chosen),
            (Bundle.main.resourceURL?.appendingPathComponent("assistant"), .bundled)]
        guard let found = candidates.first(where: { $0.0.map(Assistant.isModelFolder) ?? false }), let folder = found.0 else { return }
        assistant = Assistant(folder: folder)   // weights are read on first use, not at launch
        assistantInstalled = true; assistantSource = found.1
    }

    /// Use an assistant model that is already on this Mac. Its files are compared with the checksums of the model
    /// Rinsed was tested with, and the result is said plainly. The direct download uses the folder where it is and
    /// only reads it; the App Store build may only read a folder while it is being chosen, so it keeps its own copy.
    func chooseAssistantFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true; panel.canChooseFiles = false
        panel.message = "Choose a folder that holds an MLX model (config.json, model.safetensors, tokenizer.json)"
        panel.prompt = "Use this model"
        guard panel.runModal() == .OK, let src = panel.url else { return }
        guard Assistant.isModelFolder(src) else { assistantNote = "That folder isn't an MLX model (config.json, model.safetensors, tokenizer.json)."; return }
        let dest = installedAssistantURL, copy = !Self.canDownload
        assistantNote = "Checking the files…"; assistantChecking = true
        Task.detached(priority: .userInitiated) {
            let tested = ModelManifest.qwen3_4B.matches(src)
            let other = "This is not the model Rinsed was tested with, so requests may be understood less well."
            var note: String? = tested ? nil : other
            if copy {
                do {
                    let names = tested ? ModelManifest.qwen3_4B.files.map(\.path)
                        : try FileManager.default.contentsOfDirectory(atPath: src.path).filter { !$0.hasPrefix(".") }
                    try Self.install(names, from: src, to: dest)
                } catch { note = "Couldn't copy the model: \(error.localizedDescription)" }
            }
            let result = note
            await MainActor.run {
                if !copy { UserDefaults.standard.set(src.path, forKey: "assistantFolder") }
                self.assistantChecking = false; self.assistantNote = result
                self.findAssistant()
            }
        }
    }

    /// Copies the named files into a folder of this app's own, then swaps it into place in one step. Only ever
    /// replaces a folder this app made: one that is missing, empty, or carries the app's marker file.
    nonisolated static func install(_ names: [String], from src: URL, to dest: URL) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard ModelFetcher.mayReplace(dest) else { throw ModelFetchError.destinationInUse(dest.path) }
        let tmp = dest.deletingLastPathComponent().appendingPathComponent(".\(dest.lastPathComponent).\(UUID().uuidString).copying")
        try fm.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tmp) }
        // copy the real files (a picked folder may hold links)
        for name in names {
            let from = src.appendingPathComponent(name).resolvingSymlinksInPath()
            var isFolder: ObjCBool = false
            guard fm.fileExists(atPath: from.path, isDirectory: &isFolder), !isFolder.boolValue else { continue }
            try fm.copyItem(at: from, to: tmp.appendingPathComponent(name))
        }
        try Data().write(to: tmp.appendingPathComponent(ModelFetcher.marker))
        // the copy already there is kept until the new one is in place; checked again, since copying takes a while
        guard ModelFetcher.mayReplace(dest) else { throw ModelFetchError.destinationInUse(dest.path) }
        if fm.fileExists(atPath: dest.path) { _ = try fm.replaceItemAt(dest, withItemAt: tmp) } else { try fm.moveItem(at: tmp, to: dest) }
    }

    /// The only thing in the app that uses the internet, and only when this is pressed.
    func downloadAssistant() {
        guard assistantDownload == nil else { return }
        assistantDownload = 0; assistantNote = nil
        let dest = installedAssistantURL
        let f = ModelFetcher(.qwen3_4B) { p in Task { @MainActor in if self.assistantDownload != nil { self.assistantDownload = p } } }
        fetcher = f
        Task {
            do {
                try await f.download(to: dest)
                assistantNote = nil
            } catch {
                assistantNote = error.localizedDescription
            }
            assistantDownload = nil; fetcher = nil
            findAssistant()
        }
    }

    func cancelAssistantDownload() { fetcher?.cancel() }

    /// Deletes the copy this app downloaded, or forgets a folder you pointed it at (that folder is never touched).
    func removeAssistant() {
        let old = assistant
        Task { await old?.unload() }
        assistantNote = nil
        if assistantSource == .chosen { UserDefaults.standard.removeObject(forKey: "assistantFolder") }
        else if assistantSource == .downloaded {
            guard Self.installedByThisApp(installedAssistantURL) else {
                assistantNote = "Rinsed did not put that folder there, so it left it alone. Remove it in Finder if you want it gone."; return
            }
            try? FileManager.default.removeItem(at: installedAssistantURL)
        }
        findAssistant()
    }

    /// True only for a folder that carries the marker file this app writes when it installs a model.
    static func installedByThisApp(_ folder: URL) -> Bool {
        ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).contains(ModelFetcher.marker)
    }

    /// Downloads the detection model. Like the assistant download, it runs only when pressed and checks every file.
    func downloadModel() {
        guard modelDownload == nil, modelCanDownload else { return }
        modelDownload = 0; modelNote = nil
        let dest = installedModelURL
        let f = ModelFetcher(.gliner2PII) { p in Task { @MainActor in if self.modelDownload != nil { self.modelDownload = p } } }
        modelFetcher = f
        Task {
            do { try await f.download(to: dest); modelNote = nil } catch { modelNote = error.localizedDescription }
            modelDownload = nil; modelFetcher = nil
            loadModel()
        }
    }

    func cancelModelDownload() { modelFetcher?.cancel() }

    /// Install the detection model from a folder the user picks (a download, a USB stick, a copy from another Mac).
    /// The files must be the ones this version was built for: each is checked against its checksum before it is used.
    func addModelFromFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true; panel.canChooseFiles = false
        panel.message = "Choose the folder that contains \(ModelManifest.gliner2PII.files.map(\.path).joined(separator: " and "))"
        panel.prompt = "Add model"
        guard panel.runModal() == .OK, let src = panel.url else { return }
        guard Self.isModelFolder(src) else { modelNote = "That folder doesn't contain the model (.onnx) and tokenizer.json."; return }
        let dest = installedModelURL
        model = .loading; modelNote = "Checking and copying \(Self.modelSizeText)…"
        Task.detached(priority: .userInitiated) {
            do {
                guard ModelManifest.gliner2PII.matches(src) else { throw ModelFetchError.wrongChecksum("The model in that folder") }
                try Self.install(ModelManifest.gliner2PII.files.map(\.path), from: src, to: dest)
                await MainActor.run { self.modelNote = nil; self.loadModel() }
            } catch let e as ModelFetchError {
                await MainActor.run { self.model = .missing; self.modelNote = e.folderDescription }
            } catch {
                await MainActor.run { self.model = .missing; self.modelNote = "Couldn't copy the model: \(error.localizedDescription)" }
            }
        }
    }

    /// Frees the disk space. Only ever removes the copy this app installed.
    func removeModel() {
        guard modelIsRemovable else { return }
        // remove only what this app installed, which it knows by its marker file
        guard Self.installedByThisApp(installedModelURL) else {
            modelNote = "Rinsed did not put that folder there, so it left it alone. Remove it in Finder if you want it gone."; return
        }
        engine.pageDetectors = []
        try? FileManager.default.removeItem(at: installedModelURL)
        model = .missing
        loadModel()      // falls back to another copy if one exists
        analyzeAll()
    }
}
