import Foundation

@main
struct PackReleaseOAuth {
    static func main() {
        let arguments = CommandLine.arguments
        guard arguments.count == 3 else {
            fail("Supply the Desktop app client JSON and a resource output path.")
        }
        do {
            let client = try DesktopClient.read(from: URL(fileURLWithPath: arguments[1]))
            try client.writeBundledConfiguration(to: URL(fileURLWithPath: arguments[2]))
        } catch {
            fail("Could not package the Google Desktop app client. Check the client JSON and output path.")
        }
    }

    private static func fail(_ message: String) -> Never {
        FileHandle.standardError.write(Data((message + "\n").utf8))
        exit(1)
    }
}
