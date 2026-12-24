import Foundation

/// The access that Nextcloud gave to this iPhone. It is not the password of the person, and Nextcloud can revoke it.
struct CloudAccount: Codable, Equatable, Sendable {
    var address: String
    var user: String
    var password: String
    var uid = ""

    var host: String { URL(string: address)?.host() ?? address }
}

/// Follows no redirections: the access must never reach another address.
private final class NoRedirects: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) { completionHandler(nil) }
}

struct Nextcloud: Sendable {
    struct Challenge: Sendable {
        let login: URL
        let endpoint: URL
        let token: String
    }

    let base: URL

    private static let session: URLSession = {
        let settings = URLSessionConfiguration.ephemeral
        settings.timeoutIntervalForRequest = 25
        settings.urlCache = nil
        settings.httpCookieStorage = nil
        settings.httpShouldSetCookies = false
        settings.waitsForConnectivity = false
        return URLSession(configuration: settings, delegate: NoRedirects(), delegateQueue: nil)
    }()

    init(_ text: String) throws {
        var text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.contains("://") { text = "https://" + text }
        while text.hasSuffix("/") { text.removeLast() }
        guard text.utf16.count <= 2048, let parts = URLComponents(string: text), parts.scheme?.lowercased() == "https",
              let host = parts.host, !host.isEmpty, parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil,
              let url = parts.url else {
            throw Problem("Escribe la dirección HTTPS de tu Nextcloud, por ejemplo nube.ejemplo.com.")
        }
        base = url
    }

    func place(_ parts: [String]) -> URL { parts.reduce(base) { $0.appending(component: $1) } }

    /// Never sends a person, a token or a password to a different address.
    private func same(_ text: String) throws -> URL {
        guard let url = URL(string: text), url.scheme?.lowercased() == "https", url.host()?.lowercased() == base.host()?.lowercased(),
              (url.port ?? 443) == (base.port ?? 443), url.user() == nil, url.password() == nil, url.fragment() == nil,
              url.path().hasPrefix(base.path()) else {
            throw Problem("Nextcloud respondió con otra dirección. Usa la dirección HTTPS principal de tu nube.")
        }
        return url
    }

    static func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        var request = request
        request.setValue("Tanatl iPhone", forHTTPHeaderField: "User-Agent")
        do {
            let (data, response) = try await session.data(for: request)
            guard let response = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
            return (data, response)
        } catch let error as URLError {
            switch error.code {
            case .cancelled: throw CancellationError()
            case .cannotFindHost, .dnsLookupFailed: throw Problem("No se encontró Nextcloud. Revisa la dirección y la red.", passing: true)
            case .timedOut: throw Problem("Nextcloud tardó demasiado en responder.", passing: true)
            case .notConnectedToInternet, .dataNotAllowed: throw Problem("El iPhone no tiene conexión.", passing: true)
            case .secureConnectionFailed, .serverCertificateUntrusted, .serverCertificateHasBadDate, .serverCertificateHasUnknownRoot,
                 .serverCertificateNotYetValid, .appTransportSecurityRequiresSecureConnection:
                throw Problem("No se pudo verificar la conexión HTTPS de Nextcloud. Revisa su certificado y la fecha del iPhone.")
            default: throw Problem("No se pudo conectar con Nextcloud. Comprueba la red.", passing: true)
            }
        }
    }

    static func check(_ response: HTTPURLResponse, _ codes: Int...) throws {
        if codes.contains(response.statusCode) { return }
        switch response.statusCode {
        case 401: throw Problem("Nextcloud ya no acepta el acceso de este iPhone. Deja de sincronizar aquí y vuelve a conectar.")
        case 403: throw Problem("La cuenta de Nextcloud no tiene permiso para guardar la bóveda.")
        case 404, 405, 501: throw Problem("Esa dirección no parece un Nextcloud. Revísala.")
        case 429: throw Problem("Nextcloud recibió demasiadas solicitudes. Inténtalo más tarde.", passing: true)
        case 507: throw Problem("No hay espacio suficiente en Nextcloud.")
        case 300..<400: throw Problem("Nextcloud redirige a otra dirección. Usa la dirección HTTPS definitiva.")
        default: throw Problem("Nextcloud no pudo completar la operación (HTTP \(response.statusCode)).", passing: response.statusCode >= 500)
        }
    }

    private static func read<T: Decodable>(_ type: T.Type, _ data: Data) throws -> T {
        do { return try JSONDecoder().decode(type, from: data) } catch {
            throw Problem("La respuesta no es la de un Nextcloud compatible. Revisa la dirección.")
        }
    }

    /// The person signs in on the page of Nextcloud, so Tanatl never sees that password.
    func begin() async throws -> Challenge {
        struct Answer: Decodable {
            struct Poll: Decodable { let token: String, endpoint: String }
            let poll: Poll, login: String
        }
        var request = URLRequest(url: place(["index.php", "login", "v2"]))
        request.httpMethod = "POST"
        let (data, response) = try await Nextcloud.send(request)
        try Nextcloud.check(response, 200)
        let answer = try Nextcloud.read(Answer.self, data)
        return Challenge(login: try same(answer.login), endpoint: try same(answer.poll.endpoint), token: answer.poll.token)
    }

    /// Returns nil while the person has not authorized it.
    func poll(_ challenge: Challenge) async throws -> CloudAccount? {
        struct Answer: Decodable { let server: String, loginName: String, appPassword: String }
        var request = URLRequest(url: challenge.endpoint)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data("token=\(challenge.token.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "")".utf8)
        let (data, response) = try await Nextcloud.send(request)
        if response.statusCode == 404 { return nil }
        try Nextcloud.check(response, 200)
        let answer = try Nextcloud.read(Answer.self, data)
        _ = try same(answer.server)
        guard !answer.loginName.isEmpty, !answer.loginName.contains(":"), !answer.appPassword.isEmpty else {
            throw Problem("Nextcloud no entregó un acceso válido.")
        }
        return CloudAccount(address: base.absoluteString, user: answer.loginName, password: answer.appPassword)
    }

    /// The person can sign in with an email address. The place of the files needs the actual user.
    func identified(_ account: CloudAccount) async throws -> CloudAccount {
        struct Answer: Decodable {
            struct Content: Decodable { let data: User }
            struct User: Decodable { let id: String }
            let ocs: Content
        }
        var request = Nextcloud.request(place(["ocs", "v2.php", "cloud", "user"]).appending(queryItems: [URLQueryItem(name: "format", value: "json")]), account)
        request.setValue("true", forHTTPHeaderField: "OCS-APIRequest")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response) = try await Nextcloud.send(request)
        try Nextcloud.check(response, 200)
        var result = account
        result.uid = try Nextcloud.read(Answer.self, data).ocs.data.id
        guard !result.uid.isEmpty, result.uid != ".", result.uid != "..", !result.uid.contains("/") else {
            throw Problem("Nextcloud no entregó un acceso válido.")
        }
        return result
    }

    static func request(_ url: URL, _ account: CloudAccount, _ method: String = "GET") -> URLRequest {
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue("Basic " + Data("\(account.user):\(account.password)".utf8).base64EncodedString(), forHTTPHeaderField: "Authorization")
        return request
    }
}

