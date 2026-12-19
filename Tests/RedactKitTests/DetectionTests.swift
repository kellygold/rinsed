import XCTest
@testable import RedactKit

final class DetectionTests: XCTestCase {
    private func hits(_ r: Row, _ p: Profile) -> [RowHit] { PresetDetector().detect(row: r, profile: CompiledProfile(p)) }
    private func page(_ words: [Word], source: TextSource = .textLayer) -> PageContent {
        PageContent(index: 0, size: CGSize(width: 612, height: 792), words: [source: words])
    }

    func testFourDigitPINMatchesAsAWholeWordOnly() {
        let p = profile([(.pin, "4821")])
        XCTAssertEqual(hits(row([("PIN:", 10, 30), ("4821", 45, 30)]), p).map(\.kind), ["pin"])
        XCTAssertTrue(hits(row([("Account", 10, 50), ("9948210077", 65, 80)]), p).isEmpty, "a short value must not match inside a longer number")
    }

    func testNameOfVeryShortPartsIsStillFound() {
        XCTAssertFalse(hits(row([("Li", 10, 14), ("Wu", 28, 16)]), profile([(.name, "Li Wu")])).isEmpty)
    }

    func testNameInsideOneFormField() {
        // a form field arrives as one piece of text
        XCTAssertFalse(hits(row([("Jane Smith", 10, 120)], atomic: true, source: .formFields), profile([(.name, "Jane Smith")])).isEmpty)
    }

    func testAMatchInsideAWordCoversTheWholeWord() throws {
        let r = row([("iiiiii:600357004", 100, 90)])
        let hit = try XCTUnwrap(hits(r, profile([(.ssn, "600-35-7004")])).first)
        XCTAssertLessThanOrEqual(hit.rect.minX, 100)
        XCTAssertGreaterThanOrEqual(hit.rect.maxX, 190)
    }

    func testStateCodeBesideACityIsAddressNotName() {
        let got = hits(row([("Springfield,", 10, 70), ("IL", 84, 12), ("62704", 100, 36)]), profile([(.address, "12 Oak St, Springfield, IL 62704")]))
        XCTAssertFalse(got.contains { $0.kind == "name" })
        XCTAssertTrue(got.contains { $0.text == "IL" && $0.kind == "address" })
    }

    func testDifferentKindsSideBySideStayTwoItems() throws {
        // a phone number four points left of an SSN: showing one must never show the other
        let words = [Word(text: "8005550149", rect: CGRect(x: 100, y: 500, width: 70, height: 10)), Word(text: "600357004", rect: CGRect(x: 174, y: 500, width: 64, height: 10))]
        let found = try Engine().detect(PageContent(index: 0, size: CGSize(width: 612, height: 792), words: [.textLayer: words]), profile: CompiledProfile(profile([(.phone, "800-555-0149"), (.ssn, "600-35-7004")])))
        XCTAssertEqual(Set(found.map(\.kind)), ["phone", "ssn"])
        XCTAssertEqual(found.count, 2)
    }

    func testAddressOverTwoLinesIsOneItem() throws {
        let words = [Word(text: "12", rect: CGRect(x: 40, y: 512, width: 12, height: 10)), Word(text: "Oak", rect: CGRect(x: 55, y: 512, width: 22, height: 10)),
                     Word(text: "St", rect: CGRect(x: 80, y: 512, width: 12, height: 10)),
                     Word(text: "Springfield,", rect: CGRect(x: 40, y: 500, width: 66, height: 10)), Word(text: "IL", rect: CGRect(x: 109, y: 500, width: 12, height: 10)),
                     Word(text: "62704", rect: CGRect(x: 124, y: 500, width: 34, height: 10))]
        let found = try Engine().detect(PageContent(index: 0, size: CGSize(width: 612, height: 792), words: [.textLayer: words]), profile: CompiledProfile(profile([(.address, "12 Oak St, Springfield, IL 62704")])))
        XCTAssertEqual(found.count, 1, "\(found.map(\.text))")
        XCTAssertEqual(found.first?.kind, "address")
    }

    func testALineOfBoxesThatDriftsIsStillOneRow() {
        let words = [100, 98, 96].enumerated().map { Word(text: "x\($0.offset)", rect: CGRect(x: CGFloat($0.offset) * 30, y: CGFloat($0.element) - 5, width: 20, height: 10)) }
        XCTAssertEqual(PageContent.rows(of: words).count, 1)
    }

    func testAModelThatFailsIsNotAnEmptyResult() {
        struct Broken: PageDetector {
            let id = "broken"
            func detect(rows: [Row], profile: CompiledProfile) throws -> [[RowHit]] { throw CocoaError(.featureUnsupported) }
        }
        var e = Engine(); e.pageDetectors = [Broken()]
        let content = page([Word(text: "hello", rect: CGRect(x: 10, y: 10, width: 30, height: 10))])
        XCTAssertThrowsError(try e.detect(content, profile: CompiledProfile(Profile())))
    }

    func testRepeatPassDoesNotListTheSameItemTwice() {
        var model = Finding(Part(rect: CGRect(x: 100, y: 500, width: 80, height: 10), kind: "account", text: "725119 C70/436", covers: "725119 C70/436", detector: "gliner2-pii"), page: 0)
        model.context = "Control number 725119 C70/436"
        let words = [Word(text: "725119", rect: CGRect(x: 100, y: 500, width: 40, height: 10)), Word(text: "C70/436", rect: CGRect(x: 143, y: 500, width: 37, height: 10))]
        let out = Engine().repeats(in: [page(words)], of: [model], profile: CompiledProfile(Profile()))
        XCTAssertEqual(out.count, 1)
    }
}

final class RescanTests: XCTestCase {
    private func f(_ kind: String, _ x: CGFloat, _ w: CGFloat, detector: String = "patterns") -> Finding {
        Finding(Part(rect: CGRect(x: x, y: 100, width: w, height: 10), kind: kind, text: kind, covers: kind, detector: detector), page: 0)
    }

    func testSameItemKeepsItsIdentityAndTheChoiceMadeOnIt() {
        var old = f("phone", 100, 60); old.enabled = false; old.chosen = true
        let out = [old].rescanned(with: [f("phone", 101, 60)], visibleKinds: [])
        XCTAssertEqual(out.first?.id, old.id)
        XCTAssertEqual(out.first?.enabled, false)
    }

    func testAChoiceOnASmallItemDoesNotMoveToALargerOneAroundIt() {
        var small = f("phone", 100, 30); small.enabled = false; small.chosen = true
        let out = [small].rescanned(with: [f("phone", 60, 200)], visibleKinds: [])
        XCTAssertEqual(out.first?.enabled, true, "the larger item was never approved")
    }

    func testAChoiceDoesNotMoveToTheSameWordsUnderAnotherName() {
        // shown as an email the pattern finder found; then saved as a custom detail: that is a new item, hidden
        var shown = Finding(Part(rect: CGRect(x: 100, y: 100, width: 60, height: 10), kind: "email", text: "a@b.co", covers: "a@b.co", detector: "patterns"), page: 0)
        shown.enabled = false; shown.chosen = true
        let saved = Finding(Part(rect: CGRect(x: 100, y: 100, width: 60, height: 10), kind: "custom", text: "a@b.co", covers: "a@b.co", detector: "presets"), page: 0)
        XCTAssertEqual([shown].rescanned(with: [saved], visibleKinds: []).first?.enabled, true)
    }

    func testAnItemThatGainedAPartIsHiddenAgain() {
        func p(_ t: String, _ x: CGFloat, _ w: CGFloat) -> Finding { Finding(Part(rect: CGRect(x: x, y: 100, width: w, height: 12), kind: "name", text: t, covers: t, detector: "m"), page: 0) }
        var shown = p("Alexandra Morgan", 100, 150); shown.enabled = false; shown.chosen = true
        let after = [shown].rescanned(with: Engine.grouped([p("Alexandra Morgan", 100, 150), p("Morgan Lee", 190, 90)]), visibleKinds: [])
        XCTAssertEqual(after.count, 1)
        XCTAssertTrue(after[0].enabled, "Lee was never shown on purpose")
    }

