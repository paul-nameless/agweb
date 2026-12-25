import Foundation
/// Snapshot text, pruned: what changed since the last one, or the lines matching a search. Either way each line
/// comes with the lines above it that place it in the tree, so the agent needs no full snapshot to act on it.
public enum Snapshot {
    private static func depth(_ line: Substring) -> Int { line.prefix { $0 == " " }.count / 2 }

    /// Each line's parent, the line enclosing it, in one pass. Walking back from every changed line over all its
    /// siblings, the diff of a replaced 2000-line list took 0.5 s, and 1.3 s for one ten levels deep.
    private static func parents(_ lines: [Substring]) -> [Int?] {
        var chain: [(depth: Int, index: Int)] = []
        return lines.indices.map { index in
            let level = depth(lines[index])
            while let last = chain.last, last.depth >= level { chain.removeLast() }
            defer { chain.append((level, index)) }
            return chain.last?.index
        }
    }

    /// `+ ` added and `- ` removed lines, each under the unchanged lines enclosing it (indented by two); nil when
    /// nothing changed. Focus moving is left out: every click moves it.
    public static func diff(from old: String, to new: String) -> String? {
        func lines(_ tree: String) -> [Substring] {
            // An empty tree has no lines, not one empty line.
            tree.isEmpty ? [] : Output.lines(tree.replacingOccurrences(of: " [focused]", with: ""))
        }
        let before = lines(old), after = lines(new)
        // `difference` takes the square of the changes, so it gets only the lines both trees have; any other (refs make
        // nearly every line unique) is a change as it stands. A list sorted another way still costs the square.
        let had = Set(before), has = Set(after)
        let was = before.indices.filter { has.contains(before[$0]) }, now = after.indices.filter { had.contains(after[$0]) }
        var removed = Set(before.indices).subtracting(was), inserted = Set(after.indices).subtracting(now)
        for change in now.map({ after[$0] }).difference(from: was.map { before[$0] }) {
            switch change {
            case .remove(let offset, _, _): removed.insert(was[offset])
            case .insert(let offset, _, _): inserted.insert(now[offset])
            }
        }
        guard !removed.isEmpty || !inserted.isEmpty else { return nil }
        var oldParents = parents(before), newParents = parents(after)
        var out: [String] = [], shown = Set<Substring>()
        // A removed line's parents come from the old tree, an added one's from the new; neither from changed lines.
        // Each link up is followed once: past a line met before, everything is shown already or changed.
        func context(_ index: Int, _ parents: inout [Int?], in tree: [Substring], changed: Set<Int>) {
            var chain: [Int] = [], line = index
            while let parent = parents[line] {
                chain.append(parent)
                parents[line] = nil
                line = parent
            }
            for k in chain.reversed() where !changed.contains(k) && !shown.contains(tree[k]) {
                out.append("  " + tree[k])
                shown.insert(tree[k])
            }
        }
        var i = 0, j = 0
        while i < before.count || j < after.count {
            if i < before.count, removed.contains(i) {
                context(i, &oldParents, in: before, changed: removed)
                out.append("- " + before[i])
                i += 1
            } else if j < after.count, inserted.contains(j) {
                context(j, &newParents, in: after, changed: inserted)
                out.append("+ " + after[j])
                j += 1
            } else {
                i += 1
                j += 1
            }
        }
        return out.joined(separator: "\n")
    }

    /// Whether two of a ref's labels (`button "Save"`) look like one control changing rather than another one put in
    /// its element: the same role, and names alike. A count changing ("Like (5)", "99" to "100"), case, one name holding
    /// the other ("保存" to "保存中", "Follow" to "Unfollow"), a shared word of three letters or more, or the same first
    /// three letters ("Save" to "Saving…") pass; an empty name (an icon) can't be told. "Delete item 3" refilled as
    /// "Delete item 4" slips through.
    public static func sameControl(_ was: Substring, _ now: Substring) -> Bool {
        func split(_ label: Substring) -> (role: Substring, name: String) {
            guard let space = label.firstIndex(of: " ") else { return (label, "") }
            let quoted = label[label.index(after: space)...]
            let name = (try? JSONDecoder().decode(String.self, from: Data(quoted.utf8))) ?? String(quoted)
            return (label[..<space], name.lowercased())
        }
        let (a, b) = (split(was), split(now))
        guard a.role == b.role else { return false }
        let (x, y) = (a.name, b.name)
        if x.isEmpty || y.isEmpty || x == y { return true }
        // One holding the other: from three letters, or any CJK ("保存" to "保存中"), as "Go" sits in "Category".
        let (short, long) = x.count <= y.count ? (x, y) : (y, x)
        if long.contains(short), short.count >= 3 || short.unicodeScalars.contains(where: { $0.value >= 0x2E80 }) { return true }
        let noDigits = { (s: String) in s.filter { !$0.isNumber } }
        if noDigits(x) == noDigits(y) { return true }
        // Not the small words every label shares ("Back to list", "Add to cart").
        let common: Set<Substring> = ["the", "and", "for", "new", "you", "your", "with", "from", "this", "that", "all", "not", "our", "are"]
        let words = { (s: String) in Set(s.split { !$0.isLetter && !$0.isNumber }.filter { $0.count >= 3 && !common.contains($0) }) }
        if !words(x).isDisjoint(with: words(y)) { return true }
        return x.count >= 3 && y.count >= 3 && x.prefix(3) == y.prefix(3)
    }

