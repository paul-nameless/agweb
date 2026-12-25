import Foundation

/// One part of a reply: the command's answer, or the Page, Tabs and Events around it. The app sends a list of them and
/// the CLI prints it as markdown, `--raw` or `--json`, as Playwright's serializer does; nothing is parsed back out of
/// text, where a page's own `### Page` heading once ended the answer.
public struct Section: Codable, Sendable, Equatable {
    /// What `--json` makes of the text, and `--raw` of a JSON string.
    public enum Format: String, Codable, Sendable {
        /// A string.
        case text
        /// A JSON value agweb made (eval's result, the clipboard): parsed; `--raw` prints a string unquoted.
        case json
        /// Bytes from elsewhere (a response body): parsed when it is JSON; `--raw` prints it as it came.
        case body
        /// agweb's own `- Key: value` lines: an object with lowercased keys, repeated keys joined by "; ".
        case fields
        /// One string per line.
        case lines
    }

    /// The markdown heading; nil prints the text alone (a bare answer like "no workspaces").
    public var title: String?
    /// The `--json` key. A `.json` section keyed "" is a whole JSON reply: its keys go to the top level.
    public var key: String
    public var text: String
    public var format: Format
    /// Page, Tabs and Events that describe the tab after the command; `--raw` prints the first section that isn't.
    public var context: Bool

    public init(_ title: String?, _ text: String, key: String? = nil, format: Format = .text, context: Bool = false) {
        self.title = title
        self.text = text
        self.format = format
        self.context = context
        self.key = key ?? title.map(Self.key(for:)) ?? "result"
    }

    public static func result(_ text: String, format: Format = .text) -> Section { Section("Result", text, format: format) }
    public static func bare(_ text: String, format: Format = .text) -> Section { Section(nil, text, format: format) }

    /// "Blocked by adblock" -> blocked_by_adblock.
    static func key(for title: String) -> String {
        title.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).joined(separator: "_")
    }
}

public enum Output {
    /// The lines of `text`, split on the newline byte: String's own split walks grapheme clusters, about 0.1 s for a
    /// 165,000-line snapshot.
    public static func lines(_ text: String) -> [Substring] {
        text.utf8.split(separator: 10, omittingEmptySubsequences: false).map { Substring($0) }
    }

    /// The reply as agents read it by default. A page's own `### Page`, `### Tabs` or `### Events` line in an answer is
    /// shown a level down, so a page can't pass for agweb's description of the tab; `--raw`, `--json` and
    /// `--filename` give the text as it came.
    public static func markdown(_ sections: [Section]) -> String {
        sections.map { section in
            let text = section.context ? section.text : demoted(section.text)
            guard let title = section.title else { return text }
            return "### \(title)\n\(text)"
        }.joined(separator: "\n")
    }

    static let contextTitles: Set = ["### Page", "### Tabs", "### Events"]

    static func demoted(_ text: String) -> String {
        // The bytes, through memmem: String's own contains compares grapheme clusters, 23 ms a megabyte of reply, and
        // utf8.contains takes 138. Every title has these bytes, so a text without them has nothing to lower; the lines
        // below decide about the rest.
        var bytes = text
        guard bytes.withUTF8({ memmem($0.baseAddress, $0.count, "### ", 4) != nil }) else { return text }
        // Split on the newline byte, so "x\r\n### Page" is caught as well. Spaces around it too (" ### Events "): a
        // reader takes that for the title as well.
        return lines(text).map { line in
            guard line.utf8.count <= 24 else { return String(line) }
            guard contextTitles.contains(line.trimmingCharacters(in: .whitespaces.union(.init(charactersIn: "\r")))),
                  let hash = line.firstIndex(of: "#") else { return String(line) }
            return line[..<hash] + "#" + line[hash...]
        }.joined(separator: "\n")
    }

    /// The command's own answer without the page around it, without the blank lines around it.
    public static func raw(_ sections: [Section]) -> String {
        guard let answer = sections.first(where: { !$0.context }) else { return "" }
        if answer.format == .json, answer.text.hasPrefix("\""), let string = try? JSONDecoder().decode(String.self, from: Data(answer.text.utf8)) {
            return string
        }
        return trimmed(answer.text)
    }

    public static func trimmed(_ text: String) -> String {
        var text = Substring(text)
        while text.first?.isNewline == true { text.removeFirst() }
        while text.last?.isNewline == true { text.removeLast() }
        return String(text)
    }

