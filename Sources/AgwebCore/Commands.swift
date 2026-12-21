public enum Commands {
    public static let all = [
        "open", "goto", "reload", "go-back", "go-forward", "history", "snapshot", "find", "markdown", "links", "click", "dblclick", "check", "uncheck", "drag",
        "hover", "mousemove", "mousedown", "mouseup", "mousewheel", "fill", "select", "type", "press", "keydown", "keyup",
        "upload", "download", "eval", "highlight", "scroll-into-view", "screenshot", "pdf", "resize", "emulate", "wait", "video-start", "video-stop",
        "console", "requests", "request", "request-headers", "request-body", "response-headers", "response-body", "route",
        "route-list", "unroute", "media", "geolocation", "cookie-list", "cookie-get", "cookie-set", "cookie-delete", "cookie-clear", "clipboard", "clipboard-set", "state-save",
        "state-load", "dialog-accept", "dialog-dismiss", "ask", "tab-list", "tab-new", "tab-select", "tab-close", "show", "close",
        "list", "close-all", "profile", "passkey", "adblock", "config", "dashboard", "install-skill", "install-cli", "update", "quit", "version",
    ]

    /// No guesses at what was meant: agents typed an unknown command 7 times in 3780, and a near spelling misled them
    /// (key -> keyup, for press). Help lists every command.
    public static func unknown(_ name: String) -> String { "unknown command '\(name)'; run agweb help" }

    /// An unknown option fails: dropped silently, `fill e3 x --sumbit` would report success and never submit.
    public static func unknownOption(_ name: String) -> String {
        "unknown option --\(name); run agweb help. Text that starts with dashes goes after --: agweb type -- --\(name)"
    }
}
