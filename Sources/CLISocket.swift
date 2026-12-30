import Darwin
import Foundation

enum CLISocket {
    static let directory: URL = {
        var path = [CChar](repeating: 0, count: Int(PATH_MAX))
        let count = confstr(_CS_DARWIN_USER_TEMP_DIR, &path, path.count)
        let systemDirectory = (0 < count && count <= path.count)
            ? URL(fileURLWithPath: String(cString: path), isDirectory: true)
            : FileManager.default.temporaryDirectory
        return systemDirectory.appendingPathComponent("prism-tasks-cli", isDirectory: true)
    }()
    static var endpoint: URL { directory.appendingPathComponent("control.sock") }

    static func prepareDirectory(_ directory: URL) throws {
        if mkdir(directory.path, 0o700) == -1 && errno != EEXIST { throw posix("Creating CLI socket directory") }
        try checkDirectory(directory)
    }

    private static func checkDirectory(_ directory: URL) throws {
        var info = stat()
        guard lstat(directory.path, &info) == 0 else { throw posix("Opening CLI socket directory") }
        guard info.st_uid == geteuid(), info.st_mode & S_IFMT == S_IFDIR, info.st_mode & 0o077 == 0 else {
            throw PrismCLIError(code: "unsafe_socket", message: "The Prism CLI socket directory must be private and owned by this user.")
        }
    }

    static func connect(to endpoint: URL = endpoint) throws -> Int32 {
        try checkDirectory(endpoint.deletingLastPathComponent())
        var info = stat()
        guard lstat(endpoint.path, &info) == 0 else { throw posix("Finding Prism’s local CLI socket") }
        guard info.st_uid == geteuid(), info.st_mode & S_IFMT == S_IFSOCK, info.st_mode & 0o077 == 0 else {
            throw PrismCLIError(code: "unsafe_socket", message: "The Prism CLI socket must be private and owned by this user.")
        }
        let fd = try newSocket()
        do {
            try address(endpoint) { address, size in
                guard Darwin.connect(fd, address, size) == 0 else { throw posix("Connecting to Prism Tasks") }
            }
            try checkPeer(fd)
            try timeout(fd, seconds: 180)
            return fd
        } catch {
            close(fd)
            throw error
        }
    }

    static func bindListener(at endpoint: URL) throws -> Int32 {
        let fd = try newSocket()
        do {
            try address(endpoint) { address, size in
                guard Darwin.bind(fd, address, size) == 0 else { throw posix("Binding Prism’s local CLI socket") }
            }
            guard chmod(endpoint.path, 0o600) == 0, listen(fd, 16) == 0 else {
                throw posix("Starting Prism’s local CLI listener")
            }
            guard fcntl(fd, F_SETFL, O_NONBLOCK) == 0 else { throw posix("Configuring the CLI listener") }
            return fd
        } catch {
            close(fd)
            throw error
        }
    }

    static func checkPeer(_ fd: Int32) throws {
        var uid = uid_t()
        var gid = gid_t()
        guard getpeereid(fd, &uid, &gid) == 0, uid == geteuid() else {
            throw PrismCLIError(code: "unauthorized_peer", message: "Prism only accepts CLI connections from its macOS user.")
        }
    }

    static func configurePeer(_ fd: Int32) throws {
        guard fcntl(fd, F_SETFL, 0) == 0 else { throw posix("Configuring the CLI connection") }
        try configure(fd)
        try timeout(fd, seconds: 15)
    }

    static func exchange(_ request: PrismRequest, over fd: Int32) throws -> PrismResponse {
        try writeFrame(JSONEncoder().encode(request), to: fd, max: 65_536)
        return try JSONDecoder().decode(PrismResponse.self, from: readFrame(from: fd, max: 64 * 1024 * 1024))
    }

    static func readRequest(from fd: Int32) throws -> PrismRequest {
        try JSONDecoder().decode(PrismRequest.self, from: readFrame(from: fd, max: 65_536))
    }

    static func writeResponse(_ response: PrismResponse, to fd: Int32) throws {
        let data = try JSONEncoder().encode(response)
        let limit = 64 * 1024 * 1024
        if data.count > limit {
            let error = PrismCLIError(code: "response_too_large", message: "Narrow the task query with --list or --limit.")
            try writeFrame(JSONEncoder().encode(PrismResponse(error)), to: fd, max: limit)
        } else {
            try writeFrame(data, to: fd, max: limit)
        }
    }

    static func posix(_ action: String) -> NSError {
        let saved = errno
        return NSError(domain: NSPOSIXErrorDomain, code: Int(saved),
                       userInfo: [NSLocalizedDescriptionKey: "\(action): \(String(cString: strerror(saved)))"])
    }

