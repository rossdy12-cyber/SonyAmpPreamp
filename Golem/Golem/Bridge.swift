import Foundation

struct GolemConfig {
    static let defaultURL = "http://100.64.0.3:9397"
    static let defaultKey = "340a5f40c3ea508f027b27c781d9e12a"

    static var base: String {
        get { UserDefaults.standard.string(forKey: "golem.url") ?? defaultURL }
        set { UserDefaults.standard.set(newValue, forKey: "golem.url") }
    }
    static var key: String {
        get { UserDefaults.standard.string(forKey: "golem.key") ?? defaultKey }
        set { UserDefaults.standard.set(newValue, forKey: "golem.key") }
    }

    static func streamURL() -> URL? {
        URL(string: base + "/stream?k=" + key)
    }
}

final class Bridge {
    static let shared = Bridge()
    private let session: URLSession

    init() {
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 15
        cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        session = URLSession(configuration: cfg)
    }

    private func request(_ path: String, body: [String: Any]? = nil, method: String = "POST") -> URLRequest? {
        guard let url = URL(string: GolemConfig.base + path + "?k=" + GolemConfig.key) else { return nil }
        var req = URLRequest(url: url)
        req.httpMethod = body == nil ? "GET" : method
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let body, let data = try? JSONSerialization.data(withJSONObject: body) { req.httpBody = data }
        return req
    }

    func send(_ path: String, body: [String: Any]? = nil, completion: ((Bool) -> Void)? = nil) {
        guard let req = request(path, body: body) else { completion?(false); return }
        session.dataTask(with: req) { _, resp, _ in
            let ok = (resp as? HTTPURLResponse)?.statusCode == 200
            DispatchQueue.main.async { completion?(ok) }
        }.resume()
    }

    func health(_ completion: @escaping (Bool, String) -> Void) {
        guard let url = URL(string: GolemConfig.base + "/status?k=" + GolemConfig.key) else { return }
        var req = URLRequest(url: url)
        req.timeoutInterval = 8
        session.dataTask(with: req) { data, resp, err in
            var ok = false; var text = "unreachable"
            if let data, let s = String(data: data, encoding: .utf8) {
                text = s; ok = (resp as? HTTPURLResponse)?.statusCode == 200
            }
            if let err { text = err.localizedDescription }
            DispatchQueue.main.async { completion(ok, text) }
        }.resume()
    }

    func tap(_ x: Int, _ y: Int) { send("/tap", body: ["x": x, "y": y]) }
    func swipe(_ x1: Int, _ y1: Int, _ x2: Int, _ y2: Int, _ ms: Int) {
        send("/swipe", body: ["x1": x1, "y1": y1, "x2": x2, "y2": y2, "ms": ms])
    }
    func key(_ k: Int) { send("/key", body: ["key": k]) }
    func text(_ t: String) { send("/text", body: ["text": t]) }
    func launch(_ pkg: String) { send("/launch", body: ["package": pkg]) }
}
