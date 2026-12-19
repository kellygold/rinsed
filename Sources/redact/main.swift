import Foundation
import PDFKit
import RedactKit
import RedactModels
import RedactAssist
import ModelFetch
import BinaryPatch

func runAsk(_ assistant: Assistant, _ requests: [String], _ found: [Finding], _ contents: [PageContent], json wantJSON: Bool) async {
        do {
            var findings = found
            var history: [Assistant.Turn] = [], turns: [[String: Any]] = []
            for request in requests {
                let t = Date()
                let c = try await assistant.adjust(request: request, pages: Outline.pages(contents: contents, findings: findings), history: history)
                let secs = Date().timeIntervalSince(t)
                let rows = findings.enumerated().map { ["n": $0.offset + 1, "kind": $0.element.kind, "text": $0.element.text, "line": $0.element.context, "hidden": $0.element.enabled] as [String: Any] }
                turns.append(["request": request, "seconds": secs, "show": c.show, "hide": c.hide, "items": rows])
                if !wantJSON {
                    print("\"\(request)\": \(findings.count) findings, \(String(format: "%.1f", secs))s  show \(c.show.count)  hide \(c.hide.count)")
                    for n in c.show + c.hide { print("  #\(n) [\(findings[n - 1].kind)] \(findings[n - 1].text.prefix(24))  | \(findings[n - 1].context.prefix(60))") }
                }
                for n in c.show { findings[n - 1].enabled = false }
                for n in c.hide { findings[n - 1].enabled = true }
                history.append(.init(request: request, shown: c.show, hidden: c.hide))
            }
            if wantJSON {
                let out: [String: Any] = turns.count == 1 ? turns[0] : ["turns": turns]
                let data = try JSONSerialization.data(withJSONObject: out)
                print(String(decoding: data, as: UTF8.self))
            }
        } catch { print("error: \(error)") }
}


// redact <in.pdf> <out.pdf> --profile profile.json [--no-ocr]
// redact batch <manifest.json> [--no-ocr]     manifest: [{"in","out","profile","report"?}]
struct Job: Decodable { let `in`: String; let out: String; let profile: String; let report: String? }

/// No path means "no saved details". A path that cannot be read is an error, never a silent empty profile.
func loadProfile(_ path: String) -> Profile {
    if path.isEmpty { return Profile() }
    let known: Set<String> = ["items", "never", "disabledPatterns", "visibleKinds"]
    guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)),
          let keys = ((try? JSONSerialization.jsonObject(with: data)) as? [String: Any])?.keys,
          let p = try? JSONDecoder().decode(Profile.self, from: data) else {
        fputs("cannot read the details file \(path); nothing was done\n", stderr); exit(1)
    }
    // A misspelt key ("itmes") would otherwise decode as a file with no details in it, and the run would look fine.
    if let odd = keys.first(where: { !known.contains($0) }) { fputs("the details file \(path) has an unknown entry \"\(odd)\"; nothing was done\n", stderr); exit(1) }
    return p
}