/// The file of a Nextcloud account. A write names the version it replaces, so two devices never overwrite each other.
struct CloudVault: SyncRemote {
    let account: CloudAccount

    private func place(_ more: String...) throws -> URL {
        try Nextcloud(account.address).place(["remote.php", "dav", "files", account.uid, SyncFile.folder] + more)
    }

    func get() async throws -> SyncedFile? {
        var request = Nextcloud.request(try place(SyncFile.name), account)
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        let (data, response) = try await Nextcloud.send(request)
        if response.statusCode == 404 { return nil }
        try Nextcloud.check(response, 200)
        guard data.count <= VaultBackup.limit else { throw Problem("La bóveda de Nextcloud es demasiado grande.") }
        // A proxy may mark the version as weak. Nextcloud only compares the text between quotes.
        guard var version = response.value(forHTTPHeaderField: "ETag") else { throw Problem("Nextcloud no informó la versión de la bóveda.") }
        if version.hasPrefix("W/") { version.removeFirst(2) }
        return SyncedFile(data: data, version: version)
    }

    func put(_ data: Data, over version: String?) async throws -> Bool {
        for attempt in 1...2 {
            var request = Nextcloud.request(try place(SyncFile.name), account, "PUT")
            request.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
            if let version { request.setValue(version, forHTTPHeaderField: "If-Match") } else { request.setValue("*", forHTTPHeaderField: "If-None-Match") }
            request.httpBody = data
            let (_, response) = try await Nextcloud.send(request)
            if [412, 423].contains(response.statusCode) { return false }
            if ![404, 409].contains(response.statusCode) || attempt == 2 {
                try Nextcloud.check(response, 200, 201, 204)
                return true
            }
            // The folder does not exist yet.
            let (_, folder) = try await Nextcloud.send(Nextcloud.request(try place(), account, "MKCOL"))
            try Nextcloud.check(folder, 201, 405)
        }
        return false
    }

    func delete() async throws {
        let (_, response) = try await Nextcloud.send(Nextcloud.request(try place(SyncFile.name), account, "DELETE"))
        try Nextcloud.check(response, 200, 204, 404)
    }

    /// Nextcloud forgets the access of this iPhone. Best effort: it can also be revoked in the settings of Nextcloud.
    func revoke() async {
        guard let cloud = try? Nextcloud(account.address) else { return }
        var request = Nextcloud.request(cloud.place(["ocs", "v2.php", "core", "apppassword"]), account, "DELETE")
        request.setValue("true", forHTTPHeaderField: "OCS-APIRequest")
        _ = try? await Nextcloud.send(request)
    }
}
