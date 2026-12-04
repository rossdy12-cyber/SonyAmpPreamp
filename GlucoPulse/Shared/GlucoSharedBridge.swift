import Foundation
import Security

struct GlucoSharedReading: Identifiable, Codable, Equatable {
    var id: Double // milliseconds since 1970
    var date: Date
    var mgdl: Double
    var direction: String
}

struct GlucoSharedPump: Codable, Equatable {
    var iobUnits: Double = 0
    var activeBasalRate: Double = 0
    var scheduledBasalRate: Double = 0
    var reservoirUnits: Double = 0
    var batteryPercent: Int = 0
    var controlIQMode: String = ""
    var lastBolusUnits: Double = 0
    var updatedAt: Date = .distantPast

    var hasTelemetry: Bool {
        iobUnits > 0 || activeBasalRate > 0 || reservoirUnits > 0 || batteryPercent > 0
    }
}

struct GlucoSharedSnapshot: Codable {
    var updatedAt: Date
    var isMmolL: Bool
    var lowMgdL: Int
    var highMgdL: Int
    var nightscoutURL: String
    var readings: [GlucoSharedReading]
    var pump: GlucoSharedPump
}

enum GlucoSharedBridge {
    static let defaultAccessGroup = "G42YL9QS8W.app.truenas.glucopulse"
    private static let serviceName = "app.truenas.glucopulse.shared.v2"
    private static let accountName = "widgetSnapshot"
    private static let fallbackDefaultsKey = "glucopulse.sharedSnapshot.v2"

    static func save(_ snapshot: GlucoSharedSnapshot, accessGroup: String = defaultAccessGroup) {
        guard let data = try? JSONEncoder().encode(snapshot) else { return }
        UserDefaults.standard.set(data, forKey: fallbackDefaultsKey)

        let baseQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: serviceName,
            kSecAttrAccount as String: accountName,
            kSecAttrAccessGroup as String: accessGroup
        ]
        SecItemDelete(baseQuery as CFDictionary)

        var addQuery = baseQuery
        addQuery[kSecValueData as String] = data
        addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        let status = SecItemAdd(addQuery as CFDictionary, nil)
        if status != errSecSuccess {
            // Fallback without explicit access group (e.g. simulator)
            let localQuery: [String: Any] = [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: serviceName,
                kSecAttrAccount as String: accountName
            ]
            SecItemDelete(localQuery as CFDictionary)
            var addLocal = localQuery
            addLocal[kSecValueData as String] = data
            addLocal[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
            SecItemAdd(addLocal as CFDictionary, nil)
        }
    }

    static func load(accessGroup: String = defaultAccessGroup) -> GlucoSharedSnapshot? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: serviceName,
            kSecAttrAccount as String: accountName,
            kSecAttrAccessGroup as String: accessGroup,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecSuccess,
           let data = item as? Data,
           let snap = try? JSONDecoder().decode(GlucoSharedSnapshot.self, from: data) {
            return snap
        }

        let localQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: serviceName,
            kSecAttrAccount as String: accountName,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        if SecItemCopyMatching(localQuery as CFDictionary, &item) == errSecSuccess,
           let data = item as? Data,
           let snap = try? JSONDecoder().decode(GlucoSharedSnapshot.self, from: data) {
            return snap
        }

        if let data = UserDefaults.standard.data(forKey: fallbackDefaultsKey),
           let snap = try? JSONDecoder().decode(GlucoSharedSnapshot.self, from: data) {
            return snap
        }
        return nil
    }
}