/// The number of boxes, or nil if the job failed (nothing is written for a failed job).
/// The same file named twice (as an input and an output, as two outputs, as an output and a report) would have one
/// result overwrite another, possibly a redacted PDF with a report that lists what was hidden. Refused up front.
func collisions(in jobs: [Job], manifest: String? = nil, model: String? = nil) -> String? {
    // A file that exists is known by what it is on disk, not by its name, so a second name for the same file (a link)
    // is still the same file. A file that does not exist yet is known by its full path.
    func key(_ p: String) -> String {
        let path = URL(fileURLWithPath: p).standardizedFileURL.resolvingSymlinksInPath().path
        var st = stat()
        return stat(path, &st) == 0 ? "file \(st.st_dev) \(st.st_ino)" : path.lowercased()
    }
    var written = Set<String>()
    // the list of jobs is an input too: a report written over it would replace it with text from the documents
    let inputs = Set(jobs.map { key($0.in) } + jobs.compactMap { $0.profile.isEmpty ? nil : key($0.profile) } + (manifest.map { [key($0)] } ?? [])
        // ...and so are the model's own files
        + (model.map { folder in ((try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []).map { key(folder + "/" + $0) } } ?? []))
    for j in jobs {
        for path in [j.out] + (j.report.map { [$0] } ?? []) {
            let k = key(path)
            if inputs.contains(k) { return "\(path) is also an input" }
            if !written.insert(k).inserted { return "\(path) would be written twice" }
        }
    }
    return nil
}

final class Box: @unchecked Sendable { var value: [Finding]? }

func run(_ job: Job, engine: Engine) -> Int? {
    guard let doc = PDFDocument(url: URL(fileURLWithPath: job.in)) else { fputs("cannot open \(job.in)\n", stderr); return nil }
    // RINSED_AHEAD=1 reads the way the app does (the next page's text is recognised while this one is searched), for timing.
    var read: [Finding]?
    if ProcessInfo.processInfo.environment["RINSED_AHEAD"] != nil {
        let done = DispatchSemaphore(value: 0), box = Box()
        Task.detached { box.value = await engine.analyzeAhead(doc, profile: loadProfile(job.profile)); done.signal() }
        done.wait(); read = box.value
    } else { read = engine.analyze(doc, profile: loadProfile(job.profile)) }
    guard let findings = read else { fputs("a page could not be read: \(job.in)\n", stderr); return nil }
    do { try engine.export(doc, findings: findings, to: URL(fileURLWithPath: job.out)) } catch { fputs("export failed \(job.in): \(error.localizedDescription)\n", stderr); return nil }
    if let rp = job.report {
        let rows = findings.map { ["page": $0.page, "kind": $0.kind, "detector": $0.detector, "text": $0.text, "context": $0.context,
                                   "rect": [$0.rect.minX, $0.rect.minY, $0.rect.width, $0.rect.height],
                                   "boxes": $0.boxes.map { [$0.minX, $0.minY, $0.width, $0.height] }] as [String: Any] }
        do { try JSONSerialization.data(withJSONObject: ["findings": rows], options: [.sortedKeys]).write(to: URL(fileURLWithPath: rp)) }
        catch { fputs("could not write the report \(rp): \(error.localizedDescription)\n", stderr); return nil }
    }
    return findings.count
}

var args = Array(CommandLine.arguments.dropFirst())
var engine = Engine()
if let i = args.firstIndex(of: "--no-ocr") { engine.useOCR = false; args.remove(at: i) }
let wantJSON = args.contains("--json"); args.removeAll { $0 == "--json" }
let wantOutline = args.contains("--outline"); args.removeAll { $0 == "--outline" }
// --model <folder> [--labels full|all|names] [--threshold 0.5]     add the on-device model as a third detector
var model: Gliner2Detector?
func option(_ name: String) -> String? {
    guard let i = args.firstIndex(of: name) else { return nil }
    // An option given without its value is a mistake, not "run without it": the run would be missing protection it was asked for.
    guard i + 1 < args.count, !args[i + 1].hasPrefix("--") else { fputs("\(name) needs a value; nothing was done\n", stderr); exit(2) }
    let v = args[i + 1]; args.removeSubrange(i...i + 1); return v
}
// A value that is not understood stops the run. Guessing would mean running with less protection than was asked for.
let labelSet = option("--labels") ?? "names"
guard ["full", "all", "names"].contains(labelSet) else { fputs("--labels must be full, all or names; nothing was done\n", stderr); exit(2) }
let thresholdText = option("--threshold") ?? "0.5"
guard let threshold = Float(thresholdText), threshold > 0, threshold <= 1 else { fputs("--threshold must be a number above 0 and at most 1; nothing was done\n", stderr); exit(2) }
let modelFolder = option("--model")
if let folder = modelFolder {
    model = try Gliner2Detector(folder: URL(fileURLWithPath: folder),
                                labels: labelSet == "full" ? Gliner2Detector.full : labelSet == "all" ? Gliner2Detector.everything : Gliner2Detector.nameAndAddress,
                                threshold: threshold)
    engine.pageDetectors = [model!]
}
if args.first == "model-selftest", args.count >= 2, let model {
    for line in try model.selfTest(vectors: URL(fileURLWithPath: args[1])) { print(line) }
    exit(0)
}
if args.first == "fetch-assistant", args.count >= 2 {  // redact fetch-assistant <dest folder>   download + verify the optional prompt model
    let fetcher = ModelFetcher(.qwen3_4B) { p in FileHandle.standardError.write(Data(String(format: "\r%5.1f%%", p * 100).utf8)) }
    let done = DispatchSemaphore(value: 0)
    Task {
        do { let t = Date(); try await fetcher.download(to: URL(fileURLWithPath: args[1])); print("\ndownloaded and verified in \(Int(Date().timeIntervalSince(t)))s") }
        catch { print("\nfailed: \(error.localizedDescription)") }
        done.signal()
    }
    done.wait()
} else if args.first == "shader-patch", args.count >= 4 {  // redact shader-patch <old file> <new file> <patch out>   build step: the new file as its difference from the old
    do {
        let old = try Data(contentsOf: URL(fileURLWithPath: args[1]), options: .mappedIfSafe), new = try Data(contentsOf: URL(fileURLWithPath: args[2]), options: .mappedIfSafe)
        let patch = try BinaryPatch.make(from: old, to: new)
        try patch.write(to: URL(fileURLWithPath: args[3]), options: .atomic)
        print("patch: \(patch.count) bytes for a file of \(new.count) (checked: applying it gives the file back exactly)")
    } catch { fputs("shader-patch failed: \(error)\n", stderr); exit(1) }
} else if args.first == "ask", args.count >= 5 {  // redact ask <pdf> <profile.json> <assistant folder> "<request>" ["<follow-up>" …] [--json] [--outline]
    guard let doc = PDFDocument(url: URL(fileURLWithPath: args[1])) else { exit(1) }
    let compiled = CompiledProfile(loadProfile(args[2]))
    var contents: [PageContent] = [], findings: [Finding] = []
    for i in 0..<doc.pageCount {
        guard let page = doc.page(at: i) else { continue }
        let c = engine.read(page, index: i); contents.append(c); findings += (try? engine.detect(c, profile: compiled)) ?? []
    }
    findings = engine.repeats(in: contents, of: findings, profile: compiled)
    if wantOutline { for p in Outline.pages(contents: contents, findings: findings) { print("--- page \(p.number)\n\(p.text)") }; exit(0) }
    let assistant = Assistant(folder: URL(fileURLWithPath: args[3]))
    let requests = Array(args[4...])
    let done = DispatchSemaphore(value: 0)
    let found = findings, pageContents = contents
    Task {
        await runAsk(assistant, requests, found, pageContents, json: wantJSON)
        done.signal()
    }
    done.wait()
} else if args.first == "keychain-selftest" {  // seals a dummy profile under a test name; --read also opens it (asks for Touch ID)
    let store = ProfileStore(service: "app.rinsed.selftest")
    store.delete()
    let p = Profile(items: [PresetItem(kind: .custom, value: "dummy-value-123"), PresetItem(kind: .name, value: "Second Entry")])
    print("save", store.save(p), "| exists", store.exists)
    if args.contains("--read") {
        switch store.load(reason: "test reading sealed details") {
        case .details(let back): print("read back", back.items.map(\.value) == p.items.map(\.value))
        case .empty: print("read: empty")
        case .refused: print("read: refused")
        case .unavailable: print("read: unavailable")
        }
        print("delete", store.delete(), "| gone", !store.exists)
    }
} else if args.first == "verify", args.count >= 3 {  // re-read a file's pixels and count preset values still visible
    let check = engine.verify(URL(fileURLWithPath: args[1]), profile: loadProfile(args[2]))
    guard check.checked else { fputs("the file could not be read back, so nothing can be said about it\n", stderr); exit(1) }
    print(check.visible.count, "of your details or number patterns visible")
    if args.contains("--list") { for f in check.visible { print("  page \(f.page + 1) \(f.kind) [\(f.detector)] \(f.text)  at \(Int(f.rect.minX)),\(Int(f.rect.minY)) \(Int(f.rect.width))x\(Int(f.rect.height))") } }
} else if args.first == "geometry-check", args.count >= 2 {
    // For every page: do the positions the file gives for its text agree with where the same words are actually drawn?
    // Compares text-layer and form-field words against the OCR reading of the rendered page. Prints distances in points.
    guard let doc = PDFDocument(url: URL(fileURLWithPath: args[1])) else { fputs("cannot open\n", stderr); exit(1) }
    var worst = 0.0
    for i in 0..<doc.pageCount {
        guard let page = doc.page(at: i) else { continue }
        let c = engine.read(page, index: i)
        let ocr = c.words[.ocr] ?? []
        var counts: [String: Int] = [:]
        for w in ocr { counts[w.text, default: 0] += 1 }
        var d: [Double] = []
        let fromFile = (c.words[.textLayer] ?? []) + (c.words[.formFields] ?? [])
        var fileCounts: [String: Int] = [:]
        for w in fromFile { fileCounts[w.text, default: 0] += 1 }
        for w in fromFile where w.text.count >= 5 && counts[w.text] == 1 && fileCounts[w.text] == 1 && !w.atomic {
            let o = ocr.first { $0.text == w.text }!
            d.append(Double(hypot(o.rect.midX - w.rect.midX, o.rect.midY - w.rect.midY)))
        }
        d.sort()
        let fields = (c.words[.formFields] ?? []).filter { f in ocr.contains { f.rect.insetBy(dx: -2, dy: -2).contains(CGPoint(x: $0.rect.midX, y: $0.rect.midY)) } }.count
        print("page \(i + 1): size \(Int(c.size.width))x\(Int(c.size.height)) rotation \(page.rotation) | \(d.count) words matched | median \(d.isEmpty ? -1 : (d[d.count / 2] * 10).rounded() / 10) pt, worst \((d.last ?? -1).rounded()) pt | form fields with drawn text inside: \(fields)/\(c.words[.formFields]?.count ?? 0)")
        worst = max(worst, d.isEmpty ? 0 : d[d.count * 9 / 10])
    }
    exit(worst > 6 ? 1 : 0)
} else if args.first == "dump", args.count >= 3 {  // debug: print the OCR reading of one page, row by row
    guard let doc = PDFDocument(url: URL(fileURLWithPath: args[1])), let n = Int(args[2]), let page = doc.page(at: n) else { fputs("no such file or page\n", stderr); exit(1) }
    let c = engine.read(page, index: 0)
    for row in c.rows(.ocr) { print(Int(row[0].rect.midY), row.map(\.text).joined(separator: " ⎵ ")) }
} else if args.first == "batch", args.count >= 2 {
    let jobs = try JSONDecoder().decode([Job].self, from: Data(contentsOf: URL(fileURLWithPath: args[1])))
    if let clash = collisions(in: jobs, manifest: args[1], model: modelFolder) { fputs("\(clash); nothing was done\n", stderr); exit(2) }
    let lock = NSLock()
    var total = 0, failed = 0
    let e = engine
    DispatchQueue.concurrentPerform(iterations: jobs.count) { i in
        let n = run(jobs[i], engine: e)
        lock.lock(); if let n { total += n } else { failed += 1 }; lock.unlock()
    }
    print("\(jobs.count - failed) documents, \(total) boxes" + (failed > 0 ? ", \(failed) FAILED" : ""))
    if failed > 0 { exit(1) }
} else if args.count >= 2 {
    var p = ""
    if let i = args.firstIndex(of: "--profile") {
        guard i + 1 < args.count, !args[i + 1].isEmpty else { fputs("--profile needs a file; nothing was done\n", stderr); exit(2) }
        p = args[i + 1]
    }
    let job = Job(in: args[0], out: args[1], profile: p, report: nil)
    if let clash = collisions(in: [job], model: modelFolder) { fputs("\(clash); nothing was done\n", stderr); exit(2) }
    guard let n = run(job, engine: engine) else { exit(1) }
    print(n, "boxes")
} else {
    fputs("usage: redact <in.pdf> <out.pdf> --profile profile.json [--no-ocr]\n       redact batch manifest.json [--no-ocr]\n", stderr)
    exit(2)
}