    func testMarksDrawnByHandSurvive() {
        let mark = f("manual", 300, 50, detector: "manual")
        let out = [f("phone", 100, 60), mark].rescanned(with: [f("phone", 100, 60)], visibleKinds: [])
        XCTAssertTrue(out.contains { $0.id == mark.id })
    }

    func testKindsLeftVisibleByDefaultStartVisible() {
        XCTAssertEqual([Finding]().rescanned(with: [f("otherName", 100, 60)], visibleKinds: ["otherName"]).first?.enabled, false)
    }
}

final class DetailsStoreTests: XCTestCase {
    /// Saving needs no prompt. What lands in the Keychain must not contain the values. (Reading is not tested here:
    /// it asks for Touch ID, by design.)
    func testSavedDetailsAreSealed() throws {
        let store = ProfileStore(service: "app.rinsed.tests.\(UUID().uuidString)")
        defer { store.delete() }
        try XCTSkipUnless(store.save(profile([(.ssn, "600-35-7004"), (.name, "Elizabeth Waters")])), "no Secure Enclave on this machine")
        let stored = try XCTUnwrap(store.storedBytes)
        XCTAssertNil(stored.range(of: Data("600-35-7004".utf8)))
        XCTAssertNil(stored.range(of: Data("Elizabeth".utf8)))
        XCTAssertTrue(store.exists)
        XCTAssertTrue(store.delete())
        XCTAssertFalse(store.exists)
    }
}

/// Cases from the second independent review. Each one failed before its fix.
final class ReviewRoundTwoTests: XCTestCase {
    func testAPINSplitOneDigitPerBoxIsFound() {
        let p = CompiledProfile(profile([(.pin, "4821")]))
        let boxes = row([("PIN", 10, 20), ("4", 40, 8), ("8", 52, 8), ("2", 64, 8), ("1", 76, 8)])
        XCTAssertEqual(PresetDetector().detect(row: boxes, profile: p).map(\.kind), ["pin"])
        let attached = row([("PIN:4821", 10, 60)])
        XCTAssertEqual(PresetDetector().detect(row: attached, profile: p).map(\.kind), ["pin"])
        let longer = row([("Ref", 10, 20), ("148219", 40, 40)])
        XCTAssertEqual(PresetDetector().detect(row: longer, profile: p).count, 0, "never part of a longer number")
    }

    func testAPINIsFoundBesideAnotherNumberFurtherAlongTheLine() {
        let p = CompiledProfile(profile([(.pin, "4821")]))
        let line = row([("PIN:4821", 10, 60), ("2026", 300, 30)])
        XCTAssertEqual(PresetDetector().detect(row: line, profile: p).map(\.kind), ["pin"], "a year further along must not hide the PIN from the match")
        let columns = row([("48", 10, 14), ("21", 300, 14)])
        XCTAssertEqual(PresetDetector().detect(row: columns, profile: p).count, 0, "two table columns are not one number")
    }

    func testAPINPrintedOneDigitPerWideBoxIsFound() {
        // 6-point digits centred in 20-point boxes: 14 points of space between one digit and the next
        let p = CompiledProfile(profile([(.pin, "4821")]))
        let boxes = row([("4", 107, 6), ("8", 127, 6), ("2", 147, 6), ("1", 167, 6)])
        XCTAssertEqual(PresetDetector().detect(row: boxes, profile: p).map(\.kind), ["pin"])
    }

    func testAShortStreetLineOnlyMatchesWholeWords() {
        let learned = CompiledProfile(repeating: [(kind: "address", text: "1 May St")], never: [])
        let payment = row([("31", 10, 14), ("May", 28, 24), ("STAPLES", 56, 50)])
        XCTAssertTrue(PresetDetector(id: "repeat").detect(row: payment, profile: learned).isEmpty, "a date and a shop are not that street")
        let street = row([("1", 10, 8), ("May", 22, 24), ("St", 50, 14)])
        XCTAssertFalse(PresetDetector(id: "repeat").detect(row: street, profile: learned).isEmpty)
        // a street the person saved is found wherever it is, including stuck to a label
        let saved = CompiledProfile(profile([(.address, "12 Oak St, Boston MA 02115")]))
        XCTAssertFalse(PresetDetector().detect(row: row([("Address:12", 10, 60), ("Oak", 74, 22), ("St", 100, 14)]), profile: saved).isEmpty)
    }

    private func part(_ kind: String, _ text: String, _ x: CGFloat, _ w: CGFloat, y: CGFloat = 100, by: String = "m") -> Finding {
        Finding(Part(rect: CGRect(x: x, y: y, width: w, height: 12), kind: kind, text: text, covers: text, detector: by), page: 0)
    }

    func testOverlappingPartsOfTheSameKindAreOneItemThatListsEverything() {
        let out = Engine.grouped([part("name", "Alexandra Morgan", 100, 150), part("name", "Morgan Lee", 190, 90)])
        XCTAssertEqual(out.count, 1)
        XCTAssertEqual(out[0].parts.count, 2, "both parts are kept as found")
        XCTAssertTrue(out[0].text.contains("Alexandra Morgan") && out[0].text.contains("Morgan Lee"))
    }

    func testOverlappingPartsOfDifferentKindsAreOneBarWithOneSwitch() {
        let out = Engine.grouped([part("phone", "555-010-9999", 100, 80), part("account", "010-9999", 130, 50)])
        XCTAssertEqual(out.count, 1)
        XCTAssertEqual(out[0].kinds, ["phone", "account"])
        XCTAssertFalse(out[0].startsVisible(["phone"]), "visible by default only if every kind in it is")
        XCTAssertTrue(out[0].startsVisible(["phone", "account"]))
    }

    func testTwoMatchesInsideOneWordAreBothKept() {
        // "alice@example.com/123-45-6789" is one word: an email and an SSN with the same box
        func p(_ kind: String, _ text: String, by: String) -> Finding {
            Finding(Part(rect: CGRect(x: 100, y: 100, width: 190, height: 12), kind: kind, text: text, covers: "alice@example.com/123-45-6789", detector: by), page: 0)
        }
        let out = Engine.grouped(Engine.distinct([p("email", "alice@example.com", by: "presets"), p("ssn", "123-45-6789", by: "patterns")]))
        XCTAssertEqual(out.count, 1, "one bar, one switch")
        XCTAssertEqual(out[0].kinds, ["email", "ssn"])
        XCTAssertFalse(out[0].startsVisible(["email"]), "leaving emails visible must not show the SSN")
        XCTAssertTrue(out[0].text.contains("123-45-6789") && out[0].text.contains("alice@example.com"))
    }

    func testTheSameTextReadAFewPointsToOneSideKeepsBothBoxes() {
        // a scan's own text layer sits 16 points left of what is printed; the OCR box is the right one
        let out = Engine.grouped(Engine.distinct([part("ssn", "123-45-6789", 20, 100, by: "patterns"), part("ssn", "123-45-6789", 36, 100, by: "patterns")]))
        XCTAssertEqual(out.count, 1)
        XCTAssertTrue(out[0].boxes.contains { $0.minX <= 20 && $0.maxX >= 136 }, "covered from the first box's start to the second's end")
    }

    func testARowNamesTwoPartsSideBySideHoweverAlike() {
        let out = Engine.grouped([part("name", "John", 100, 30, by: "presets"), part("name", "Johnson", 133, 50, by: "presets")])
        XCTAssertEqual(out.count, 1); XCTAssertEqual(out[0].text, "John Johnson")
    }

