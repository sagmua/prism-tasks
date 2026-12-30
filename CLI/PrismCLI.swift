import AppKit
import Darwin
import Foundation

@main
struct PrismCLI {
    static func main() {
        do {
            switch try PrismArguments.parse(Array(CommandLine.arguments.dropFirst())) {
            case .help:
                print(PrismArguments.help)
            case .version:
                print("Prism CLI 0.1.0")
            case .run(let request):
                let socket = try openSocket()
                defer { close(socket) }
                let response = try CLISocket.exchange(request, over: socket)
                try report(response)
                if !response.ok { exit(1) }
            }
        } catch {
            let failure = error as? PrismCLIError ?? PrismCLIError(code: "transport_error", message: error.localizedDescription)
            try? report(PrismResponse(failure))
            exit(failure.code == "usage" ? 2 : 1)
        }
    }

    private static func openSocket() throws -> Int32 {
        do {
            return try CLISocket.connect()
        } catch let error as NSError where isMissing(error) {
            try launchApp()
        }
        let startupDeadline = ContinuousClock.now.advanced(by: .seconds(30))
        while ContinuousClock.now < startupDeadline {
            do {
                return try CLISocket.connect()
            } catch let error as NSError where isMissing(error) {
                Thread.sleep(forTimeInterval: 0.25)
            }
        }
        throw PrismCLIError(
            code: "unavailable",
            message: "Open Prism Tasks and check that Settings → Allow the local Prism CLI is enabled."
        )
    }

    private static func isMissing(_ error: NSError) -> Bool {
        error.domain == NSPOSIXErrorDomain && [Int(ENOENT), Int(ECONNREFUSED)].contains(error.code)
    }

    private static func launchApp() throws {
        let executable = URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath()
        let relativeApp = executable.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let app = relativeApp.pathExtension == "app" ? relativeApp :
            NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.prismtasks.desktop")
        guard let app else {
            throw PrismCLIError(code: "app_not_found", message: "Keep prism inside Prism Tasks.app or launch Prism Tasks first.")
        }
        let launch = Process()
        launch.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        launch.arguments = ["-g", "-a", app.path]
        launch.standardOutput = FileHandle.nullDevice
        launch.standardError = FileHandle.nullDevice
        try launch.run()
        launch.waitUntilExit()
        guard launch.terminationStatus == 0 else {
            throw PrismCLIError(code: "app_not_found", message: "macOS could not open Prism Tasks.")
        }
    }

    private static func report(_ response: PrismResponse) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        var bytes = try encoder.encode(response)
        bytes.append(0x0A)
        try FileHandle.standardOutput.write(contentsOf: bytes)
    }
}
