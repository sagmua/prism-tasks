import AppKit
import CryptoKit
import Foundation
import Network
import Security

struct DesktopClient: Codable, Sendable {
    let clientID: String
    let secret: String?

    private enum CodingKeys: String, CodingKey {
        case clientID = "client_id"
        case secret = "client_secret"
    }

    private struct Download: Codable {
        let installed: DesktopClient
    }

    static func parse(_ data: Data) throws -> Self {
        guard let client = try? JSONDecoder().decode(Download.self, from: data).installed,
              client.clientID.range(of: #"^[a-zA-Z0-9_-]+\.apps\.googleusercontent\.com$"#, options: .regularExpression) != nil else {
            throw PrismError.message("Choose the OAuth JSON for a Google Cloud Desktop app client.")
        }
        return client
    }

    static func read(from url: URL) throws -> Self {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        let sizeLimit = 32_768
        guard let data = try file.read(upToCount: sizeLimit + 1), data.count <= sizeLimit else {
            throw PrismError.message("Choose the OAuth JSON for a Google Cloud Desktop app client.")
        }
        return try parse(data)
    }

    static func bundled(in bundle: Bundle = .main) throws -> Self? {
        guard let resource = bundle.url(forResource: "PrismReleaseOAuth", withExtension: "json") else { return nil }
        do {
            return try read(from: resource)
        } catch {
            throw PrismError.message("Prism’s bundled Google sign-in configuration could not be loaded.")
        }
    }

    func writeBundledConfiguration(to url: URL) throws {
        let data = try JSONEncoder().encode(Download(installed: self))
        try data.write(to: url, options: .atomic)
    }
}

struct GoogleTokens: Codable, Sendable {
    let accessToken: String
    let refreshToken: String
    let expiry: Date
    let clientID: String
}

enum Vault {
    private static let service = "com.prismtasks.desktop"
    static let configurationKey = "google-desktop-client"

    static func read<Value: Decodable>(_ type: Value.Type, key: String) throws -> Value? {
        var request = query(key)
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = item as? Data else { throw failure(status) }
        return try JSONDecoder().decode(type, from: data)
    }

    static func write<Value: Encodable>(_ value: Value, key: String) throws {
        let data = try JSONEncoder().encode(value)
        let fields = [kSecValueData as String: data]
        let request = query(key)
        let update = SecItemUpdate(request as CFDictionary, fields as CFDictionary)
        if update == errSecSuccess { return }
        guard update == errSecItemNotFound else { throw failure(update) }
        let status = SecItemAdd(request.merging(fields) { _, new in new } as CFDictionary, nil)
        guard status == errSecSuccess else { throw failure(status) }
    }

    static func remove(key: String) throws {
        let status = SecItemDelete(query(key) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw failure(status) }
    }

    static func tokenKey(_ accountID: String) -> String { "google-account:" + accountID }

    private static func query(_ key: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key
        ]
    }

    private static func failure(_ status: OSStatus) -> PrismError {
        let detail = SecCopyErrorMessageString(status, nil) as String? ?? "OSStatus \(status)"
        return .message("Keychain: \(detail)")
    }
}

enum GoogleAuth {
    static let tasksScope = "https://www.googleapis.com/auth/tasks"

    private struct TokenReply: Decodable {
        let accessToken: String
        let refreshToken: String?
        let expiresIn: Int
        let scope: String?
    }

    private struct TokenFailure: Decodable {
        let error: String
        let errorDescription: String?
    }