    func testAnAddressBlockSurvivesAnotherKindOfPartInTheItem() {
        // street, and two points under it only "MA 02115" of "Boston MA 02115"; "Washington" is also a saved surname
        let out = Engine.grouped([part("address", "12 Washington Avenue", 100, 160, y: 114), part("address", "MA 02115", 150, 60, y: 100),
                                  part("name", "Washington", 118, 70, y: 114, by: "presets")])
        XCTAssertEqual(out.count, 1)
        XCTAssertTrue(out[0].boxes.contains { $0.contains(CGPoint(x: 120, y: 106)) }, "the town before the state is still covered")
    }

    func testTheSameWordsUnderTwoNamesAreOneRowThatIsBothKinds() {
        let out = Engine.grouped(Engine.distinct([part("otherName", "Austin", 100, 40), part("address", "Austin", 100, 40)]))
        XCTAssertEqual(out.count, 1)
        XCTAssertEqual(out[0].kinds, ["otherName", "address"])
        XCTAssertEqual(out[0].text, "Austin", "said once")
        XCTAssertFalse(out[0].startsVisible(["otherName"]), "a city is not left visible because it could also be a name")
        // found twice as the same kind of thing, it is one part
        XCTAssertEqual(Engine.distinct([part("phone", "555-010-9999", 100, 80, by: "patterns"), part("phone", "555-010-9999", 100, 80)]).count, 1)
    }

    func testNeverHideCoversOnlyWhatTheRowNames() {
        // a PIN that happens to sit inside an email address, in one box
        func p(_ kind: String, _ text: String) -> Finding {
            Finding(Part(rect: CGRect(x: 100, y: 100, width: 150, height: 12), kind: kind, text: text, covers: "sales4821@example.com", detector: "presets"), page: 0)
        }
        let out = Engine.grouped(Engine.distinct([p("email", "sales4821@example.com"), p("pin", "4821")]))
        XCTAssertEqual(out.count, 1)
        XCTAssertEqual(out[0].named.map(\.text), ["sales4821@example.com"])
        XCTAssertEqual(out[0].kinds, ["email", "pin"], "but it is still a PIN as far as showing it goes")
    }

    func testUnitsAreWholeWordsAndMayBeShort() {
        let p = CompiledProfile(profile([(.address, "12 Oak St Apt 7, Boston, MA 02115")]))
        XCTAssertFalse(PresetDetector().detect(row: row([("Apt", 10, 20), ("7", 34, 8)]), profile: p).isEmpty)
        XCTAssertTrue(PresetDetector().detect(row: row([("Apt", 10, 20), ("71", 34, 12)]), profile: p).isEmpty, "Apt 7 is not Apt 71")
        XCTAssertFalse(PresetDetector().detect(row: row([("12", 10, 12), ("Oak", 26, 22), ("St", 52, 14)]), profile: p).isEmpty)
        let first = CompiledProfile(profile([(.address, "Unit 35 980 Henry Basin, West Manuel VIC 2823")]))
        XCTAssertFalse(PresetDetector().detect(row: row([("980", 10, 18), ("Henry", 32, 30), ("Basin", 66, 28)]), profile: first).isEmpty)
    }

    func testAnAddressOverSeveralLinesIsCoveredAsOneBlock() {
        // the model caught the street and only the ZIP under it: the town before the ZIP is covered too
        let out = Engine.grouped([part("address", "1200 Long Meadow Avenue", 100, 200, y: 114), part("address", "49048", 180, 40, y: 100)])
        XCTAssertEqual(out.count, 1)
        XCTAssertTrue(out[0].boxes.contains { $0.contains(CGPoint(x: 120, y: 106)) })
    }

    func testFormBoxesOfOneAddressAreOneItemButNotOneBlock() {
        // street in one box, city in the box below, a printed label between them (14 points apart)
        let out = Engine.grouped([part("address", "63311 Patricia Spurs", 100, 120, y: 126), part("address", "Judithburgh", 100, 70, y: 100)])
        XCTAssertEqual(out.count, 1, "one address, one switch")
        XCTAssertEqual(out[0].boxes.count, 2)
        XCTAssertFalse(out[0].boxes.contains { $0.contains(CGPoint(x: 120, y: 119)) }, "the label between the boxes stays readable")
    }

    func testAddressesFarApartStayTwoItems() {
        XCTAssertEqual(Engine.grouped([part("address", "1 Elm St", 100, 80, y: 160), part("address", "9 Oak Ave", 100, 80, y: 100)]).count, 2)
    }

    func testAnAddressBlockStopsAtTheEndOfAShortLine() {
        // a long street line over a short town line, with the amount due printed to the right of the town
        let out = Engine.grouped([part("address", "1200 Long Meadow Avenue", 100, 200, y: 114), part("address", "Ely", 100, 30, y: 100)])
        XCTAssertEqual(out.count, 1)
        XCTAssertFalse(out[0].boxes.contains { $0.contains(CGPoint(x: 250, y: 106)) }, "the amount beside the short line stays readable")
        XCTAssertTrue(out[0].boxes.contains { $0.contains(CGPoint(x: 110, y: 113)) }, "no gap between the lines")
    }

    func testAUnitOnItsOwnLineInsideAnAddressIsCovered() throws {
        func w(_ t: String, _ x: CGFloat, _ y: CGFloat, _ width: CGFloat) -> Word { Word(text: t, rect: CGRect(x: x, y: y, width: width, height: 10)) }
        let words = [w("79", 100, 130, 12), w("King", 115, 130, 24), w("Lock", 142, 130, 24),
                     w("#18", 100, 116, 18), w("Invoice", 300, 116, 40), w("4471", 344, 116, 24),
                     w("Raymouth,", 100, 102, 50), w("ME", 153, 102, 16), w("98073", 172, 102, 30)]
        let found = try Engine().detect(PageContent(index: 0, size: CGSize(width: 612, height: 792), words: [.textLayer: words]), profile: CompiledProfile(profile([(.address, "79 King Lock #18, Raymouth, ME 98073")])))
        let address = try XCTUnwrap(found.first { $0.kind == "address" })
        XCTAssertTrue(address.parts.contains { $0.text == "#18" }, "\(found.map(\.text))")
        XCTAssertFalse(address.boxes.contains { $0.contains(CGPoint(x: 320, y: 121)) }, "the invoice number in the next column is not part of it")
    }

    func testTheRestOfAnAddressLineIsCoveredButNotTheAmountAcrossFromIt() {
        func w(_ t: String, _ x: CGFloat, _ y: CGFloat, _ width: CGFloat) -> Word { Word(text: t, rect: CGRect(x: x, y: y, width: width, height: 10)) }
        let words = [w("46757", 100, 130, 30), w("Ruiz", 133, 130, 22), w("Bridge", 158, 130, 32), w("Apartment", 193, 130, 50), w("271", 246, 130, 18),
                     w("Lisa", 100, 117, 22), w("AK", 125, 117, 14), w("49048", 142, 117, 30), w("$608.64", 380, 117, 40)]
        let street = Finding(Part(rect: CGRect(x: 99, y: 129, width: 166, height: 12), kind: "address", text: "46757 Ruiz Bridge Apartment 271", covers: "46757 Ruiz Bridge Apartment 271", detector: "m"), page: 0)
        let town = Finding(Part(rect: CGRect(x: 99, y: 116, width: 24, height: 12), kind: "address", text: "Lisa", covers: "Lisa", detector: "m"), page: 0)
        let more = Engine.lineEnds([street, town], in: PageContent(index: 0, size: CGSize(width: 612, height: 792), words: [.textLayer: words]))
        XCTAssertEqual(more.map(\.text), ["AK 49048"])
    }

