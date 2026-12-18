import XCTest
@testable import RedactAssist

/// The model proposes types, sections and item numbers. These tests pin down what the code then allows.
final class SelectionTests: XCTestCase {
    /// One page: items 1–2 are an SSN and an account under "Account Holder", 3–5 are an SSN, an account and a name under "Account Activity".
    private var page: Outline.Page {
        var p = Outline.Page(number: 1, text: "", items: [1, 2, 3, 4, 5])
        p.sections = [1: [1, 2], 2: [3, 4, 5]]
        p.types = [1: "id number", 2: "account number", 3: "id number", 4: "account number", 5: "other party"]
        p.headings = [1: "Account Holder", 2: "Account Activity"]
        return p
    }

    func testATypeTheSectionDoesNotHaveSelectsNothing() {
        let r = Assistant.resolve(types: [], sections: [], items: [], request: "show phone numbers in account activity", page: page)
        XCTAssertTrue(r.nothing)
        XCTAssertTrue(r.picked.isEmpty, "must not fall back to the whole section")
    }

    func testEmailAddressesAreNotPostalAddresses() {
        XCTAssertEqual(Assistant.typesMentioned(in: "show email addresses"), ["email"])
        XCTAssertFalse(Assistant.typesMentioned(in: "show IP addresses").contains("address"))
        XCTAssertTrue(Assistant.typesMentioned(in: "show the addresses").contains("address"))
    }

    func testAKindNobodyCouldNameSelectsNothingNotTheWholeSection() {
        let r = Assistant.resolve(types: [], sections: [], items: [], request: "show passwords in account activity", page: page)
        XCTAssertTrue(r.nothing)
        XCTAssertTrue(r.picked.isEmpty)
    }

    func testSingleItemsStayWithinTheTypesAsked() {
        // the model answers with the right type and section, plus the number of an SSN in that section
        let r = Assistant.resolve(types: ["account number"], sections: [2], items: [3], request: "show those ones", page: page)
        XCTAssertEqual(r.picked, [4], "item 3 is an SSN and was not asked for")
    }

    func testASectionTheModelChoseStillNeedsTheKindAskedFor() {
        // "passwords" names a kind of thing nobody could resolve; the model answers with the section alone
        let r = Assistant.resolve(types: [], sections: [2], items: [], request: "show passwords in the activity part", page: page)
        XCTAssertTrue(r.picked.isEmpty, "must not uncover the whole section")
    }

    func testAskingForASectionsContentsSelectsTheSection() {
        let quoted = Assistant.resolve(types: [], sections: [2], items: [], request: "don't redact the account activity transactions", page: page)
        XCTAssertEqual(Set(quoted.picked), [3, 4, 5])
        let loose = Assistant.resolve(types: [], sections: [2], items: [], request: "don't redact the transactions", page: page)
        XCTAssertEqual(Set(loose.picked), [3, 4, 5])
    }

    func testCardholderIsNotARequestAboutCards() {
        XCTAssertFalse(Assistant.typesMentioned(in: "show cardholder names").contains("card"))
        XCTAssertTrue(Assistant.typesMentioned(in: "hide the cards").contains("card"))
        XCTAssertTrue(Assistant.typesMentioned(in: "show addresses").contains("address"))
    }

    func testItemsTheModelPickedInAQuotedSectionWinOverTheWholeSection() {
        let r = Assistant.resolve(types: [], sections: [2], items: [3], request: "show only deposits in account activity", page: page)
        XCTAssertEqual(r.picked, [3])
    }

    func testARequestIsHeldToOneHeadingAcrossPages() {
        let span = Assistant.anchorSpan("show phone numbers in account activity", pages: [[1: "Account Activity"], [1: "Phone Numbers and Account Details"]])
        XCTAssertEqual(span, 4..<6, "the later, equally long match: account activity")
        XCTAssertTrue(Assistant.anchoredSections("show phone numbers in account activity", headings: [1: "Phone Numbers and Account Details"], at: span).sections.isEmpty)
    }

    func testOneItemOfANamedTypeInASectionWinsOverAllOfThatType() {
        // "show only the first account number in account activity": the model picked item 4 of the two... there is one here, plus the SSN
        let r = Assistant.resolve(types: ["account number", "id number"], sections: [2], items: [4], request: "show only that account number in account activity", page: page)
        XCTAssertEqual(r.picked, [4])
    }

    func testPartOfASectionTheModelCouldNotPickSelectsNothing() {
        let r = Assistant.resolve(types: [], sections: [2], items: [], request: "show only deposits in account activity", page: page)
        XCTAssertTrue(r.picked.isEmpty, "deposits are some of the section, not all of it")
    }

    func testTheSectionIsTheOneAfterIn() {
        let pages: [[Int: String]] = [[1: "Account Activity"], [1: "Phone Numbers and Account Details"]]
        XCTAssertEqual(Assistant.anchorSpan("in account activity show phone numbers", pages: pages), 1..<3)
        XCTAssertEqual(Assistant.anchorSpan("show phone numbers in account activity", pages: pages), 4..<6)
    }

    func testPostalMailIsNotEmail() {
        XCTAssertFalse(Assistant.typesMentioned(in: "show the snail mail address").contains("email"))
    }

    func testASectionThatDoesNotExistSelectsNothing() {
        let r = Assistant.resolve(types: ["account number"], sections: [9], items: [], request: "show those", page: page)
        XCTAssertTrue(r.picked.isEmpty, "must not fall back to the whole page")
    }

    func testAQuotedHeadingLimitsTheChangeToThatSection() {
        let r = Assistant.resolve(types: [], sections: [1, 2], items: [1], request: "remove redactions in the account activity", page: page)
        XCTAssertEqual(Set(r.picked), [3, 4, 5])
        XCTAssertEqual(r.scope, ["Account Activity"])
    }

    func testATypeAndAHeadingTogether() {
        let r = Assistant.resolve(types: [], sections: [], items: [], request: "show the names in account activity", page: page)
        XCTAssertEqual(r.picked, [5])
    }

    func testItemNumbersThatAreNotOnThePageAreIgnored() {
        XCTAssertEqual(Assistant.resolve(types: [], sections: [], items: [4, 99, -1], request: "show that one", page: page).picked, [4])
    }

    func testExceptions() {
        XCTAssertTrue(Assistant.exceptedKinds(in: "show everything except EINs").contains("taxId"))
        XCTAssertTrue(Assistant.exceptedKinds(in: "unredact all but not the SSNs").contains("ssn"))
        XCTAssertTrue(Assistant.exceptedKinds(in: "show the phone numbers").isEmpty)
    }
}

/// Cases from the second independent review.
final class SelectionRoundTwoTests: XCTestCase {
    func testUsernamesIsNotARequestAboutNames() {
        XCTAssertFalse(Assistant.typesMentioned(in: "show usernames").contains("name"))
        XCTAssertTrue(Assistant.typesMentioned(in: "show the names").contains("name"))
    }
}