    @MainActor
    static func signIn(client: DesktopClient, hint: String?) async throws -> (GoogleAccount, GoogleTokens) {
        let verifier = try randomSecret()
        let state = try randomSecret()
        let challenge = base64URL(Data(SHA256.hash(data: Data(verifier.utf8))))
        let listener = try Loopback(state: state)
        defer { listener.stop() }
        let port = try await listener.port()
        let redirect = "http://127.0.0.1:\(port)/oauth/callback"

        var authorization = URLComponents(string: "https://accounts.google.com/o/oauth2/v2/auth")!
        authorization.queryItems = [
            .init(name: "client_id", value: client.clientID),
            .init(name: "redirect_uri", value: redirect),
            .init(name: "scope", value: "openid email profile \(tasksScope)"),
            .init(name: "response_type", value: "code"),
            .init(name: "access_type", value: "offline"),
            .init(name: "prompt", value: hint == nil ? "select_account consent" : "consent"),
            .init(name: "state", value: state),
            .init(name: "code_challenge", value: challenge),
            .init(name: "code_challenge_method", value: "S256")
        ]
        if let hint { authorization.queryItems?.append(.init(name: "login_hint", value: hint)) }
        try Task.checkCancellation()
        guard let url = authorization.url, NSWorkspace.shared.open(url) else {
            throw PrismError.message("Your default browser could not be opened.")
        }
        let code = try await listener.code()
        let tokens = try await exchange(client: client, fields: [
            "code": code, "redirect_uri": redirect, "code_verifier": verifier, "grant_type": "authorization_code"
        ])
        var request = URLRequest(url: URL(string: "https://openidconnect.googleapis.com/v1/userinfo")!)
        request.setValue("Bearer \(tokens.accessToken)", forHTTPHeaderField: "Authorization")
        let data = try await GoogleTransport.send(request)
        return (try JSONDecoder().decode(GoogleAccount.self, from: data), tokens)
    }

    static func refresh(client: DesktopClient, tokens: GoogleTokens) async throws -> GoogleTokens {
        try await exchange(client: client, fields: [
            "refresh_token": tokens.refreshToken, "grant_type": "refresh_token"
        ], previousRefreshToken: tokens.refreshToken)
    }

    private static func exchange(
        client: DesktopClient, fields: [String: String], previousRefreshToken: String? = nil
    ) async throws -> GoogleTokens {
        var parameters = fields
        parameters["client_id"] = client.clientID
        parameters["client_secret"] = client.secret
        let unreserved = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        let form = parameters.sorted(by: { $0.key < $1.key }).map { name, value in
            name + "=" + (value.addingPercentEncoding(withAllowedCharacters: unreserved) ?? "")
        }.joined(separator: "&")
        var request = URLRequest(url: URL(string: "https://oauth2.googleapis.com/token")!)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data(form.utf8)
        let (data, response) = try await GoogleTransport.session.data(for: request)
        guard let status = (response as? HTTPURLResponse)?.statusCode, (200..<300).contains(status) else {
            let failure = try? decoder.decode(TokenFailure.self, from: data)
            if previousRefreshToken != nil, failure?.error == "invalid_grant" { throw PrismError.reconnect }
            let detail = failure?.errorDescription ?? failure?.error ?? "The token request failed."
            throw PrismError.message("Google sign-in: \(detail)")
        }
        let reply = try decoder.decode(TokenReply.self, from: data)
        if let scope = reply.scope, !scope.split(separator: " ").contains(Substring(tasksScope)) {
            throw PrismError.message("Grant Google Tasks access on the Google consent screen and try again.")
        }
        guard let refresh = reply.refreshToken ?? previousRefreshToken, !refresh.isEmpty else {
            throw PrismError.message("Google did not return long-term access. Sign in again and approve access.")
        }
        return GoogleTokens(
            accessToken: reply.accessToken, refreshToken: refresh,
            expiry: Date().addingTimeInterval(TimeInterval(reply.expiresIn)), clientID: client.clientID
        )
    }

    private static var decoder: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return decoder
    }

    private static func randomSecret() throws -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else {
            throw PrismError.message("Could not start a secure Google sign-in.")
        }
        return base64URL(Data(bytes))
    }

    private static func base64URL(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }
}

final class Loopback: @unchecked Sendable {
    private let listener: NWListener
    private let queue = DispatchQueue(label: "com.prismtasks.oauth")
    private let readiness = AsyncThrowingStream<UInt16, Error>.makeStream()
    private let callback = AsyncThrowingStream<String, Error>.makeStream()
    private let state: String

