import Foundation

enum PrismArguments {
    enum Action {
        case help, version, run(PrismRequest)
    }

    private static let switches: Set<String> = ["--demo", "--json", "--clear-due", "--yes"]
    private static let valueOptions: Set<String> = [
        "--account", "--list", "--task", "--title", "--notes", "--due", "--parent", "--to",
        "--after", "--query", "--status", "--limit", "--offset"
    ]

    static func parse(_ args: [String]) throws -> Action {
        if args.isEmpty { return .help }
        var words: [String] = []
        var flags = Set<String>()
        var values: [String: String] = [:]
        var pendingValue: String?
        for arg in args {
            if let option = pendingValue {
                guard !arg.hasPrefix("--") else { throw invalid("Supply a value for \(option).") }
                values[option] = arg
                pendingValue = nil
                continue
            }
            if arg == "--help" || arg == "-h" { return .help }
            if arg == "--version" { return .version }
            guard arg.hasPrefix("-") else { words.append(arg); continue }
            let pair = arg.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            let option = String(pair[0])
            guard (switches.contains(option) || valueOptions.contains(option)), flags.insert(option).inserted else {
                throw invalid("Unknown or duplicate option \(option).")
            }
            if switches.contains(option) {
                guard pair.count == 1 else { throw invalid("\(option) takes no value.") }
            } else if pair.count == 2 {
                values[option] = String(pair[1])
            } else {
                pendingValue = option
            }
        }
        if let option = pendingValue { throw invalid("Supply a value for \(option).") }
        let (command, allowed, required) = try describe(words)
        let globals: Set<String> = command == .accounts ? ["--json"] : ["--json", "--demo", "--account"]
        let extra = flags.subtracting(allowed).subtracting(globals)
        guard extra.isEmpty else { throw invalid("Unexpected option \(extra.sorted().joined(separator: ", ")).") }
        let missing = required.subtracting(flags)
        guard missing.isEmpty else { throw invalid("Supply \(missing.sorted().joined(separator: ", ")).") }
        if flags.contains("--demo") && values["--account"] != nil {
            throw invalid("Use either --demo or --account.")
        }

        var request = PrismRequest(command: command)
        request.account = values["--account"]
        request.demo = flags.contains("--demo")
        request.list = values["--list"]
        request.task = values["--task"]
        request.title = values["--title"]
        request.notes = values["--notes"]
        request.due = values["--due"]
        request.clearDue = flags.contains("--clear-due")
        request.parent = values["--parent"]
        request.destination = values["--to"]
        request.after = values["--after"]
        request.query = values["--query"]
        request.status = values["--status"]
        if let raw = values["--limit"] {
            guard let limit = Int(raw), (1...5000).contains(limit) else {
                throw invalid("--limit must be an integer from 1 to 5,000.")
            }
            request.limit = limit
        }
        if let raw = values["--offset"] {
            guard let offset = Int(raw), offset >= 0 else { throw invalid("--offset must be a nonnegative integer.") }
            request.offset = offset
        }
        request.confirmed = flags.contains("--yes")
        return .run(request)
    }

    private static func describe(_ words: [String]) throws -> (PrismCommand, Set<String>, Set<String>) {
        let taskKey: Set<String> = ["--list", "--task"]
        switch words {
        case ["accounts"]: return (.accounts, [], [])
        case ["sync"]: return (.sync, [], [])
        case ["lists"], ["lists", "list"]: return (.lists, [], [])
        case ["lists", "create"]: return (.createList, ["--title"], ["--title"])
        case ["lists", "rename"]: return (.renameList, ["--list", "--title"], ["--list", "--title"])
        case ["lists", "delete"]: return (.deleteList, ["--list", "--yes"], ["--list"])
        case ["tasks"], ["tasks", "list"]: return (.tasks, ["--list", "--query", "--due", "--status", "--limit", "--offset"], [])
        case ["tasks", "get"]: return (.getTask, taskKey, taskKey)
        case ["tasks", "create"]: return (.createTask, ["--list", "--title", "--notes", "--due", "--parent"], ["--list", "--title"])
        case ["tasks", "edit"]: return (.editTask, taskKey.union(["--title", "--notes", "--due", "--clear-due"]), taskKey)
        case ["tasks", "complete"]: return (.completeTask, taskKey, taskKey)
        case ["tasks", "reopen"]: return (.reopenTask, taskKey, taskKey)
        case ["tasks", "move"]: return (.moveTask, taskKey.union(["--to", "--parent", "--after"]), taskKey)
        case ["tasks", "delete"]: return (.deleteTask, taskKey.union(["--yes"]), taskKey)
        default: throw invalid("Unknown command. Run prism --help.")
        }
    }

    private static func invalid(_ message: String) -> PrismCLIError {
        PrismCLIError(code: "usage", message: message)
    }

    static let help = """
    prism · command line for Prism Tasks

    Usage: prism [--account EMAIL | --demo] COMMAND [OPTIONS]

      accounts
      sync
      lists
      lists create   --title TITLE
      lists rename   --list LIST --title TITLE
      lists delete   --list LIST --yes
      tasks list     [--list LIST] [--status open|completed|all] [--due YYYY-MM-DD]
                     [--query TEXT] [--limit N] [--offset N]
      tasks get      --list LIST --task ID
      tasks create   --list LIST --title TITLE [--notes TEXT] [--due YYYY-MM-DD]
                     [--parent ID]
      tasks edit     --list LIST --task ID [--title TITLE] [--notes TEXT]
                     [--due YYYY-MM-DD | --clear-due]
      tasks complete --list LIST --task ID
      tasks reopen   --list LIST --task ID
      tasks move     --list LIST --task ID [--to LIST] [--parent ID] [--after ID]
      tasks delete   --list LIST --task ID --yes

    Output is JSON by default. LIST accepts a Google list ID or an exact list name.
    Use --account with an email when more than one account is connected.
    Use --demo for temporary sample tasks. Sign in to Google from the Mac app.
    Use --notes '' to clear notes. A move without --parent goes to the top level.
    Task listing defaults to open tasks and up to 100 results.
    """
}