    /// The role and name a snapshot line gives its ref ("button \"Save\"", "e12"); nil for a line without a ref.
    /// Quoted names and values are skipped whole, so page text quoting "[ref=e3]" can't claim e3. A scanner, not a
    /// Regex: a 50,000-line snapshot took 9 s through Swift's Regex.
    public static func refLabel(_ line: Substring) -> (label: Substring, ref: Substring)? {
        let bytes = line.utf8
        var i = bytes.startIndex
        func at(_ text: String) -> Bool {
            var k = i
            for byte in text.utf8 {
                guard k < bytes.endIndex, bytes[k] == byte else { return false }
                k = bytes.index(after: k)
            }
            i = k
            return true
        }
        func lower(_ byte: UInt8) -> Bool { (UInt8(ascii: "a")...UInt8(ascii: "z")).contains(byte) }
        func digits() -> Bool {
            let start = i
            while i < bytes.endIndex, (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(bytes[i]) { i = bytes.index(after: i) }
            return i > start
        }
        // A JSON string from its opening quote, escapes included.
        func quoted() -> Bool {
            guard at("\"") else { return false }
            while i < bytes.endIndex {
                let byte = bytes[i]
                i = bytes.index(after: i)
                if byte == UInt8(ascii: "\\") {
                    guard i < bytes.endIndex else { return false }
                    i = bytes.index(after: i)
                } else if byte == UInt8(ascii: "\"") {
                    return true
                }
            }
            return false
        }
        while i < bytes.endIndex, bytes[i] == UInt8(ascii: " ") { i = bytes.index(after: i) }
        guard at("- ") else { return nil }
        let start = i
        while i < bytes.endIndex, lower(bytes[i]) || bytes[i] == UInt8(ascii: "-") { i = bytes.index(after: i) }
        guard i > start else { return nil }
        var end = i
        let afterRole = i
        if !(at(" ") && quoted()) { i = afterRole } else { end = i }
        while at(" [") {
            if at("ref=e") {
                let ref = bytes.index(i, offsetBy: -1)
                guard digits() else { return nil }
                let refEnd = i
                guard at("]") else { return nil }
                return (Substring(line[start..<end]), Substring(line[ref..<refEnd]))
            }
            if at("value=") {
                guard at("<hidden>") || quoted() else { return nil }
            } else {
                let name = i
                while i < bytes.endIndex, lower(bytes[i]) { i = bytes.index(after: i) }
                guard i > name else { return nil }
                if at("=") { guard digits() else { return nil } }
            }
            guard at("]") else { return nil }
        }
        return nil
    }

    /// The lines containing `query` (any case) as a pruned tree: each with the lines enclosing it and up to `after`
    /// lines that follow it in the same container (a heading's form fields and buttons); nil when none match.
    public static func find(_ query: String, in tree: String, max: Int, after: Int = 10) -> (tree: String, matches: Int)? {
        let lines = Output.lines(tree)
        // ASCII query, ASCII line: the tree lowercased once and searched with the standard library, where Foundation's
        // case-insensitive range(of:) on every line took 0.8 s over 165,000 lines (lowercasing keeps every line break, so
        // the line numbers agree). Anything else keeps Foundation's full case folding: strasse finds Straße, οδος ΟΔΟΣ.
        let ascii = query.allSatisfy(\.isASCII), needle = query.lowercased()
        let lowered = ascii ? Output.lines(tree.lowercased()) : []
        let hits = lines.indices.filter { index in
            ascii && lines[index].utf8.allSatisfy({ $0 < 128 }) ? lowered[index].contains(needle)
                : lines[index].range(of: query, options: .caseInsensitive) != nil
        }
        // A cut cell or link whose own text line, right below it, matches too counts once, as that line: it holds the
        // text whole, and the cell's line still shows as its context.
        let hit = Set(hits)
        let matching = hits.filter { index in
            let next = index + 1
            return !(next < lines.count && hit.contains(next) && depth(lines[next]) > depth(lines[index])
                     && lines[next].drop(while: { $0 == " " }).hasPrefix("- text: "))
        }
        guard !matching.isEmpty else { return nil }
        let shown = matching.prefix(Swift.max(max, 1)), wanted = Set(shown)
        // One pass with the chain of enclosing lines: walking back from each match took 39 s for 1500 matches.
        var keep = Set<Int>(), chain: [(depth: Int, index: Int)] = []
        for index in lines.indices where index <= shown.last! {
            let level = depth(lines[index])
            while let last = chain.last, last.depth >= level { chain.removeLast() }
            if wanted.contains(index) { keep.formUnion(chain.map(\.index)) }
            chain.append((level, index))
        }
        for index in shown {
            let level = depth(lines[index])
            keep.insert(index)
            var k = index + 1
            while k < lines.count, k - index <= after, depth(lines[k]) >= level {
                keep.insert(k)
                k += 1
            }
        }
        // The tree holds whole texts, so a phrase deep in a long paragraph is found: a match prints whole up to 1000
        // characters, a longer one around the match; the lines that place it are cut at 120, as a snapshot's are.
        var out = keep.sorted().map { wanted.contains($0) ? window(lines[$0], query) : cut(lines[$0], to: 120) }
        if matching.count > max { out.append("- (\(matching.count - max) more; --max-results to see them)") }
        return (out.joined(separator: "\n"), matching.count)
    }

    /// Each quoted text in the line (a name, a text, a value) cut to `limit` characters, ending in "…" as the page
    /// script cuts a snapshot's.
    static func cut(_ line: Substring, to limit: Int) -> String {
        mapQuoted(line, limit: limit) { text in text.count > limit ? (String(text.prefix(limit - 1)) + "…", nil) : nil }
    }

    /// A matched line: each quoted text over 1000 characters shows the 1000 around the query's first match in it (or
    /// its start), with where that sits in the whole: `(characters 4501–5500 of 52000; 3 more matches in it)`.
    static func window(_ line: Substring, _ query: String, size: Int = 1000) -> String {
        mapQuoted(line, limit: size) { text in
            guard text.count > size else { return nil }
            let match = text.range(of: query, options: .caseInsensitive)
            let at = match.map { text.distance(from: text.startIndex, to: $0.lowerBound) } ?? 0
            let length = match.map { text.distance(from: $0.lowerBound, to: $0.upperBound) } ?? 0
            let end = min(text.count, Swift.max(at + length + (size - length) / 2, size))
            let start = Swift.max(0, end - size)
            let from = text.index(text.startIndex, offsetBy: start), to = text.index(text.startIndex, offsetBy: end)
            var more = 0
            if let match, !query.isEmpty {
                var rest = match.upperBound
                while let next = text.range(of: query, options: .caseInsensitive, range: rest..<text.endIndex) {
                    if next.lowerBound >= to || next.upperBound <= from { more += 1 }
                    rest = next.upperBound
                }
            }
            let shown = (start > 0 ? "…" : "") + text[from..<to] + (end < text.count ? "…" : "")
            return (shown, "(characters \(start + 1)–\(end) of \(text.count)" + (more > 0 ? "; \(more) more match\(more == 1 ? "" : "es") in it" : "") + ")")
        }
    }

    /// JSON.stringify's way: "/" stays as it is.
    private static let quoter = { let encoder = JSONEncoder(); encoder.outputFormatting = .withoutEscapingSlashes; return encoder }()

    /// The line with each JSON-quoted text replaced by `change`'s answer (nil keeps it); the notes it gives go at the
    /// line's end, after its ref, which `refLabel` reads right after the name. `limit`: a quoted text of that many
    /// bytes or fewer is left alone undecoded (it has no more characters than
    /// bytes). Scanned by bytes, as `refLabel`: a quote followed by a combining mark is one Character.
    private static func mapQuoted(_ line: Substring, limit: Int, _ change: (String) -> (String, String?)?) -> String {
        let bytes = line.utf8
        let quote = UInt8(ascii: "\""), backslash = UInt8(ascii: "\\")
        var out = "", notes: [String] = [], i = bytes.startIndex
        while let open = bytes[i...].firstIndex(of: quote) {
            out += line[i..<open]
            // To the closing quote, past escaped ones.
            var k = bytes.index(after: open), escaped = false
            while k < bytes.endIndex, escaped || bytes[k] != quote { escaped = !escaped && bytes[k] == backslash; k = bytes.index(after: k) }
            guard k < bytes.endIndex else { out += line[open...]; return out + notes.joined() }
            let after = bytes.index(after: k)
            let quoted = line[open..<after]
            i = after
            guard bytes.distance(from: open, to: after) - 2 > limit else {
                out += quoted
                continue
            }
            // A text JSONDecoder refuses (a lone surrogate, from a page's slice through an emoji) is cut as it stands,
            // escapes and all, rather than printed whole.
            guard let text = try? JSONDecoder().decode(String.self, from: Data(quoted.utf8)) else {
                var raw = quoted.dropFirst().dropLast().prefix(Swift.max(limit, 120))
                while raw.hasSuffix("\\") { raw = raw.dropLast() }
                out += "\"" + raw + "…\""
                continue
            }
            guard let (shown, note) = change(text), let encoded = try? quoter.encode(shown), let json = String(data: encoded, encoding: .utf8) else {
                out += quoted
                continue
            }
            out += json
            if let note { notes.append(" " + note) }
        }
        out += line[i...]
        return out + notes.joined()
    }
}