    init(state: String) throws {
        self.state = state
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: parameters)
        listener.stateUpdateHandler = { [weak self] status in
            guard let self else { return }
            switch status {
            case .ready:
                guard let port = self.listener.port?.rawValue else {
                    self.fail(PrismError.message("The Google sign-in listener could not start."))
                    return
                }
                self.readiness.continuation.yield(port)
                self.readiness.continuation.finish()
            case .failed(let error): self.fail(error)
            default: break
            }
        }
        listener.newConnectionHandler = { [weak self] connection in
            guard let self else { connection.cancel(); return }
            connection.start(queue: self.queue)
            self.receive(connection, bytes: Data())
            self.queue.asyncAfter(deadline: .now() + 10) { connection.cancel() }
        }
        listener.start(queue: queue)
        queue.asyncAfter(deadline: .now() + .seconds(300)) { [weak self] in
            self?.fail(PrismError.message("Google sign-in timed out. Try again when you are ready."))
            self?.listener.cancel()
        }
    }

    func port() async throws -> UInt16 {
        var iterator = readiness.stream.makeAsyncIterator()
        guard let value = try await iterator.next() else { throw CancellationError() }
        return value
    }

    func code() async throws -> String {
        var iterator = callback.stream.makeAsyncIterator()
        guard let value = try await iterator.next() else { throw CancellationError() }
        return value
    }

    func stop() {
        listener.cancel()
        readiness.continuation.finish()
        callback.continuation.finish()
    }

    private func fail(_ error: Error) {
        readiness.continuation.finish(throwing: error)
        callback.continuation.finish(throwing: error)
    }

    private func receive(_ connection: NWConnection, bytes: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 4096) { [weak self] data, _, complete, error in
            guard let self, error == nil else { connection.cancel(); return }
            let request = bytes + (data ?? Data())
            guard request.count <= 16384 else { connection.cancel(); return }
            if let end = request.range(of: Data("\r\n\r\n".utf8)) {
                let headers = String(decoding: request[..<end.lowerBound], as: UTF8.self)
                self.handle(headers, connection: connection)
            } else if complete {
                connection.cancel()
            } else {
                self.receive(connection, bytes: request)
            }
        }
    }

    private func handle(_ headers: String, connection: NWConnection) {
        let first = headers.components(separatedBy: "\r\n").first ?? ""
        let parts = first.split(separator: " ")
        guard parts.count == 3, parts[0] == "GET", parts[1].hasPrefix("/oauth/callback?"),
              let url = URLComponents(string: "http://127.0.0.1" + parts[1]),
              let parameters = url.queryItems,
              parameters.first(where: { $0.name == "state" })?.value == state else {
            respond(connection, status: "404 Not Found", message: "This sign-in link is invalid or has expired.")
            return
        }
        let code = parameters.first(where: { $0.name == "code" })?.value
        if let code, !code.isEmpty {
            respond(connection, status: "200 OK", message: "Google authorization received. Return to Prism Tasks.") {
                self.callback.continuation.yield(code)
                self.callback.continuation.finish()
            }
        } else {
            respond(connection, status: "200 OK", message: "Google authorization did not finish. Return to Prism Tasks.") {
                self.callback.continuation.finish(throwing: PrismError.oauthCancelled)
            }
        }
    }

    private func respond(_ connection: NWConnection, status: String, message: String, completion: (@Sendable () -> Void)? = nil) {
        let body = "<!doctype html><meta charset=utf-8><title>Prism Tasks</title><p>\(message)</p>"
        let response = "HTTP/1.1 \(status)\r\nContent-Type: text/html; charset=utf-8\r\nCache-Control: no-store\r\nReferrer-Policy: no-referrer\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)"
        connection.send(content: Data(response.utf8), completion: .contentProcessed { _ in
            connection.cancel()
            completion?()
        })
    }
}