    func testAnAddressThatWrapsInASentenceTakesThePostcodeOnTheNextLine() {
        func w(_ t: String, _ x: CGFloat, _ y: CGFloat, _ width: CGFloat) -> Word { Word(text: t, rect: CGRect(x: x, y: y, width: width, height: 10)) }
        func page(_ next: [Word]) -> PageContent {
            PageContent(index: 0, size: CGSize(width: 612, height: 792), words: [.textLayer: [w("premises", 72, 130, 44), w("at", 120, 130, 10), w("50/335", 134, 130, 34), w("Cummings", 172, 130, 50), w("Cruiseway,", 226, 130, 54), w("Masonport", 284, 130, 52)] + next])
        }
        let address = Finding(Part(rect: CGRect(x: 133, y: 129, width: 204, height: 12), kind: "address", text: "50/335 Cummings Cruiseway, Masonport", covers: "50/335 Cummings Cruiseway, Masonport", detector: "m"), page: 0)
        XCTAssertEqual(Engine.wraps([address], in: page([w("ACT", 72, 116, 22), w("2678.", 98, 116, 28), w("The", 130, 116, 18), w("tenant", 152, 116, 32)])).map(\.text), ["ACT 2678."])
        XCTAssertEqual(Engine.wraps([address], in: page([w("for", 72, 116, 14), w("12", 90, 116, 12), w("months", 106, 116, 36), w("from", 146, 116, 22)])).map(\.text), [], "an ordinary next line is left alone")
        XCTAssertEqual(Engine.wraps([address], in: page([w("Rent", 72, 116, 22), w("is", 98, 116, 8), w("due", 110, 116, 18), w("2026", 132, 116, 24)])).map(\.text), [], "a number further into the line is not a postcode")
        XCTAssertEqual(Engine.wraps([address], in: page([w("March", 72, 116, 30), w("2026", 106, 116, 24), w("until", 134, 116, 24)])).map(\.text), [], "a month and year is a date")
        XCTAssertEqual(Engine.wraps([address], in: page([w("2026", 72, 116, 24), w("13,400", 100, 116, 36), w("01/15/2026", 140, 116, 60), w("Sold", 204, 116, 24)])).map(\.text), [], "a year opening a table row is not a postcode")
        XCTAssertEqual(Engine.wraps([address], in: page([w("45250", 72, 116, 30), w("40.3", 106, 116, 24), w("87964525", 134, 116, 50), w("2025", 188, 116, 24)])).map(\.text), [], "nor is a quantity followed by more numbers")
        XCTAssertEqual(Engine.wraps([address], in: page([w("36767.", 72, 116, 34), w("The", 110, 116, 18), w("tenant", 132, 116, 32), w("agrees", 168, 116, 34)])).map(\.text), ["36767."])
        let box = Finding(Part(rect: CGRect(x: 71, y: 129, width: 120, height: 12), kind: "address", text: "706 Santana Pines", covers: "706 Santana Pines", detector: "m"), page: 0)
        let form = PageContent(index: 0, size: CGSize(width: 612, height: 792), words: [.textLayer: [w("706", 72, 130, 18), w("Santana", 94, 130, 40), w("Pines", 138, 130, 28),
                                                                                                    w("52000", 40, 116, 30), w("Wages,", 80, 116, 36), w("tips,", 120, 116, 24), w("other", 148, 116, 28)]])
        XCTAssertEqual(Engine.wraps([box], in: form).map(\.text), [], "a number in the form box below an address is not its postcode")
    }

    func testASavedAddressIsFoundWithItsUnitWrittenSeparately() {
        let us = CompiledProfile(profile([(.address, "706 Santana Pines Apt 13A, Kiddshire, TX 87377")]))
        XCTAssertFalse(PresetDetector().detect(row: row([("706", 10, 18), ("Santana", 32, 40), ("Pines", 76, 28)]), profile: us).isEmpty)
        XCTAssertFalse(PresetDetector().detect(row: row([("APT", 10, 20), ("13A", 34, 18)]), profile: us).isEmpty)
        let au = CompiledProfile(profile([(.address, "35/980 Henry Basin, West Manuel VIC 2823")]))
        XCTAssertFalse(PresetDetector().detect(row: row([("980", 10, 18), ("Henry", 32, 30), ("Basin", 66, 28)]), profile: au).isEmpty)
        XCTAssertFalse(PresetDetector().detect(row: row([("Unit", 10, 22), ("35", 36, 12)]), profile: au).isEmpty)
    }

    func testOtherItemsCoverTheirPartsOnly() {
        let out = Engine.grouped([part("name", "Jordan", 100, 40), part("name", "Reyes", 143, 40)])
        XCTAssertEqual(out.count, 1); XCTAssertEqual(out[0].boxes.count, 1)
        XCTAssertFalse(out[0].boxes[0].contains(CGPoint(x: 200, y: 106)))
    }

    func testGroupingNeverLosesOrAltersAPart() {
        var rng = SystemRandomNumberGenerator()
        for _ in 0..<200 {
            let pieces = (0..<Int.random(in: 1...12, using: &rng)).map { i in
                part(["name", "ssn", "address", "phone"].randomElement(using: &rng)!, "t\(i)", CGFloat.random(in: 0...300, using: &rng), CGFloat.random(in: 10...120, using: &rng), y: CGFloat(Int.random(in: 0...4, using: &rng)) * 14)
            }
            let out = Engine.grouped(pieces)
            XCTAssertEqual(Set(out.flatMap(\.parts)), Set(pieces.flatMap(\.parts)))
            XCTAssertEqual(out.flatMap(\.parts).count, pieces.count)
            for f in out {
                for p in f.parts {
                    XCTAssertTrue(f.boxes.contains { $0.insetBy(dx: -0.001, dy: -0.001).contains(p.rect) }, "every part is covered by the item it is in: \(p.rect) of \(f.kinds) in \(f.boxes) from \(f.parts.map(\.rect))")
                    XCTAssertTrue(normalized(f.text).contains(normalized(p.text)), "the row names everything its switch controls")
                }
            }
        }
    }

    func testTheSameDigitsWrittenTwoWaysAreNotTheSameThing() {
        XCTAssertFalse(Part.sameWriting("123-45-6789", "12-3456789"))
        XCTAssertTrue(Part.sameWriting("Jane  Smith", "jane smith"))
    }

    func testAStreetLineWithAHouseNumberIsLookedForAgain() {
        let learned = CompiledProfile(repeating: [(kind: "address", text: "12 Oak St")], never: [])
        XCTAssertFalse(PresetDetector(id: "repeat").detect(row: row([("12", 10, 14), ("Oak", 28, 24), ("St", 56, 14)]), profile: learned).isEmpty)
    }

    func testAChoiceDoesNotCarryOverToABoxThatGrew() {
        var old = Finding(Part(rect: CGRect(x: 100, y: 100, width: 70, height: 12), kind: "name", text: "Jordan", covers: "Jordan", detector: "m"), page: 0)
        old.enabled = false; old.chosen = true
        let grown = Finding(Part(rect: CGRect(x: 100, y: 100, width: 100, height: 12), kind: "name", text: "Jordan Reyes", covers: "Jordan Reyes", detector: "m"), page: 0)
        let after = [old].rescanned(with: [grown], visibleKinds: [])
        XCTAssertEqual(after.count, 1)
        XCTAssertTrue(after[0].enabled, "the surname was never shown on purpose, so the grown item starts hidden")
        XCTAssertNotEqual(after[0].id, old.id)
    }

    func testTheSameItemStillKeepsItsChoice() {
        var old = Finding(Part(rect: CGRect(x: 100, y: 100, width: 70, height: 12), kind: "name", text: "Jordan Reyes", covers: "Jordan Reyes", detector: "m"), page: 0)
        old.enabled = false; old.chosen = true
        let again = Finding(Part(rect: CGRect(x: 100, y: 100, width: 71, height: 12), kind: "name", text: "Jordan Reyes", covers: "Jordan Reyes", detector: "m"), page: 0)
        let after = [old].rescanned(with: [again], visibleKinds: [])
        XCTAssertFalse(after[0].enabled); XCTAssertEqual(after[0].id, old.id)
    }

