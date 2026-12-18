// Typed requests: asking the on-device assistant, applying its answer, and undo.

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
    /// The prompt bar: apply a plain-language request to what was already found in the open document.
    func ask(_ request: String) {
        let text = request.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let doc = selected, let assistant, level == .full, !text.isEmpty, !promptBusy else { return }
        let docID = doc.id
        var turn = ChatTurn(request: text)
        let turnID = turn.id
        chatOpen = true
        let findings = doc.findings
        guard !findings.isEmpty else { turn.reply = "Nothing has been found in this document yet."; chats[docID, default: []].append(turn); return }
        chats[docID, default: []].append(turn)
        func finish(_ reply: String, previous: [Finding.ID: Bool] = [:]) {
            guard let i = chats[docID]?.firstIndex(where: { $0.id == turnID }) else { return }
            chats[docID]?[i].reply = reply; chats[docID]?[i].previous = previous
            chats[docID]?[i].marks = doc.changes.filter { previous[$0.key] != nil }
        }
        let whole = chatWholeDocument || doc.pageCount == 1
        let pageNumber = doc.page + 1
        let pages = Outline.pages(contents: doc.contents, findings: findings).filter { whole || $0.number == pageNumber }
        guard !pages.isEmpty else { finish("Nothing was found on page \(pageNumber), so there is nothing to change here."); return }
        let scopeNote = doc.pageCount == 1 ? "" : whole ? " across all \(doc.pageCount) pages" : " on page \(pageNumber)"
        // the model's memory of the conversation lasts while this document's findings are unchanged
        // (item numbers in earlier turns only mean something while the list of items is exactly the same)
        let ids = findings.map(\.id)
        if conversation.doc != docID || conversation.ids != ids { conversation = (docID, ids, []) }
        let history = conversation.turns
        let asOfRequest = doc.changes   // anything changed by hand while the model thinks is newer than this request
        promptBusy = true
        Task {
            do {
                let change = try await assistant.adjust(request: text, pages: pages, history: history) { step, total in
                    Task { @MainActor in self.chatProgress = total > 1 ? "Rinsing… page \(step) of \(total) with findings" : nil }
                }
                chatProgress = nil
                conversation.turns.append(.init(request: text, shown: change.show, hidden: change.hide))
                scheduleAssistantUnload()
                // "…except SSNs": the model sometimes ignores the exception, so types named after one are held back in code.
                let kept = Assistant.exceptedKinds(in: text)
                let current = { (f: Finding) in doc.changes[f.id] == asOfRequest[f.id] }
                // (an item that is two kinds of thing at once is never uncovered by a typed request; that takes a click)
                let show = Set(change.show.map { findings[$0 - 1] }.filter { kept.isDisjoint(with: $0.kinds) && $0.kinds.count == 1 && current($0) }.map(\.id))
                let hide = Set(change.hide.map { findings[$0 - 1] }.filter { kept.isDisjoint(with: $0.kinds) && current($0) }.map(\.id))
                let changedShow = doc.findings.filter { show.contains($0.id) && $0.enabled }.map(\.id)
                let changedHide = doc.findings.filter { hide.contains($0.id) && !$0.enabled }.map(\.id)
                let touched = Set(changedShow + changedHide)
                let previous = Dictionary(uniqueKeysWithValues: doc.findings.filter { touched.contains($0.id) }.map { ($0.id, $0.enabled) })
                // Everything the request named is marked as decided now, including items already in that state, so undoing
                // an earlier request cannot flip them back.
                doc.set(Array(show), enabled: false); doc.set(Array(hide), enabled: true)
                let n = touched.count
                if n == 0 {
                    finish(show.isEmpty && hide.isEmpty ? "I couldn't match that to anything found\(scopeNote.isEmpty ? " in this document" : scopeNote)." : "Those were already set that way.")
                } else {
                    // say where and what kinds were touched, so an over-reach is visible at a glance
                    let counts = Dictionary(grouping: doc.findings.filter { touched.contains($0.id) }, by: \.kind).mapValues(\.count)
                    let parts = counts.sorted { $0.value > $1.value }.map { "\($0.value) \(Self.lowerTitle($0.key))" }
                    let verb = changedHide.isEmpty ? "Unredacted" : changedShow.isEmpty ? "Redacted" : "Changed"
                    // every section that was touched is named, not just the first
                    var seenPlaces = Set<String>()
                    let places = change.scope.map { String(($0.components(separatedBy: " / ").first ?? $0).prefix(40)) }.filter { seenPlaces.insert($0).inserted }
                    let place = places.isEmpty ? "" : " in " + places.prefix(3).map { "“\($0)”" }.joined(separator: ", ") + (places.count > 3 ? " and \(places.count - 3) more sections" : "")
                    finish("\(verb) \(n) \(n == 1 ? "item" : "items")\(scopeNote)\(place): " + parts.prefix(4).joined(separator: ", ") + (parts.count > 4 ? ", and \(parts.count - 4) more types" : "") + ".", previous: previous)
                }
            } catch {
                finish("The assistant couldn't run: \(error)")
                chatProgress = nil
            }
            promptBusy = false
        }
    }

    static func lowerTitle(_ kind: String) -> String {
        KindStyle.of(kind).title.lowercased().replacingOccurrences(of: "ssns", with: "SSNs").replacingOccurrences(of: " ids", with: " IDs")
            .replacingOccurrences(of: "pins", with: "PINs").replacingOccurrences(of: "ip ", with: "IP ")
    }

    /// Puts back what one exchange changed. Anything changed again since (by a later request or by hand) is left
    /// as it is now: undoing an old request never overrides a newer decision.
    func undo(_ turn: ChatTurn) {
        guard let docID = selectedID, let doc = selected, let i = chats[docID]?.firstIndex(where: { $0.id == turn.id }), !turn.undone else { return }
        let present = Set(doc.findings.map(\.id))
        // still exactly as this exchange left it: not set again by anything since, even back to the same state
        let untouched = turn.previous.filter { present.contains($0.key) && doc.changes[$0.key] == turn.marks[$0.key] }
        doc.set(untouched.filter { $0.value }.map(\.key), enabled: true)
        doc.set(untouched.filter { !$0.value }.map(\.key), enabled: false)
        chats[docID]?[i].undone = true
        if untouched.count < turn.previous.count {
            chats[docID]?[i].reply = (chats[docID]?[i].reply ?? "") + " (Undo put back \(untouched.count) of \(turn.previous.count): the rest had been changed again since.)"
        }
        conversation.turns.append(.init(request: "(the user undid: \"\(turn.request)\")", shown: [], hidden: []))
    }
}