    private static func address<T>(_ endpoint: URL, use: (UnsafePointer<sockaddr>, socklen_t) throws -> T) throws -> T {
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = endpoint.path.utf8CString
        guard bytes.count <= MemoryLayout.size(ofValue: address.sun_path) else {
            throw PrismCLIError(code: "socket_path", message: "The Prism CLI socket path is too long.")
        }
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: bytes.map { UInt8(bitPattern: $0) }) }
        let length = MemoryLayout<sockaddr_un>.size
        address.sun_len = UInt8(length)
        return try withUnsafePointer(to: &address) {
            try $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { try use($0, socklen_t(length)) }
        }
    }

    private static func newSocket() throws -> Int32 {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw posix("Creating the CLI socket") }
        do {
            try configure(fd)
            return fd
        } catch {
            close(fd)
            throw error
        }
    }

    private static func configure(_ fd: Int32) throws {
        var value: Int32 = 1
        guard fcntl(fd, F_SETFD, FD_CLOEXEC) == 0,
              setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &value, socklen_t(MemoryLayout<Int32>.size)) == 0 else {
            throw posix("Configuring the CLI socket")
        }
    }

    private static func timeout(_ fd: Int32, seconds: Int) throws {
        var value = timeval(tv_sec: seconds, tv_usec: 0)
        let size = socklen_t(MemoryLayout<timeval>.size)
        guard setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &value, size) == 0,
              setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &value, size) == 0 else {
            throw posix("Configuring CLI timeouts")
        }
    }

    private static func readFrame(from fd: Int32, max: Int) throws -> Data {
        let header = try readBytes(4, from: fd)
        let size = header.reduce(0) { ($0 << 8) | Int($1) }
        guard size > 0, size <= max else {
            throw PrismCLIError(code: "invalid_frame", message: "The local CLI message size is invalid.")
        }
        return try readBytes(size, from: fd)
    }

    private static func readBytes(_ count: Int, from fd: Int32) throws -> Data {
        var data = Data(count: count)
        try data.withUnsafeMutableBytes { (buffer: UnsafeMutableRawBufferPointer) in
            guard let pointer = buffer.baseAddress else { return }
            var offset = 0
            while offset < count {
                let received = read(fd, pointer.advanced(by: offset), count - offset)
                if received == 0 { throw PrismCLIError(code: "disconnected", message: "Prism closed the CLI connection.") }
                if received < 0 {
                    if errno == EINTR { continue }
                    throw posix("Reading from Prism’s local CLI socket")
                }
                offset += received
            }
        }
        return data
    }

    private static func writeFrame(_ data: Data, to fd: Int32, max: Int) throws {
        guard !data.isEmpty, data.count <= max else {
            throw PrismCLIError(code: "request_too_large", message: "The CLI message is too large.")
        }
        var size = UInt32(data.count).bigEndian
        try withUnsafeBytes(of: &size) { try writeBytes($0, to: fd) }
        try data.withUnsafeBytes { try writeBytes($0, to: fd) }
    }

    private static func writeBytes(_ bytes: UnsafeRawBufferPointer, to fd: Int32) throws {
        guard let pointer = bytes.baseAddress else { return }
        var offset = 0
        while offset < bytes.count {
            let sent = write(fd, pointer.advanced(by: offset), bytes.count - offset)
            if sent <= 0 {
                if sent < 0 && errno == EINTR { continue }
                throw posix("Writing to Prism’s local CLI socket")
            }
            offset += sent
        }
    }
}

final class PrismSocketServer: @unchecked Sendable {
    typealias Handler = @MainActor @Sendable (PrismRequest) async -> PrismResponse

    private let queue = DispatchQueue(label: "com.prismtasks.cli.accept")
    private let connections = DispatchQueue(label: "com.prismtasks.cli.read", attributes: .concurrent)
    private let slots = DispatchSemaphore(value: 12)
    private let source: DispatchSourceRead
    private let stopped = DispatchSemaphore(value: 0)

    init(endpoint: URL = CLISocket.endpoint, handler: @escaping Handler) throws {
        let directory = endpoint.deletingLastPathComponent()
        try CLISocket.prepareDirectory(directory)
        let lock = open(directory.appendingPathComponent("listener.lock").path, O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard lock >= 0 else { throw CLISocket.posix("Opening the local CLI lock") }
        guard flock(lock, LOCK_EX | LOCK_NB) == 0 else {
            let error = CLISocket.posix("Acquiring the local CLI lock")
            close(lock)
            throw error
        }
        let listener: Int32
        do {
            if unlink(endpoint.path) != 0 && errno != ENOENT { throw CLISocket.posix("Removing a stale CLI socket") }
            listener = try CLISocket.bindListener(at: endpoint)
        } catch {
            close(lock)
            throw error
        }
        source = DispatchSource.makeReadSource(fileDescriptor: listener, queue: queue)
        let stopped = self.stopped
        source.setCancelHandler {
            close(listener)
            unlink(endpoint.path)
            close(lock)
            stopped.signal()
        }
        source.setEventHandler { [weak self] in self?.acceptPeers(listener, handler: handler) }
        source.resume()
    }

    deinit { source.cancel() }

    // Only the app lifecycle calls stop. Drain the listener before allowing a new instance to bind.
    func stop() {
        source.cancel()
        _ = stopped.wait(timeout: .now() + .seconds(2))
    }

    private func acceptPeers(_ listener: Int32, handler: @escaping Handler) {
        for _ in 0..<32 {
            let peer = accept(listener, nil, nil)
            guard peer >= 0 else { return }
            guard slots.wait(timeout: .now()) == .success else { close(peer); continue }
            let slots = self.slots
            connections.async {
                do {
                    try CLISocket.configurePeer(peer)
                    try CLISocket.checkPeer(peer)
                    let request = try CLISocket.readRequest(from: peer)
                    Task {
                        let response = await handler(request)
                        self.connections.async {
                            defer { close(peer); slots.signal() }
                            try? CLISocket.writeResponse(response, to: peer)
                        }
                    }
                } catch {
                    let failure = PrismCLIError(code: "invalid_request", message: error.localizedDescription)
                    try? CLISocket.writeResponse(PrismResponse(failure), to: peer)
                    close(peer)
                    slots.signal()
                }
            }
        }
    }
}