    func testAWordBesideABoxIsNotReadAsUnderIt() {
        let box = CGRect(x: 209, y: 282, width: 56, height: 15)
        func word(_ t: String, _ x: CGFloat, _ width: CGFloat) -> Word { Word(text: t, rect: CGRect(x: x, y: 282, width: width, height: 15)) }
        XCTAssertFalse(Engine.reads(word("Zor", 255, 18), under: [box]), "the box's edge joined to the next word")
        XCTAssertTrue(Engine.reads(word("339", 228, 16), under: [box]), "a short word wholly under the box")
        XCTAssertTrue(Engine.reads(word("800-339-9249", 211, 51), under: [box]))
        XCTAssertTrue(Engine.reads(word("800-339-9249 or", 211, 63), under: [box]), "a covered number joined to the word after it")
        XCTAssertFalse(Engine.reads(word("write", 274, 19), under: [box]))
        XCTAssertFalse(Engine.reads(word("[PAYROLL", 166, 64), under: [box]), "the word before the box, reaching a third of the way under it")
        XCTAssertFalse(Engine.reads(word("339", 228, 16), under: [box.offsetBy(dx: 0, dy: 40)]), "a box on another line")
    }

    func testABareShortNumberAloneInALineIsNotAnAddress() throws {
        // a stand-in model that calls every number, and the word "Chase", an address
        struct Numbers: PageDetector {
            let id = "model"
            func detect(rows: [Row], profile: CompiledProfile) throws -> [[RowHit]] {
                rows.map { $0.words.filter { $0.text.first?.isNumber == true || $0.text == "#18" || $0.text == "Chase" }.map { RowHit(rect: $0.rect, kind: "address", text: $0.text) } }
            }
        }
        func w(_ t: String, _ x: CGFloat, _ y: CGFloat) -> Word { Word(text: t, rect: CGRect(x: x, y: y, width: 28, height: 10)) }
        var e = Engine(); e.detectors = []; e.pageDetectors = [Numbers()]
        let words = [w("If", 72, 700), w("line", 104, 700), w("33", 136, 700), w("is", 168, 700), w("more", 200, 700),
                     w("Level", 72, 660), w("620", 104, 660), w("Chase", 136, 660), w("Road", 168, 660),
                     w("Deliver", 72, 620), w("to", 104, 620), w("number", 136, 620), w("14", 168, 620),
                     w("Suite", 72, 580), w("#18", 104, 580), w("today", 136, 580),
                     w("Total", 72, 540), w("644.85", 104, 540), w("due", 136, 540)]
        let found = Set(try e.detect(PageContent(index: 0, size: CGSize(width: 612, height: 792), words: [.textLayer: words]), profile: CompiledProfile(Profile())).flatMap(\.parts).map(\.text))
        XCTAssertFalse(found.contains("33"), "a line number in a sentence")
        XCTAssertTrue(found.contains("620"), "a house number beside its street")
        XCTAssertTrue(found.contains("14"), "a number the line breaks after")
        XCTAssertTrue(found.contains("#18"))
        XCTAssertFalse(found.contains("644.85"))
    }

    func testANumberFoundOnceIsNotFoundAgainInsideOtherNumbers() {
        func w(_ t: String, _ x: CGFloat, _ y: CGFloat) -> Word { Word(text: t, rect: CGRect(x: x, y: y, width: 60, height: 10)) }
        let first = [w("Account", 72, 700), w("470689", 140, 700)]
        let model = Finding(Part(rect: first[1].rect, kind: "account", text: "470689", covers: "470689", detector: "model"), page: 0)
        for source in [TextSource.textLayer, .ocr] {
            let words = first + [w("47,470.68", 72, 660), w("-977.53", 140, 660),          // its digits across two amounts
                                 w("04/70/689", 72, 620), w("1470689", 140, 620), w("4706891", 210, 620),
                                 w("Ref:470689", 72, 580), w("470-689", 140, 580), w("470689.", 210, 580)]
            let content = PageContent(index: 0, size: CGSize(width: 612, height: 792), words: [source: words])
            let again = Engine().repeats(in: [content], of: [model], profile: CompiledProfile(Profile())).flatMap(\.parts).filter { $0.detector == "repeat" }
            XCTAssertEqual(again.filter { $0.rect.minY > 570 && $0.rect.minY < 590 }.count, 3, "after a label, with a dash, before a full stop (\(source)): \(again.map(\.text))")
            XCTAssertFalse(again.contains { $0.rect.minY < 670 && $0.rect.minY > 650 }, "not across two amounts (\(source)): \(again.map(\.text))")
            XCTAssertFalse(again.contains { $0.text.contains("1470689") || $0.text.contains("4706891") }, "not inside a longer number: \(again.map(\.text))")
        }
    }

    func testANumberIsFoundByItsLabel() {
        func w(_ t: String, _ x: CGFloat, _ y: CGFloat, _ width: CGFloat = 40) -> Word { Word(text: t, rect: CGRect(x: x, y: y, width: width, height: 10)) }
        let printed = [w("Account", 72, 700), w("number", 116, 700), w("(see", 160, 700), w("instructions)", 204, 700),
                       w("Your", 320, 700), w("social", 364, 700), w("security", 408, 700), w("number", 452, 700),
                       w("Our", 72, 640), w("ref", 116, 640), w("CA/25651-9", 160, 640, 60), w("dated", 230, 640), w("03/25/2026", 274, 640, 60),
                       w("BOOKING", 72, 600), w("REFERENCE", 116, 600, 60), w("3H99PS", 190, 600),
                       w("Account", 72, 560), w("balance", 116, 560), w("12,480.55", 160, 560, 60),
                       w("Invoice", 72, 520), w("E998877", 116, 520), w("Total", 200, 520), w("2026", 244, 520),
                       w("Identity", 72, 480), w("Protection", 116, 480), w("PIN", 160, 480), w("157313", 204, 480),
                       w("Line", 72, 440), w("number", 116, 440), w("123456", 160, 440)]
        let fields = [w("E112524", 72, 684), w("600357004", 330, 684, 60)]   // typed into the boxes under the labels
        let content = PageContent(index: 0, size: CGSize(width: 612, height: 792), words: [.textLayer: printed, .formFields: fields])
        let found = Dictionary(Engine.captioned([], in: content).map { ($0.text, $0.kind) }, uniquingKeysWith: { a, _ in a })
        XCTAssertEqual(found, ["E112524": "account", "600357004": "ssn", "CA/25651-9": "account", "3H99PS": "account", "157313": "pin"])
        // something already found there is not found twice
        let already = Finding(Part(rect: fields[0].rect, kind: "account", text: "E112524", covers: "E112524", detector: "model"), page: 0)
        XCTAssertFalse(Engine.captioned([already], in: content).contains { $0.text == "E112524" })
    }

