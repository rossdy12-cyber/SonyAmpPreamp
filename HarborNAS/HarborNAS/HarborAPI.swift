import Foundation
import Security
import CryptoKit

struct ServerStatus: Decodable {
    let hostname: String
    let memoryTotal: Double
    let memoryUsed: Double
    let storageTotal: Double
    let storageUsed: Double
    let storageScope: String
    let cpuLoad: Double
    let cpuCount: Int
    let dockerAvailable: Bool
}
struct HarborApp: Decodable, Identifiable {
    let id: String
    let title: String
    let description: String
    let port: Int
    let icon: String
    let color: String
    let state: String?
}
struct AppResponse: Decodable { let apps: [HarborApp]; let catalog: [HarborApp] }
struct LoginResponse: Decodable { let token: String; let csrf: String }
struct APIMessage: Decodable { let error: String?; let ok: Bool? }

enum HarborError: LocalizedError {
    case invalidURL, invalidFingerprint, invalidResponse, server(String)
    var errorDescription: String? {
        switch self {
        case .invalidURL: return "Enter an HTTPS server address, for example https://192.168.1.50:8443."
        case .invalidFingerprint: return "Enter the server certificate's 64-character SHA-256 fingerprint."
        case .invalidResponse: return "The server sent an invalid response."
        case .server(let message): return message
        }
    }
}

/// Trust only the exact certificate fingerprint entered by the user on the NAS console.
final class CertificatePin: NSObject, URLSessionDelegate, URLSessionTaskDelegate {
    let fingerprint: String
    let allowedHost: String
    let allowedPort: Int
    init(fingerprint: String, host: String, port: Int) {
        self.fingerprint = fingerprint; self.allowedHost = host.lowercased(); self.allowedPort = port; super.init()
    }
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        // Never forward credentials or session tokens to another endpoint.
        completionHandler(nil)
    }
    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              challenge.protectionSpace.host.lowercased() == allowedHost,
              challenge.protectionSpace.port == allowedPort,
              let trust = challenge.protectionSpace.serverTrust,
              let chain = SecTrustCopyCertificateChain(trust) as? [SecCertificate],
              let certificate = chain.first else {
            completionHandler(.cancelAuthenticationChallenge, nil); return
        }
        let data = SecCertificateCopyData(certificate) as Data
        let digest = SHA256.hash(data: data).map { String(format: "%02X", $0) }.joined()
        guard digest == fingerprint else {
            completionHandler(.cancelAuthenticationChallenge, nil); return
        }
        completionHandler(.useCredential, URLCredential(trust: trust))
    }
}

final class HarborAPI {
    let base: URL
    private let delegate: CertificatePin
    private let session: URLSession
    private let decoder: JSONDecoder
    var token: String?
    var csrf: String?

    init(address: String, fingerprint: String) throws {
        guard let url = URL(string: address.trimmingCharacters(in: .whitespacesAndNewlines)),
              url.scheme?.lowercased() == "https", url.host != nil,
              url.user == nil, url.password == nil, url.query == nil, url.fragment == nil,
              url.path.isEmpty || url.path == "/" else { throw HarborError.invalidURL }
        let pin = fingerprint.uppercased().filter { !$0.isWhitespace && $0 != ":" }
        guard pin.count == 64, pin.allSatisfy({ $0.isHexDigit && $0.isASCII }) else { throw HarborError.invalidFingerprint }
        base = url
        delegate = CertificatePin(fingerprint: pin, host: url.host!, port: url.port ?? 443)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.timeoutIntervalForRequest = 35
        configuration.timeoutIntervalForResource = 360
        session = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
        decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
    }

    func request<T: Decodable>(_ path: String, body: [String: String]? = nil) async throws -> T {
        guard let url = URL(string: path, relativeTo: base)?.absoluteURL else { throw HarborError.invalidURL }
        var request = URLRequest(url: url)
        request.setValue("ios", forHTTPHeaderField: "X-Harbor-Client")
        if let token { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        if let body {
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            if let csrf { request.setValue(csrf, forHTTPHeaderField: "X-CSRF-Token") }
            request.httpBody = try JSONEncoder().encode(body)
        }
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw HarborError.invalidResponse }
        guard (200..<300).contains(http.statusCode) else {
            let msg = (try? decoder.decode(APIMessage.self, from: data).error) ?? "Request failed (\(http.statusCode))."
            throw HarborError.server(msg)
        }
        return try decoder.decode(T.self, from: data)
    }
    func login(password: String) async throws {
        let response: LoginResponse = try await request("/api/login", body: ["password": password])
        token = response.token; csrf = response.csrf
    }
    func status() async throws -> ServerStatus { try await request("/api/status") }
    func apps() async throws -> AppResponse { try await request("/api/apps") }
    func action(_ id: String, _ operation: String) async throws {
        let _: APIMessage = try await request("/api/action", body: ["id": id, "operation": operation])
    }
    func logout() async { let _: APIMessage? = try? await request("/api/logout", body: [:]); token = nil; csrf = nil; session.invalidateAndCancel() }
}