    /// What a `--raw` reply leaves out of the answer, for stderr: the Events, the Page notes and console lines, and the URL after a
    /// redirect (its note doesn't repeat it).
    public static func rawNotes(_ sections: [Section]) -> [String] {
        let redirected = sections.contains { $0.key == "events" && $0.text.contains("- redirected") }
        return sections.filter(\.context).flatMap { section in
            section.key == "events" ? section.text.split(separator: "\n")
                : section.key == "page" ? section.text.split(separator: "\n").filter {
                    $0.hasPrefix("- Note: ") || $0.hasPrefix("- Console: ") || (redirected && $0.hasPrefix("- URL: "))
                } : []
        }.map { String($0.dropFirst(2)) }
    }

    /// One JSON object: `ok`, `error` on a failure, then each section under its key; a key that comes twice (two videos)
    /// holds a list.
    public static func json(_ sections: [Section], ok: Bool, error: String? = nil) -> String {
        var object: [String: Any] = ["ok": ok]
        if let error { object["error"] = error }
        var values: [String: [Any]] = [:]
        for section in sections {
            let value = value(section)
            if section.key.isEmpty, let whole = value as? [String: Any] {
                object.merge(whole) { _, new in new }
            } else {
                values[section.key, default: []].append(value)
            }
        }
        for (key, list) in values { object[key] = list.count == 1 ? list[0] : list }
        let data = (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])) ?? Data()
        return String(decoding: data, as: UTF8.self)
    }

    private static func value(_ section: Section) -> Any {
        switch section.format {
        case .text: return section.text
        case .json, .body: return (try? JSONSerialization.jsonObject(with: Data(section.text.utf8), options: .fragmentsAllowed)) ?? section.text
        case .lines: return section.text.split(separator: "\n").map(String.init)
        case .fields:
            let pairs = section.text.split(separator: "\n").compactMap { line -> (String, String)? in
                guard line.hasPrefix("- "), let colon = line.firstIndex(of: ":") else { return nil }
                return (line[line.index(line.startIndex, offsetBy: 2)..<colon].lowercased(), line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces))
            }
            // Two notes (a reply's own and the window's or a challenge's) both reach the agent.
            return Dictionary(pairs, uniquingKeysWith: { a, b in a + "; " + b })
        }
    }

    /// `markdown` prints at most this many bytes of its answer, so one page (a feed, a huge table) can't fill an agent's context.
    public static let textLimit = 50_000

    /// A `markdown` reply's answer cut to `limit` bytes at a line break, ending with a line that says so, and a Page note
    /// for --raw's stderr; `--filename` writes it whole.
    public static func capText(_ sections: [Section], limit: Int = textLimit) -> [Section] {
        var sections = sections
        guard let i = sections.firstIndex(where: { !$0.context }), sections[i].text.utf8.count > limit else { return sections }
        let body = sections[i].text
        // The byte prefix may end inside a character: decoding turns that into U+FFFD, dropped unless a line break comes first.
        var kept = String(decoding: body.utf8.prefix(limit), as: UTF8.self)
        if let line = kept.lastIndex(of: "\n"), kept.utf8.distance(from: kept.startIndex, to: line) > limit / 2 {
            kept = String(kept[..<line])
        } else {
            while kept.last == "\u{FFFD}" { kept.removeLast() }
        }
        let kb = { (bytes: Int) in "\(max(1, Int((Double(bytes) / 1000).rounded()))) KB" }
        sections[i].text = kept.trimmingCharacters(in: .whitespacesAndNewlines)
            + "\n\n… (cut at \(kb(kept.utf8.count)) of \(kb(body.utf8.count)): markdown <ref> reads one part, --filename=page.md saves all of it)"
        let note = "markdown cut at \(kb(kept.utf8.count)) of \(kb(body.utf8.count)); --filename saves all of it"
        if let page = sections.firstIndex(where: { $0.context && $0.key == "page" }) {
            var lines = sections[page].text.components(separatedBy: "\n")
            if let n = lines.firstIndex(where: { $0.hasPrefix("- Note: ") }) { lines[n] += "; " + note } else { lines.append("- Note: " + note) }
            sections[page].text = lines.joined(separator: "\n")
        }
        return sections
    }
}