    func testAStreetTakenForAPersonBecomesAnAddressWithItsNumber() {
        func w(_ t: String, _ x: CGFloat, _ y: CGFloat) -> Word { Word(text: t, rect: CGRect(x: x, y: y, width: 40, height: 10)) }
        func name(_ words: [Word]) -> Finding {
            let r = words.reduce(CGRect.null) { $0.union($1.rect) }
            return Finding(Part(rect: r, kind: "name", text: words.map(\.text).joined(separator: " "), covers: "", detector: "model"), page: 0)
        }
        let words = [w("938", 72, 700), w("Andrew", 116, 700), w("Wells", 160, 700),
                     w("Level", 72, 660), w("23,", 116, 660), w("620", 160, 660), w("Benjamin", 204, 660), w("Chase", 248, 660),
                     w("Dear", 72, 620), w("Andrew", 116, 620), w("Wells", 160, 620),
                     w("1", 72, 580), w("Tracy", 116, 580), w("Waters", 160, 580),            // a numbered list of people
                     w("35/980", 72, 540), w("Henry", 116, 540), w("Basin", 160, 540)]
        var pieces = [name([words[1], words[2]]), name([words[6], words[7]]), name([words[9], words[10]]), name([words[12], words[13]]), name([words[15], words[16]])]
        Engine.streets(&pieces, in: PageContent(index: 0, size: CGSize(width: 612, height: 792), words: [.textLayer: words]))
        XCTAssertEqual(pieces.prefix(5).map(\.kind), ["address", "address", "name", "name", "address"])
        XCTAssertEqual(Set(pieces.dropFirst(5).map(\.text)), ["938", "Level 23, 620", "35/980"])
    }

    func testAnAddressCarriesOnToItsPostcodeOnTheSameLine() {
        func w(_ t: String, _ x: CGFloat, _ y: CGFloat) -> Word { Word(text: t, rect: CGRect(x: x, y: y, width: 40, height: 10)) }
        func address(_ words: [Word]) -> Finding {
            let r = words.reduce(CGRect.null) { $0.union($1.rect) }
            return Finding(Part(rect: r, kind: "address", text: words.map(\.text).joined(separator: " "), covers: "", detector: "model"), page: 0)
        }
        let words = [w("50/335", 72, 700), w("Cummings", 116, 700), w("Cruiseway,", 160, 700), w("Masonport", 204, 700), w("ACT", 248, 700), w("2678", 292, 700), w("from", 336, 700),
                     w("12", 72, 660), w("Oak", 116, 660), w("St", 160, 660), w("Invoice", 204, 660), w("20261", 248, 660),
                     w("9", 72, 620), w("Elm", 116, 620), w("Rd,", 160, 620), w("Springfield,", 204, 620), w("62704", 248, 620),
                     w("7", 72, 580), w("Ash", 116, 580), w("Ct,", 160, 580), w("March", 204, 580), w("2026", 248, 580)]
        let pieces = [address(Array(words[0...2])), address(Array(words[7...9])), address(Array(words[12...14])), address(Array(words[17...19]))]
        let tails = Engine.tails(pieces, in: PageContent(index: 0, size: CGSize(width: 612, height: 792), words: [.textLayer: words]))
        XCTAssertEqual(Set(tails.map(\.text)), ["Masonport ACT 2678", "Springfield, 62704"])
    }

    func testALooserMatchOfTheSameSpotIsNotNamedTwice() {
        let exact = Part(rect: CGRect(x: 79, y: 99, width: 62, height: 12), kind: "ssn", text: "600-35-7004", covers: "600-35-7004", detector: "presets")
        let loose = Part(rect: CGRect(x: 67, y: 99, width: 86, height: 12), kind: "ssn", text: "600-35-700", covers: "600-35-7004", detector: "presets")
        XCTAssertEqual(Finding.named([loose, exact]).map(\.text), ["600-35-7004"])
        XCTAssertEqual(Finding.named([exact, loose]).map(\.text), ["600-35-7004"])
    }

    func testDigitsPrintedOnePerBoxAreFoundByTheirLabel() {
        func w(_ t: String, _ x: CGFloat, _ y: CGFloat, _ width: CGFloat = 40) -> Word { Word(text: t, rect: CGRect(x: x, y: y, width: width, height: 9)) }
        func boxes(_ s: String, _ x: CGFloat, _ y: CGFloat) -> [Word] { s.split(separator: " ").enumerated().map { w(String($1), x + CGFloat($0) * 12, y, CGFloat($1.count) * 5) } }
        let words = [w("Your", 472, 702, 15), w("social", 489, 702, 20), w("security", 511, 702, 26), w("number", 539, 702, 26), w("Elizabeth", 38, 690)] + boxes("6 0 0 3 5 7 0 0 4", 472, 690)
            + [w("35b", 91, 240, 14), w("Routing", 115, 240, 28), w("number", 145, 240, 27)] + boxes("1 7 6 3 0 8 7 3 3", 185, 240)
            + [w("Accountant", 312, 100), w("PIN,", 421, 100, 13), w("enter", 436, 100, 15), w("it", 453, 100, 4), w("here", 458, 100, 14), w("(see", 473, 100, 13), w("inst.)", 487, 100, 15)] + boxes("2 4 9 |8 4 2", 507, 100)
            + [w("Social", 421, 427, 21), w("security", 444, 427, 26), w("number", 472, 427, 26), w("for", 385, 414, 10), w("a", 397, 414, 4)] + boxes("600 35 7004", 430, 400)
            + [w("Line", 72, 300, 20), w("items", 96, 300, 22)] + boxes("12 5 300", 130, 300)                              // digits with no label
            + [w("Qty", 72, 200, 20)] + boxes("4 2", 130, 200)
        let found = Dictionary(Engine.captioned([], in: PageContent(index: 0, size: CGSize(width: 612, height: 792), words: [.textLayer: words])).map { ($0.text, $0.kind) }, uniquingKeysWith: { a, _ in a })
        XCTAssertEqual(found, ["6 0 0 3 5 7 0 0 4": "ssn", "1 7 6 3 0 8 7 3 3": "account", "2 4 9 |8 4 2": "pin", "600 35 7004": "ssn"])
        // dashes between the groups; boxes wide apart on a scan; two dependents' numbers side by side
        func spread(_ t: String, _ x: CGFloat, _ y: CGFloat, _ step: CGFloat) -> [Word] {
            let parts: [String] = t.split(separator: " ").map(String.init)
            var out: [Word] = []
            for (i, part) in parts.enumerated() { out.append(w(part, x + CGFloat(i) * step, y, 5)) }
            return out
        }
        var more: [Word] = [w("Social", 421, 427, 21), w("security", 444, 427, 26), w("number", 472, 427, 26)]
        more += spread("6 0 0 – 3 5 – 7 0 0 4", 422, 404, 14)
        more += [w("Social", 121, 327, 21), w("security", 144, 327, 26), w("number", 172, 327, 26)]
        more += spread("6 0 3 5 7 0 0 4", 122, 304, 26)
        more += [w("(3)", 93, 242, 8), w("SSN", 103, 242, 14)]
        more += boxes("2 9 2 3 6 6 5 9 5 2 5 4 8 9 7 0 5 5", 148, 242)
        let kinds = Engine.captioned([], in: PageContent(index: 0, size: CGSize(width: 612, height: 792), words: [.textLayer: more])).map { "\($0.kind) \($0.text)" }
        XCTAssertEqual(Set(kinds), ["ssn 6 0 0 – 3 5 – 7 0 0 4", "ssn 6 0 3 5 7 0 0 4", "ssn 2 9 2 3 6 6 5 9 5 2 5 4 8 9 7 0 5 5"])
    }

