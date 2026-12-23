import AgwebCore
import Foundation
import WebKit

/// Converts and compiles the ad-block lists in a process of its own: the app's binary again with `--compile-adblock`,
/// which never makes an NSApplication, so nothing shows. In the app it peaked at 500 MB and left 60-120 MB behind that
/// malloc never gave back; here that memory goes with the process, and the app only maps the compiled files.
enum AdBlockCompiler {
    static let flag = "--compile-adblock"
    /// Every compiled list's identifier starts with it.
    static let prefix = "rules-"

    struct Job: Codable { let store: URL, stamp: Int, lists: [URL] }
    struct Result: Codable { var identifiers: [String] = [], network = 0, hiding = 0, error: String? }

    /// In the app: runs the job in the helper process and waits for it.
    static func run(_ job: Job) async throws -> Result {
        guard let binary = Bundle.main.executableURL else { throw Failure("no app binary to compile the rules with") }
        let argument = String(decoding: try JSONEncoder().encode(job), as: UTF8.self)
        return try await Task.detached(priority: .utility) {
            let process = Process(), pipe = Pipe(), alive = Pipe()
            process.executableURL = binary
            process.arguments = [flag, argument]
            process.standardInput = alive
            process.standardOutput = pipe
            process.standardError = FileHandle.nullDevice
            process.qualityOfService = .utility
            try process.run()
            let output = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            withExtendedLifetime(alive) {}
            guard process.terminationStatus == 0, let result = try? JSONDecoder().decode(Result.self, from: output) else {
                throw Failure("compiling the rules failed (\(process.terminationReason == .uncaughtSignal ? "signal" : "exit") \(process.terminationStatus))")
            }
            if let error = result.error { throw Failure(error) }
            return result
        }.value
    }

    /// In the helper process: does the job, prints the result and exits.
    static func main(_ argument: String) -> Never {
        // A hung compile would hold up every later update: SIGALRM ends it (a compile takes about 10 s).
        alarm(300)
        // Standard input is a pipe the app holds and never writes to, so its end means the app quit or crashed. Left
        // running, this process would compile into the folder beside a relaunched app's own, and block a rebuild.
        Thread.detachNewThread {
            _ = FileHandle.standardInput.readDataToEndOfFile()
            _exit(1)  // no exit handlers under the compile's threads
        }
        Task { @MainActor in
            var result = Result()
            do { result = try await compile(JSONDecoder().decode(Job.self, from: Data(argument.utf8))) } catch { result.error = "\(error)" }
            // Not write(_:), which raises an Objective-C exception, a crash, when the app has just gone.
            try? FileHandle.standardOutput.write(contentsOf: (try? JSONEncoder().encode(result)) ?? Data())
            exit(0)
        }
        RunLoop.main.run()
        exit(1)
    }

    @MainActor
    private static func compile(_ job: Job) async throws -> Result {
        guard let store = WKContentRuleListStore(url: job.store) else { throw Failure("cannot open the rule store in \(job.store.path)") }
        var converter = FilterConverter()
        for list in job.lists { converter.add(try String(contentsOf: list, encoding: .utf8)) }
        let lists = converter.lists()
        var result = Result(network: lists.network.reduce(0) { $0 + $1.count }, hiding: lists.hiding.reduce(0) { $0 + $1.count })
        for (i, rules) in (lists.network + lists.hiding).enumerated() {
            let id = "\(prefix)\(job.stamp)-\(i)"
            let json = String(decoding: try JSONEncoder().encode(rules), as: UTF8.self)
            guard try await store.compileContentRuleList(forIdentifier: id, encodedContentRuleList: json) != nil else {
                throw Failure("rule list \(id) did not compile")
            }
            result.identifiers.append(id)
        }
        return result
    }
}
