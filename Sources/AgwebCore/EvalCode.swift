import Foundation

/// Whether an `eval` can only have read the page. Then nothing it did can still be on its way when it answers, and the reply
/// needn't wait for that (Browser.swift, "eval").
public enum EvalCode {
    /// Every function the code calls is one of the language's or the DOM's that only read, or one it defines itself, and it
    /// sets no property: any other name may be the page's own, with a timer or a fetch in it. Judged by the text, comments and
    /// most strings included, so a doubt costs the wait and not the answer.
    /// Not seen: a page's method named like a reading one (`app.test('x')`, `room.join('x')`; those a page is likely to have,
    /// `search`, `filter('new')` or `router.replace('/x')`, are told apart), a getter that acts, a tagged template. What those
    /// start at once is still waited for.
    public static func onlyReads(_ code: String) -> Bool {
        guard code.utf8.count < 20_000 else { return false }
        var code = code.trimmingCharacters(in: .whitespacesAndNewlines)
        while code.hasSuffix(";") { code.removeLast() }
        // `(() => { … })()`: the function it calls is right there.
        if code.hasSuffix(")()"), matches(calledAtOnce, code as NSString) { code.removeLast(2) }
        // A selector's `:not(…)` calls nothing, and its `[a=b]` sets nothing.
        let text = selector.stringByReplacingMatches(in: code, range: NSRange(location: 0, length: (code as NSString).length), withTemplate: "$1''") as NSString
        if matches(namelessCallOrSet, text) || matches(router, text) { return false }
        // Only a name, `app.save`: eval calls the function its code gives.
        if matches(reference, text), !matches(builtIn, text) { return false }
        let own = Set(groups(functions, text).joined()), collections = Set(groups(made, text).joined())
        // `links.forEach(app.open)`, `grid.filter('new')`: what an array's method is given must be a function seen here.
        guard groups(callbacks, text).allSatisfy({ $0[1].isEmpty && ($0[0].isEmpty || own.contains($0[0]) || converting.contains($0[0])) }) else { return false }
        return groups(calls, text).allSatisfy { call in
            let (receiver, dot, name) = (call[0], call[1], call[2])
            if dot.isEmpty || windows.contains(receiver) { return bare.contains(name) || converting.contains(name) || own.contains(name) }
            return methods.contains(name) || collecting.contains(name) && collections.contains(receiver)
        }
    }

    private static func words(_ text: String) -> Set<String> { Set(text.split(whereSeparator: \.isWhitespace).map(String.init)) }
    /// Called through one of these, a page's own function is as bare as without.
    private static let windows = words("window self globalThis top parent frames defaultView contentWindow")
    private static let converting = words("String Number Boolean parseInt parseFloat")
    private static let bare = words("""
        if for while switch catch return typeof await async function of in new void do else throw case yield
        Array Object Set Map Date RegExp URL URLSearchParams Error isNaN isFinite getComputedStyle getSelection matchMedia
        encodeURIComponent decodeURIComponent atob btoa
        """)
    /// These change only what the code made itself.
    private static let collecting = words("push unshift pop shift splice add set get delete clear")
    private static let methods = words("""
        querySelector querySelectorAll getElementById getElementsByClassName getElementsByTagName getElementsByName closest matches contains
        getAttribute getAttributeNames hasAttribute hasAttributes getBoundingClientRect getClientRects getPropertyValue
        getItem elementFromPoint elementsFromPoint getEntries getEntriesByType getEntriesByName getRootNode checkVisibility now
        map filter forEach reduce reduceRight find findIndex findLast findLastIndex some every flat flatMap slice concat join sort reverse
        includes indexOf lastIndexOf at keys values entries fromEntries from isArray has hasOwn hasOwnProperty getOwnPropertyNames
        split trim trimStart trimEnd replace replaceAll match matchAll test exec startsWith endsWith toLowerCase toUpperCase
        substring substr charAt charCodeAt codePointAt padStart padEnd repeat localeCompare normalize
        isInteger toString toFixed toPrecision toLocaleString toISOString toLocaleDateString toLocaleTimeString getTime toJSON
        stringify parse round floor ceil trunc abs min max pow sqrt sign hypot
        """)

    private static func regex(_ pattern: String) -> NSRegularExpression { try! NSRegularExpression(pattern: pattern) }
    private static let calledAtOnce = regex(#"^\((async\s*)?(\(\s*\)\s*=>|function\b)"#)
    private static let selector = regex(#"(\.\s*(?:querySelector(?:All)?|closest|matches)\s*\(\s*)(?:'[^'\\\n]*'|"[^"\\\n]*"|`[^`\\$\n]*`)"#)
    /// `x[i](…)` and `(f)(…)` have no name to judge; `el.value = …` may run a setter, and `location = …` leaves.
    private static let namelessCallOrSet = regex(#"[\])]\s*(\?\.\s*)?\(|(\.\s*[\w$]+|\]|\blocation)\s*([-+*/%&|^?]{0,3}=(?![=>])|\+\+|--)"#)
    /// `location.replace(…)`, and `nav.replace('/x')` or `('/x', {…})`: a string's takes two, neither an object.
    private static let router = regex(#"\b(?:location|history|router)\s*\??\.\s*replace\b|\.\s*replace(?:All)?\s*(?:\?\.\s*)?\(\s*(?:\{|[^(),]*(?:\)|,\s*\{))"#)
    private static let reference = regex(#"^[\w$.?\[\]'"]+$"#)
    private static let builtIn = regex(#"^(window\.)?(document|location|navigator|screen|performance|history|origin|scroll[XY]|inner(Width|Height)|devicePixelRatio)\b|^['"\d]|^(true|false|null|undefined)$"#)
    private static let functions = regex(#"\bfunction\s*\*?\s*([\w$]+)|\b(?:const|let|var)\s+([\w$]+)\s*=\s*(?:async\b\s*)?(?:function\b|\([^()]*\)\s*=>|[\w$]+\s*=>)"#)
    private static let made = regex(#"(?<![\w$])([\w$]+)\s*=\s*(?:\[|new\s+(?:Set|Map|WeakSet|WeakMap|Array|URLSearchParams)\b)"#)
    /// The name an array's method is given, or the start of anything else that isn't a function or nothing.
    private static let callbacks = regex(#"\.\s*(?:map|filter|forEach|reduce|reduceRight|find|findIndex|findLast|findLastIndex|some|every|flatMap|sort)\s*(?:\?\.\s*)?\(\s*(?:(?=\)|function\b|async\b|\([^()]*\)\s*=>|[\w$]+\s*=>)|([\w$]+)\s*(?=[,)])|(\S))"#)
    /// What is before the dot, if it is a name, the dot (not a spread's), and the function's name.
    private static let calls = regex(#"(?:(?<![\w$])([\w$]+)\s*)?((?<!\.)\??\.)?\s*(?<![\w$])([\w$]+)\s*(?:\?\.\s*)?\("#)
    private static func matches(_ regex: NSRegularExpression, _ text: NSString) -> Bool {
        regex.firstMatch(in: text as String, range: NSRange(location: 0, length: text.length)) != nil
    }
    /// Each match's groups, "" for one that took no part.
    private static func groups(_ regex: NSRegularExpression, _ text: NSString) -> [[String]] {
        regex.matches(in: text as String, range: NSRange(location: 0, length: text.length)).map { match in
            (1..<match.numberOfRanges).map { match.range(at: $0).location == NSNotFound ? "" : text.substring(with: match.range(at: $0)) }
        }
    }
}