    func testADigitLeftOffTheEndOfAFoundNumberIsTaken() {
        func w(_ t: String, _ x: CGFloat, _ y: CGFloat, _ width: CGFloat) -> Word { Word(text: t, rect: CGRect(x: x, y: y, width: width, height: 9)) }
        func found(_ kind: String, _ words: [Word]) -> Finding {
            let r = words.reduce(CGRect.null) { $0.union($1.rect) }
            return Finding(Part(rect: r, kind: kind, text: words.map(\.text).joined(separator: " "), covers: "", detector: "model"), page: 0)
        }
        let words = [w("Routing", 115, 240, 28), w("number", 145, 240, 27), w("1", 185, 240, 6), w("80538803", 196, 240, 100), w("35c", 324, 240, 14),
                     w("NI", 60, 200, 10), w("QQ", 100, 200, 12), w("67", 116, 200, 10), w("45", 130, 200, 10), w("29", 144, 200, 10), w("A", 158, 200, 6), w("Employer", 220, 200, 40),
                     w("Qty", 60, 160, 16), w("12", 80, 160, 10), w("A1234567", 150, 160, 50), w("3", 260, 160, 6)]
        let pieces = [found("account", [words[3]]), found("ssn", Array(words[7...9])), found("account", [words[14]])]
        let more = Engine.strays(pieces, in: PageContent(index: 0, size: CGSize(width: 612, height: 792), words: [.textLayer: words]))
        XCTAssertEqual(Set(more.map(\.text)), ["1", "QQ", "A"])
        let names = [w("Elizabeth", 38, 690, 37), w("L", 77, 690, 5), w("Waters", 255, 690, 28), w("Dana", 38, 650, 20), w("A", 120, 650, 5)]
        let initials = Engine.strays([found("name", [names[0]]), found("name", [names[3]])], in: PageContent(index: 0, size: CGSize(width: 612, height: 792), words: [.textLayer: names]))
        XCTAssertEqual(initials.map(\.text), ["L"], "only an initial hard against the name")
    }

    func testACleanlyPrintedDateIsNotAMisreadingOfASavedOne() {
        let p = profile([(.dateOfBirth, "02/14/1992"), (.ssn, "503-26-2126")])
        func kinds(_ words: [String]) -> [String] { Set(PresetDetector().detect(row: row(words.enumerated().map { ($1, CGFloat(10 + $0 * 70), 60) }, source: .ocr), profile: CompiledProfile(p)).map(\.kind)).sorted() }
        XCTAssertEqual(kinds(["Accepted", "on", "02/14/2027"]), [], "another date")
        XCTAssertEqual(kinds(["Accepted", "on", "09/02/1492"]), [], "a short form of the saved date inside another date")
        XCTAssertEqual(kinds(["Sold", "5", "03/26/2026", "for", "1,503.26"]), [], "a date and an amount near a saved SSN's digits")
        XCTAssertEqual(kinds(["Born", "02/14/1982"]), ["dateOfBirth"], "one digit misread")
        XCTAssertEqual(kinds(["Born", "02/14/1992"]), ["dateOfBirth"])
        XCTAssertEqual(kinds(["SSN", "503-28-2126"]), ["ssn"], "one digit misread")
    }

    func testTheCityLineOfAnAddressAndTheStreetAboveIt() {
        func line(_ t: String, _ x: CGFloat, _ y: CGFloat) -> [Word] {
            var out: [Word] = [], at = x
            for part in t.split(separator: " ").map(String.init) { let width = CGFloat(part.count) * 5; out.append(Word(text: part, rect: CGRect(x: at, y: y, width: width, height: 8))); at += width + 3 }
            return out
        }
        var words: [Word] = line("07276 Andrew Village", 54, 551) + line("the address or description is entered in box 8.", 299, 551)
        words += line("this mortgage interest", 498, 543)
        words += line("Martinchester, DC 29575", 54, 515) + line("you did not report", 499, 515)
        words += line("Paid to Harris and Sons, Sydney NSW 2000 on 12 March", 54, 400)
        words += line("Order 12 shipped to warehouse IN 46201", 54, 300)                 // not a place before the state
        words += line("See 1040 Instructions", 54, 222) + line("Invoice OR 97201", 54, 200)
        let found = Engine.cityLines([], in: PageContent(index: 0, size: CGSize(width: 612, height: 792), words: [.textLayer: words])).map(\.text)
        XCTAssertEqual(Set(found), ["Martinchester, DC 29575", "07276 Andrew Village", "Sydney NSW 2000"])
    }

    func testBritishAddressesAndFullerStreetLines() {
        func line(_ t: String, _ x: CGFloat, _ y: CGFloat, right: Bool = false) -> [Word] {
            var out: [Word] = [], at = x
            let parts = t.split(separator: " ").map(String.init)
            if right { at = x - parts.reduce(CGFloat(0)) { $0 + CGFloat($1.count) * 5 + 3 } + 3 }
            for part in parts { let width = CGFloat(part.count) * 5; out.append(Word(text: part, rect: CGRect(x: at, y: y, width: width, height: 8))); at += width + 3 }
            return out
        }
        var words: [Word] = line("Unit 12", 54, 700) + line("32/238 Thomas Plains", 54, 688) + line("Lake Gregory QLD 4000", 54, 676)
        words += line("Hillcrest, 694 Barnett Center", 54, 600) + line("Declanchester", 54, 588) + line("RM3V 4XB", 54, 576)
        words += line("Level 2, 544 Andrew Valley", 558, 500, right: true) + line("North Calebshire, FM 48299", 558, 488, right: true)
        words += line("Lives at 405 Johnson Burgs, Port Jeffrey W7 2AB since May", 54, 400)
        words += line("PO Box 3596", 54, 312) + line("Smithstad, CT 88796", 54, 300)
        words += line("Model X5 2AB", 54, 200)
        words += line("RESIDENTIAL ADDRESS", 300, 124) + line("77 Pine Rd", 300, 112) + line("Austin, TX 78701", 300, 100)
        let found = Set(Engine.cityLines([], in: PageContent(index: 0, size: CGSize(width: 612, height: 792), words: [.textLayer: words])).map(\.text))
        XCTAssertEqual(found, ["Unit 12", "32/238 Thomas Plains", "Lake Gregory QLD 4000", "Hillcrest, 694 Barnett Center", "Declanchester", "RM3V 4XB",
                               "Level 2, 544 Andrew Valley", "North Calebshire, FM 48299", "405 Johnson Burgs, Port Jeffrey W7 2AB", "PO Box 3596", "Smithstad, CT 88796",
                               "77 Pine Rd", "Austin, TX 78701"])
    }

    func testADateIsADateOfBirthWhenItsLabelSaysSo() {
        func line(_ t: String, _ x: CGFloat, _ y: CGFloat) -> [Word] {
            var out: [Word] = [], at = x
            for part in t.split(separator: " ").map(String.init) { let width = CGFloat(part.count) * 5; out.append(Word(text: part, rect: CGRect(x: at, y: y, width: width, height: 8))); at += width + 3 }
            return out
        }
        var words: [Word] = line("Date of birth: 1994-05-23", 54, 700) + line("Value date: 2026-02-21", 320, 700)
        words += line("I, Jessica Patton, born on 23 May 1994, say:", 54, 660)
        words += line("May 23, 1994", 57, 620) + line("Mar 25, 1984", 320, 620) + line("Date of birth", 54, 606) + line("Date of birth", 317, 606)
        words += line("Signed on 4 March 2026 at Leeds", 54, 560)
        let found = Set(Engine.bornDates([], in: PageContent(index: 0, size: CGSize(width: 612, height: 792), words: [.textLayer: words])).map(\.text))
        XCTAssertEqual(found, ["1994-05-23", "23 May 1994,", "May 23, 1994", "Mar 25, 1984"])
    }

    func testASavedBirthdayIsFoundHoweverItIsWritten() {
        let p = profile([(.dateOfBirth, "05/23/1994")])
        func found(_ words: [String]) -> Bool { !PresetDetector().detect(row: row(words.enumerated().map { ($1, CGFloat(10 + $0 * 70), 60) }), profile: CompiledProfile(p)).isEmpty }
        XCTAssertTrue(found(["DOB", "1994-05-23"]))
        XCTAssertTrue(found(["born", "May", "23,", "1994"]))
        XCTAssertTrue(found(["born", "23", "May", "1994"]))
        XCTAssertFalse(found(["due", "May", "23,", "2026"]))
        XCTAssertFalse(found(["ref", "1994-05-24"]))
        XCTAssertFalse(found(["wages", "85,199.40", "5.23"]), "the digits of the date across two amounts")
        XCTAssertFalse(found(["shares", "1,994", "0523"]))
        func scanned(_ words: [String]) -> Bool { !PresetDetector().detect(row: row(words.enumerated().map { ($1, CGFloat(10 + $0 * 70), 60) }, source: .ocr), profile: CompiledProfile(p)).isEmpty }
        XCTAssertFalse(scanned(["wages", "85,199.40", "5.2"]), "nor loosely, on a scan")
        XCTAssertFalse(scanned(["1,994,000", "23"]))
    }

