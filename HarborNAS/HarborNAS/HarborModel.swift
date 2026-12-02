import Foundation

@MainActor
final class HarborModel: ObservableObject {
    @Published var address = UserDefaults.standard.string(forKey: "harborAddress") ?? "https://"
    @Published var fingerprint = UserDefaults.standard.string(forKey: "harborFingerprint") ?? ""
    @Published var connected = false
    @Published var busy = false
    @Published var error: String?
    @Published var status: ServerStatus?
    @Published var apps: [HarborApp] = []
    @Published var catalog: [HarborApp] = []
    private var api: HarborAPI?

    func connect(password: String) async {
        busy = true; error = nil
        defer { busy = false }
        do {
            let client = try HarborAPI(address: address, fingerprint: fingerprint)
            try await client.login(password: password)
            api = client
            UserDefaults.standard.set(address, forKey: "harborAddress")
            UserDefaults.standard.set(fingerprint, forKey: "harborFingerprint")
            connected = true
            await refresh()
        } catch { self.error = error.localizedDescription }
    }
    func refresh() async {
        guard let api else { return }
        do {
            async let fetchedStatus = api.status()
            async let fetchedApps = api.apps()
            let (status, response) = try await (fetchedStatus, fetchedApps)
            self.status = status; apps = response.apps; catalog = response.catalog; error = nil
        } catch {
            if case HarborError.server(let message) = error, message == "Sign in to continue." {
                self.api = nil; connected = false; status = nil; apps = []; catalog = []
                self.error = "Your session expired. Please connect again."
            } else { self.error = error.localizedDescription }
        }
    }
    func perform(_ app: HarborApp, _ operation: String) async {
        guard let api else { return }
        busy = true; error = nil
        defer { busy = false }
        do { try await api.action(app.id, operation); await refresh() }
        catch { self.error = error.localizedDescription }
    }
    func signOut() async {
        await api?.logout(); api = nil; status = nil; apps = []; catalog = []; connected = false; error = nil
    }
    func appURL(_ app: HarborApp) -> URL? {
        guard var components = URLComponents(string: address) else { return nil }
        // Publisher apps are separate services and may use HTTP on the local network.
        components.scheme = "http"; components.port = app.port; components.path = "/"
        components.query = nil; components.fragment = nil
        return components.url
    }
}
