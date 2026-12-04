import Foundation
import Testing
@testable import AgwebCore

@Test func configResolvesTheNarrowestLevelItMayBeSetAt() throws {
    let adblock = try Config.key("adblock"), minutes = try Config.key("unload-minutes"), proxy = try Config.key("proxy")
    #expect(Config.resolve(adblock) == (.bool(true), .default))
    #expect(Config.resolve(adblock, global: ["adblock": .bool(false)]) == (.bool(false), .global))
    #expect(Config.resolve(adblock, profile: ["adblock": .bool(true)], global: ["adblock": .bool(false)]) == (.bool(true), .profile))
    #expect(Config.resolve(adblock, workspace: ["adblock": .bool(false)], profile: ["adblock": .bool(true)]) == (.bool(false), .workspace))
    // A level a setting doesn't have is skipped.
    #expect(Config.resolve(minutes, workspace: ["unload-minutes": .int(10)]) == (.int(30), .default))
    #expect(Config.resolve(proxy, global: ["proxy": .proxy(ProxySpec(kind: .http, host: "h", port: 1))]) == (nil, .default))
}

@Test func configParsesValuesAndNamesTheChoices() throws {
    let autoplay = try Config.key("autoplay"), days = try Config.key("close-unused-days")
    #expect(try Config.parse("on", for: autoplay) == .bool(true))
    #expect(try Config.parse("FALSE", for: autoplay) == .bool(false))
    #expect(throws: Failure.self) { try Config.parse("yes", for: autoplay) }
    #expect(try Config.parse("30", for: days) == .int(30))
    let wrong = #expect(throws: Failure.self) { try Config.parse("5", for: days) }
    #expect(wrong?.description == "close-unused-days takes 0, 1, 3, 7, 30, not 5")
    #expect(throws: Failure.self) { try Config.key("sound") }
}

@Test func configLineShowsValueLevelAndMeaningButNoPassword() throws {
    let proxy = try Config.key("proxy")
    let line = Config.line(proxy, (.proxy(ProxySpec(kind: .socks5, host: "h", port: 1080, username: "u", password: "secret")), .profile))
    #expect(line.hasPrefix("proxy                socks5://u@h:1080, password saved  profile    the profile's pages"))
    #expect(!line.contains("secret"))
    #expect(Config.line(try Config.key("unload"), (.bool(false), .workspace)).hasPrefix("unload               off      workspace  tabs keep"))
}

@Test func configFileReadsTypedValuesAndKeepsBadProxiesByName() throws {
    let data = Data(#"""
        {"global": {"adblock": false, "unload-minutes": 10, "autoplay": 1, "proxy": {"kind": "http", "host": "h", "port": 1}, "later": true},
         "profiles": {"work": {"autoplay": true, "proxy": {"kind": "socks5", "host": "h", "port": 1080}}, "bad": {"proxy": {"kind": "ftp"}}, "odd": 5}}
        """#.utf8)
    let file = try #require(ConfigFile.read(data))
    // A number isn't a toggle, a proxy isn't global, an unknown key is a later build's.
    #expect(file.global == ["adblock": .bool(false), "unload-minutes": .int(10)])
    #expect(file.profiles["work"] == ["autoplay": .bool(true), "proxy": .proxy(ProxySpec(kind: .socks5, host: "h", port: 1080))])
    // Its proxy can't be known either.
    #expect(file.unreadableProxies == ["bad", "odd"])
    #expect(ConfigFile.read(Data("{".utf8)) == nil)
    #expect(ConfigFile.read(Data(#"["work"]"#.utf8)) == nil)
    #expect(ConfigFile.read(Data(#"{"global": 5}"#.utf8)) == nil)
    #expect(ConfigFile.read(Data("{}".utf8)) == ConfigFile())
}

@Test func configFileSetsOneValueAndKeepsTheRest() throws {
    let start = Data(#"{"global": {"later": 1}, "profiles": {"bad": {"proxy": {"kind": "ftp"}}}}"#.utf8)
    let spec = ProxySpec(kind: .socks5, host: "h", port: 1080, username: "u", password: "p")
    var data = try ConfigFile.setting("proxy", to: .proxy(spec), profile: "work", in: start)
    data = try ConfigFile.setting("adblock", to: .bool(false), profile: nil, in: data)
    var file = try #require(ConfigFile.read(data))
    #expect(file.profiles["work"]?["proxy"] == .proxy(spec))
    #expect(file.global == ["adblock": .bool(false)])
    #expect(file.unreadableProxies == ["bad"])
    let object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    #expect((object["global"] as? [String: Any])?["later"] as? Int == 1)
    // Removing the last value drops the profile's section; a deleted profile's goes whole.
    data = try ConfigFile.setting("proxy", to: nil, profile: "work", in: data)
    file = try #require(ConfigFile.read(data))
    #expect(file.profiles["work"] == nil)
    file = try #require(ConfigFile.read(try ConfigFile.removing(profile: "bad", in: data)))
    #expect(file.unreadableProxies.isEmpty)
    #expect(try ConfigFile.read(ConfigFile.setting("autoplay", to: .bool(true), profile: "a", in: nil))?.profiles["a"] == ["autoplay": .bool(true)])
    // An unreadable file is never rewritten: that would drop every other value.
    #expect(throws: Failure.self) { try ConfigFile.setting("adblock", to: nil, profile: nil, in: Data("{".utf8)) }
}
