import Foundation
import Testing
import AgwebCore

private let start = Date(timeIntervalSince1970: 1_000_000)
private func at(_ seconds: Double) -> Date { start.addingTimeInterval(seconds) }
private func loading(_ loads: (UInt64, Stillness.Kind, Double)...) -> Stillness {
    var load = Stillness(at: start)
    for (id, kind, when) in loads { load.sent(id, URL(string: "https://me:pw@cdn.example/\(id).x?token=1#f")!, kind, at: at(when)) }
    load.looked("interactive 40", at: at(0.6))
    return load
}

@Test func stillnessWaitsLongerBesideWhatMayBuildThePage() {
    let image = loading((1, .leaf, 0.1)), script = loading((1, .builder, 0.1), (2, .leaf, 0.1)), frame = loading((1, .frame, 0.1))
    #expect(!image.mayEnd(.page, at: at(2.9)) && image.mayEnd(.page, at: at(3.1)))
    #expect(!script.mayEnd(.page, at: at(10)) && script.mayEnd(.page, at: at(10.2)))
    #expect(!frame.mayEnd(.page, at: at(10)) && frame.mayEnd(.page, at: at(10.2)))
    #expect(!loading().mayEnd(.page, at: at(9)) && loading().mayEnd(.page, at: at(10.1)))
}

@Test func stillnessNeverEndsForAPageThatIsNotThere() {
    let app = loading((1, .builder, 0.1)), image = loading((1, .leaf, 0.1))
    #expect(!app.mayEnd(.little, at: at(500)) && !image.mayEnd(.none, at: at(500)))
    #expect(!image.mayEnd(.little, at: at(9)) && image.mayEnd(.little, at: at(10.1)))
}

@Test func stillnessStartsAgainAsThePageChanges() {
    var grown = loading((1, .leaf, 0.1)), busy = grown, images = loading((1, .leaf, 0.1), (2, .leaf, 0.1)), chunk = loading((1, .builder, 0.1), (2, .leaf, 0.1))
    grown.looked("interactive 41", at: at(2))
    busy.looked(nil, at: at(2))
    images.ended(1, at: at(2))
    chunk.ended(1, at: at(2))
    for page in [grown, busy, images, chunk] { #expect(!page.mayEnd(.page, at: at(4.9)) && page.mayEnd(.page, at: at(5.1))) }
}

@Test func stillnessIgnoresAPagesPolling() {
    var page = loading((1, .leaf, 0.1))
    // The first of each belongs to the page's coming, so its end counts, once.
    for second in 0...9 {
        page.sent(UInt64(second * 2 + 2), URL(string: "https://a.example/poll")!, .call, at: at(Double(second)))
        page.sent(UInt64(second * 2 + 3), URL(string: "https://a.example/ping.gif")!, .leaf, at: at(Double(second)))
        page.ended(UInt64(second * 2 + 2), at: at(Double(second) + 0.3))
        page.ended(UInt64(second * 2 + 3), at: at(Double(second) + 0.3))
    }
    #expect(!page.mayEnd(.page, at: at(3.2)) && page.mayEnd(.page, at: at(3.4)))
}

@Test func stillnessWaitsForAFetchThePageCameWith() {
    var page = loading((1, .leaf, 0.1), (2, .call, 0.1))
    #expect(!page.mayEnd(.page, at: at(9)) && page.mayEnd(.page, at: at(10.1)))
    page.ended(2, at: at(5))
    #expect(!page.mayEnd(.page, at: at(7.9)) && page.mayEnd(.page, at: at(8.1)))
}

@Test func stillnessNoteNamesWhatMayBuildThePageFirstWithoutSecrets() {
    #expect(loading((1, .leaf, 0.1), (2, .call, 0.1), (3, .builder, 0.2)).note(.page) == "still loading: https://cdn.example/3.x and https://cdn.example/1.x; wait --load waits for the rest")
    #expect(loading((1, .leaf, 0.1), (2, .leaf, 0.2), (3, .leaf, 0.3)).note(.page).contains("1.x and https://cdn.example/2.x and 1 more;"))
    #expect(loading((1, .builder, 0.1)).note(.part).contains("the HTML after a script that hasn't come isn't on the page yet"))
    #expect(loading().note(.page).contains("something WebKit doesn't name"))
}
