import Foundation
import Testing
import AgwebCore

private let page = """
- navigation "Main" [ref=e1]
  - link "Home" [ref=e2]
- main [ref=e3]
  - form [ref=e4]
    - textbox "Email" [ref=e5]
    - button "Save" [ref=e6]
"""

@Test func diffShowsChangesUnderTheirParents() throws {
    let after = page.replacingOccurrences(of: "    - button \"Save\" [ref=e6]", with: "    - button \"Saving\" [ref=e6] [disabled]\n    - text: \"Saved\"")
    let diff = try #require(Snapshot.diff(from: page, to: after))
    #expect(diff == """
          - main [ref=e3]
            - form [ref=e4]
        -     - button "Save" [ref=e6]
        +     - button "Saving" [ref=e6] [disabled]
        +     - text: "Saved"
        """)
}

@Test func diffOfTheSameTreeIsNil() {
    #expect(Snapshot.diff(from: page, to: page) == nil)
}

@Test func anEmptiedPageShowsOnlyRemovals() throws {
    let diff = try #require(Snapshot.diff(from: "- link \"Home\" [ref=e2]", to: ""))
    #expect(diff == "- - link \"Home\" [ref=e2]")
}

@Test func aFilledPageShowsOnlyAdditions() throws {
    #expect(try #require(Snapshot.diff(from: "", to: "- link \"Home\" [ref=e2]")) == "+ - link \"Home\" [ref=e2]")
}

@Test func findKeepsTheEnclosingLines() throws {
    let found = try #require(Snapshot.find("save", in: page, max: 20))
    #expect(found.matches == 1)
    #expect(found.tree == """
        - main [ref=e3]
          - form [ref=e4]
            - button "Save" [ref=e6]
        """)
}

@Test func findShowsWhatFollowsInTheSameContainer() throws {
    let found = try #require(Snapshot.find("email", in: page + "\n- contentinfo [ref=e7]", max: 20))
    #expect(found.tree == """
        - main [ref=e3]
          - form [ref=e4]
            - textbox "Email" [ref=e5]
            - button "Save" [ref=e6]
        """)
    let operations = (0..<3).map { "- heading \"GET /op\($0)\" [ref=e\($0)0]\n  - textbox [ref=e\($0)1]\n- button \"TRY\" [ref=e\($0)2]" }.joined(separator: "\n")
    let one = try #require(Snapshot.find("/op1", in: operations, max: 20, after: 2))
    #expect(one.tree == "- heading \"GET /op1\" [ref=e10]\n  - textbox [ref=e11]\n- button \"TRY\" [ref=e12]")
}

@Test func findCapsItsMatches() throws {
    let found = try #require(Snapshot.find("ref=e", in: page, max: 2))
    #expect(found.matches == 6)
    #expect(found.tree.hasSuffix("- (4 more; --max-results to see them)"))
    #expect(Snapshot.find("nothing", in: page, max: 2) == nil)
}

@Test func removedLinesSitUnderTheirOldParents() throws {
    let after = page.replacingOccurrences(of: "  - form [ref=e4]\n    - textbox \"Email\" [ref=e5]\n    - button \"Save\" [ref=e6]", with: "  - text: \"Sent\"")
    let diff = try #require(Snapshot.diff(from: page, to: after))
    #expect(diff == """
          - main [ref=e3]
        -   - form [ref=e4]
        -     - textbox "Email" [ref=e5]
        -     - button "Save" [ref=e6]
        +   - text: "Sent"
        """)
}

@Test func focusMovingIsNoChange() {
    let focused = page.replacingOccurrences(of: "[ref=e5]", with: "[ref=e5] [focused]")
    #expect(Snapshot.diff(from: page, to: focused) == nil)
}

@Test func refLabelsComeFromRoleAndNameOnly() {
    func label(_ line: String) -> String? { Snapshot.refLabel(Substring(line)).map { "\($0.label) \($0.ref)" } }
    #expect(label("    - button \"Save\" [ref=e6]") == "button \"Save\" e6")
    #expect(label("- main [ref=e3]") == "main e3")
    #expect(label("  - heading \"Title\" [level=2] [ref=e9] [focused]") == "heading \"Title\" e9")
    #expect(label("- textbox \"Email\" [value=\"me@x.io\"] [ref=e5]") == "textbox \"Email\" e5")
    #expect(label("- textbox \"Pass\" [value=<hidden>] [ref=e7]") == "textbox \"Pass\" e7")
    #expect(label("- checkbox \"A\" [checked] [disabled] [ref=e12]") == "checkbox \"A\" e12")
    // Quoted text can't claim a ref: an escaped quote stays inside the name, a value's "[ref=e3]" is skipped.
    #expect(label("- link \"say \\\"hi\\\" [ref=e3]\" [ref=e4]") == "link \"say \\\"hi\\\" [ref=e3]\" e4")
    #expect(label("- textbox [value=\"x [ref=e3]\"] [ref=e8]") == "textbox e8")
    #expect(label("- text: \"Saved [ref=e3]\"") == nil)
    #expect(label("- option \"One\" [selected]") == nil)
    #expect(label("- button \"unterminated [ref=e3]") == nil)
}

@Test func findFoldsCaseBeyondASCII() throws {
    let tree = "- heading \"Straße\" [ref=e1]\n- heading \"ΟΔΟΣ\" [ref=e2]\n- link \"File\" [ref=e3]"
    #expect(try #require(Snapshot.find("STRASSE", in: tree, max: 20)).tree.contains("e1"))
    #expect(try #require(Snapshot.find("strasse", in: tree, max: 20)).tree.contains("e1"))
    #expect(try #require(Snapshot.find("οδος", in: tree, max: 20)).tree.contains("e2"))
    #expect(try #require(Snapshot.find("file", in: tree, max: 20)).tree.contains("e3"))
}

@Test func findTakesLettersForTheSameWhereFoundationDoes() throws {
    let tree = "- link \"Ёлка СЪЕШЬ\" [ref=e1]\n- link \"Άννα ΟΔΟΣ\" [ref=e2]\n- link \"CAFÉ — №5\" [ref=e3]\n- link \"Cafe\u{301}\" [ref=e4]"
    for (query, ref) in [("ёлка съешь", "e1"), ("άννα οδος", "e2"), ("άννα οδοσ", "e2"), ("café — №5", "e3"), ("cafe\u{301}\"", "e4")] {
        #expect(try #require(Snapshot.find(query, in: tree, max: 20)).tree.contains(ref), "\(query)")
    }
    // Every character searched by its bytes, and those near them left to Foundation, against its answer: each searched as it
    // is and in its other cases, in each character its case could be mistaken for.
    var wrong: [String] = []
    for value in Array(UInt32(0x21)...0x7E) + Array(0xA0...0x52F) + Array(0x1C80...0x1C88) + Array(0x2010...0x2027) + Array(0x20A0...0x20BF) + [0x2116, 0x2126, 0x212A, 0x212B] {
        guard let scalar = Unicode.Scalar(value) else { continue }
        let text = String(Character(scalar))
        for query in Set([text, text.uppercased(), text.lowercased(), text.folding(options: .caseInsensitive, locale: nil)]) {
            for other in [0, 1, -1, 32, -32, 37, -37, 63, -63, 80, -80].compactMap({ UInt32(exactly: Int(value) + $0).flatMap(Unicode.Scalar.init) }) where other != "\n" {
                let line = "x\(Character(other))y"
                if (Snapshot.find(query, in: line, max: 1) != nil) != (line.range(of: query, options: .caseInsensitive) != nil) { wrong.append("\(query) in \(line)") }
            }
        }
    }
    #expect(wrong.isEmpty, "\(wrong.prefix(10))")
}

@Test func sameControlTellsAChangingControlFromAnotherInItsPlace() {
    #expect(Snapshot.sameControl(#"button "Like (5)""#, #"button "Like (6)""#))
    #expect(Snapshot.sameControl(#"button "99""#, #"button "100""#))
    #expect(Snapshot.sameControl(#"button "Save""#, #"button "Saving…""#))
    #expect(Snapshot.sameControl(#"button "保存""#, #"button "保存中""#))
    #expect(Snapshot.sameControl(#"button "Show more""#, #"button "Show less""#))
    #expect(Snapshot.sameControl(#"button"#, #"button "Close""#))
    #expect(!Snapshot.sameControl(#"button "Goplay_arrow""#, #"button "Create a new CCR""#))
    #expect(!Snapshot.sameControl(#"button "Play""#, #"button "Pause""#))
    #expect(!Snapshot.sameControl(#"button "Next""#, #"link "Next""#))
    #expect(!Snapshot.sameControl(#"button "Go""#, #"button "Category""#))
    #expect(!Snapshot.sameControl(#"button "Back to list""#, #"button "Add to cart""#))
    #expect(Snapshot.sameControl(#"button "Follow""#, #"button "Unfollow""#))
}

@Test func findShowsAMatchedLineWholeOrAroundTheMatchAndCutsItsContext() throws {
    let long = String(repeating: "lorem ipsum ", count: 400) + "the AI Provider clause" + String(repeating: " dolor sit", count: 300)
    let section = "a section heading that runs on and on " + String(repeating: "x", count: 200)
    let page = "- region \(try String(decoding: JSONEncoder().encode(section), as: UTF8.self)) [ref=e1]:\n  - text: \(try String(decoding: JSONEncoder().encode(long), as: UTF8.self))\n  - text: \"short https://a.b/c\""
    let found = try #require(Snapshot.find("ai provider", in: page, max: 20))
    let lines = found.tree.split(separator: "\n")
    // The line that places it: cut at 120, as a snapshot's.
    #expect(lines[0].contains("…\" [ref=e1]"))
    #expect(lines[0].count < 160)
    // The match: 1000 characters around it, and where they sit.
    #expect(lines[1].contains("the AI Provider clause"))
    #expect(lines[1].contains("of \(long.count))"))
    #expect(lines[1].count < 1100)
    // The note follows the ref, so the line's ref still reads.
    let link = "- link \(try String(decoding: JSONEncoder().encode(long), as: UTF8.self)) [ref=e9]"
    let windowed = try #require(Snapshot.find("ai provider", in: link, max: 20)).tree
    #expect(windowed.hasSuffix(" of \(long.count))"))
    #expect(Snapshot.refLabel(Substring(windowed))?.ref == "e9")
    // A short line keeps its slashes and stays as it was.
    #expect(Snapshot.find("short", in: page, max: 20)?.tree.contains("\"short https://a.b/c\"") == true)
}

@Test func findCountsACutCellAndItsTextOnce() throws {
    let page = "- cell \"dolor sit amet…\" [ref=e1]:\n  - text: \"dolor sit amet and the rest of it\""
    let found = try #require(Snapshot.find("dolor", in: page, max: 20))
    #expect(found.matches == 1)
    #expect(found.tree.contains("[ref=e1]") && found.tree.contains("and the rest of it"))
}

@Test func scopeRefIsTheContainersRef() {
    #expect(PageScripts.scopeRef("e12 >> role=textbox") == "e12")
    #expect(PageScripts.scopeRef(" e3>>input") == "e3")
    #expect(PageScripts.scopeRef("e12") == nil)
    #expect(PageScripts.scopeRef("#op >> e12") == nil)
    #expect(PageScripts.scopeRef("e12 >> nth=0") == nil)
}
