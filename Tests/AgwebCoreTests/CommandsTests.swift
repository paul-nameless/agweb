import Testing
@testable import AgwebCore

@Test func unknownNamesPointToHelp() {
    #expect(Commands.unknown("tabs") == "unknown command 'tabs'; run agweb help")
    #expect(Commands.unknownOption("sumbit").hasPrefix("unknown option --sumbit; run agweb help. "))
}