    func testASurnameWrittenFirstAndTheAddresseeAboveAStreet() {
        func line(_ t: String, _ x: CGFloat, _ y: CGFloat) -> [Word] {
            var out: [Word] = [], at = x
            for part in t.split(separator: " ").map(String.init) { let width = CGFloat(part.count) * 5; out.append(Word(text: part, rect: CGRect(x: at, y: y, width: width, height: 8))); at += width + 3 }
            return out
        }
        func piece(_ words: [Word], _ kind: String) -> Finding {
            let text = words.map(\.text).joined(separator: " ")
            return Finding(Part(rect: words.reduce(CGRect.null) { $0.union($1.rect) }, kind: kind, text: text, covers: text, detector: "model", line: text), page: 0)
        }
        let patient = line("Patient: Marsh, Jordan Taylor (M)", 54, 700)
        let letter = line("MR JORDAN MARSH", 54, 612) + line("12 Oak St", 54, 600) + line("Ref MARSH 1234567", 54, 560)
        let clinic = line("Rose Medical Center", 300, 612) + line("4567 E 9th Ave", 300, 600)
        let pieces = [piece(Array(patient[2...3]), "name"), piece(Array(letter[3...5]), "address"), piece(Array(clinic[3...6]), "address")]
        let found = Set(Engine.nameParts(pieces, in: PageContent(index: 0, size: CGSize(width: 612, height: 792), words: [.textLayer: patient + letter + clinic])).map(\.text))
        XCTAssertEqual(found, ["Marsh,", "JORDAN MARSH", "MARSH"])   // and the surname again where it stands alone, below
        let record = line("Patient: MARSH, MR JORDAN (01.02.1990)", 54, 500) + line("Results for Jordan Marsh Exam", 54, 480) + line("coordination of Marsh's care", 54, 460)
            + line("Name: Rose Medical Center", 54, 440) + line("the marsh birds", 54, 420) + line("Name: Phone Number", 54, 400) + line("Jordan Emergency", 300, 400)
        let more = Engine.nameParts([piece([record[7]], "name")], in: PageContent(index: 0, size: CGSize(width: 612, height: 792), words: [.textLayer: record])).map(\.text)
        XCTAssertEqual(more.sorted(), ["JORDAN", "Jordan", "MARSH,", "Marsh", "Marsh's"])   // not "Emergency", "Phone Number" or "Rose Medical Center"
        // a state on its own places nobody; with the rest of an address it stays hidden
        var all = [piece(line("CA", 400, 300), "address"), piece(line("NSW", 54, 200), "address"), piece(line("12 Oak St Manly", 54, 212), "address")]
        Engine.dropLoneRegions(&all)
        XCTAssertEqual(all.map(\.text), ["NSW", "12 Oak St Manly"])
    }

    func testFlightCitiesAndStatementReferencesAreNotIdentity() {
        func found(_ text: String, _ kind: String, x: CGFloat, y: CGFloat, line: String = "") -> Finding {
            Finding(Part(rect: CGRect(x: x, y: y, width: 60, height: 10), kind: kind, text: text, covers: text, detector: "gliner2-pii", line: line), page: 0)
        }
        // one city with its airport, nothing of an address near it
        var flights = [found("Denver DEN", "address", x: 100, y: 700), found("12 Oak St", "address", x: 100, y: 300), found("Manly", "address", x: 100, y: 288)]
        Engine.dropLoneRegions(&flights)
        XCTAssertEqual(flights.map(\.text), ["12 Oak St", "Manly"], "a town under its street stays")
        // one town alone is kept; a page of them is a timetable
        var one = [found("Springfield", "address", x: 100, y: 700)]
        Engine.dropLoneRegions(&one)
        XCTAssertEqual(one.count, 1)
        var many = ["Tokyo", "Dublin", "Sydney", "Auckland"].enumerated().map { found($1, "address", x: 100 + CGFloat($0) * 120, y: 700 - CGFloat($0) * 60) }
        Engine.dropLoneRegions(&many)
        XCTAssertTrue(many.isEmpty)
        // a reference against every line of a statement, but not two real account numbers
        var refs = (0..<8).map { found("13527968\($0)6", $0 % 2 == 0 ? "account" : "card", x: 300, y: 700 - CGFloat($0) * 14, line: "02/10 WOODLANDS GROCER 13527968\($0)6 45.10") }
        refs += [found("038252642", "account", x: 120, y: 200, line: "Account 038252642"), found("118252643", "account", x: 120, y: 186, line: "Savings 118252643")]
        Engine.dropReferenceColumns(&refs)
        XCTAssertEqual(refs.map(\.text), ["038252642", "118252643"])
        // the number that names a security, under its heading
        var held = [found("037833100", "account", x: 300, y: 600), found("038252642", "account", x: 100, y: 600)]
        let statement = PageContent(index: 0, size: CGSize(width: 612, height: 792), words: [.textLayer: [Word(text: "CUSIP", rect: CGRect(x: 300, y: 640, width: 34, height: 10))]])
        Engine.dropReferenceColumns(&held, in: statement)
        XCTAssertEqual(held.map(\.text), ["038252642"])
    }

    func testAustralianMobileNumbersAndOtherBuiltInShapes() {
        func kinds(_ words: [String]) -> [String] {
            PatternDetector().detect(row: row(words.enumerated().map { ($1, CGFloat(10 + $0 * 70), 60) }), profile: CompiledProfile(profile([]))).map(\.kind)
        }
        XCTAssertEqual(kinds(["Mobile", "0412345678"]), ["phone"])
        XCTAssertEqual(kinds(["Mobile", "0412", "345", "678"]), ["phone"])
        XCTAssertEqual(kinds(["Call", "+61", "412", "345", "678"]), ["phone"])
        XCTAssertEqual(kinds(["Total", "10412345678"]), [])
        XCTAssertEqual(kinds(["Ph", "(303)555-0142"]), ["phone"])
        XCTAssertEqual(kinds(["NI", "QQ", "12", "34", "56", "C"]), ["ssn"])
        XCTAssertEqual(kinds(["SSN", "***_**-8670"]), ["ssn"])
        XCTAssertEqual(kinds(["Case", "9:25-cv-85421"]), ["account"])
    }

    func testOnlyAnInitialOrAStateRidesAlongWithASavedDetail() {
        let p = profile([(.name, "Jessica Patton"), (.address, "802 Butler Shoal, Donnahaven, MN 34679"), (.dateOfBirth, "03/04/1990")])
        func hidden(_ words: [String]) -> [String] {
            PresetDetector().detect(row: row(words.enumerated().map { ($1, CGFloat(10 + $0 * 40), 36) }), profile: CompiledProfile(p)).map(\.text)
        }
        XCTAssertFalse(hidden(["name", "of", "Jessica", "Patton", "to", "pay"]).contains { ["of", "to"].contains($0) })
        XCTAssertTrue(hidden(["Jessica", "L.", "Patton"]).contains("L."))
        XCTAssertFalse(hidden(["SWORN", "at", "Donnahaven", "on", "Monday"]).contains { ["at", "on"].contains($0) })
        XCTAssertTrue(hidden(["Donnahaven,", "MN", "34679"]).contains("MN"))
        XCTAssertFalse(hidden(["born", "03/04/1990", "as", "stated"]).contains("as"))
    }
}
