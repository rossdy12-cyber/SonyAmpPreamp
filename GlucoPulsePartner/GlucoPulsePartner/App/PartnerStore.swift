import BackgroundTasks
import Combine
import Foundation
import SwiftUI
import UIKit
import UserNotifications
import WidgetKit

enum PartnerUnit: String, CaseIterable, Identifiable {
    case mmolL = "mmol/L"
    case mgdL = "mg/dL"
    var id: String { rawValue }
}

enum PartnerTrend: String, Codable {
    case doubleUp = "DoubleUp"
    case singleUp = "SingleUp"
    case fortyFiveUp = "FortyFiveUp"
    case flat = "Flat"
    case fortyFiveDown = "FortyFiveDown"
    case singleDown = "SingleDown"
    case doubleDown = "DoubleDown"

    var arrow: String {
        switch self {
        case .doubleUp: return "↑↑"
        case .singleUp: return "↑"
        case .fortyFiveUp: return "↗"
        case .flat: return "→"
        case .fortyFiveDown: return "↘"
        case .singleDown: return "↓"
        case .doubleDown: return "↓↓"
        }
    }

    var label: String {
        switch self {
        case .doubleUp: return "Rising Rapidly"
        case .singleUp: return "Rising"
        case .fortyFiveUp: return "Rising Slightly"
        case .flat: return "Steady"
        case .fortyFiveDown: return "Falling Slightly"
        case .singleDown: return "Falling"
        case .doubleDown: return "Falling Rapidly"
        }
    }

    static func from(_ raw: Any?) -> PartnerTrend {
        guard let str = raw as? String else { return .flat }
        switch str.lowercased() {
        case "doubleup": return .doubleUp
        case "singleup": return .singleUp
        case "fortyfiveup": return .fortyFiveUp
        case "flat": return .flat
        case "fortyfivedown": return .fortyFiveDown
        case "singledown": return .singleDown
        case "doubledown": return .doubleDown
        default: return .flat
        }
    }
}

struct PartnerReading: Identifiable, Codable, Equatable {
    var id: String { "\(Int(timestamp.timeIntervalSince1970))" }
    var mgdL: Int
    var timestamp: Date
    var trend: PartnerTrend

    var mmolL: Double {
        (Double(mgdL) / 18.0182 * 10).rounded() / 10.0
    }
}

enum PartnerPumpEventKind: String, Codable, CaseIterable, Identifiable {
    case mealBolus = "Meal Bolus"
    case autoCorrection = "Control-IQ Auto Bolus"
    case manualCorrection = "Correction Bolus"
    case basalModulation = "Control-IQ Basal"
    case siteChange = "Cartridge / Site Fill"
    case basalSuspend = "Pump Suspend"

    var id: String { rawValue }

    var symbol: String {
        switch self {
        case .mealBolus: return "drop.fill"
        case .autoCorrection: return "sparkles"
        case .manualCorrection: return "drop.circle.fill"
        case .basalModulation: return "waveform.path.ecg"
        case .siteChange: return "syringe.fill"
        case .basalSuspend: return "pause.circle.fill"
        }
    }
}

struct PartnerPumpEvent: Identifiable, Codable, Equatable {
    var id: String
    var kind: PartnerPumpEventKind
    var timestamp: Date
    var insulinUnits: Double?
    var carbsGrams: Int?
    var basalRate: Double?
    var note: String?
}

struct PartnerPumpStatus: Codable, Equatable {
    var iobUnits: Double = 0.0
    var activeBasalRate: Double = 0.0
    var scheduledBasalRate: Double = 0.0
    var batteryPercent: Int = 0
    var reservoirUnits: Double = 0.0
    var controlIQMode: String = "Syncing t:slim X2…"
    var lastBolusUnits: Double = 0.0
    var lastBolusDate: Date = .distantPast
    var lastSyncDate: Date = .distantPast
    var pumpSerialNumber: String = "t:slim X2 #1333693"
    var bleLogCount: Int = 0
}

@MainActor
final class PartnerStore: ObservableObject {
    static let shared = PartnerStore()
    nonisolated static let bgRefreshTaskIdentifier = "app.truenas.glucopulse.partner.refresh"

    private static let unitKey = "partner.unit"
    private static let lowKey = "partner.lowMgdL"
    private static let highKey = "partner.highMgdL"
    private static let urgentLowKey = "partner.urgentLowMgdL"
    private static let serverURLKey = "partner.serverURL"
    private static let alertsEnabledKey = "partner.alertsEnabled"
    private static let highAlertsKey = "partner.highAlertsEnabled"
    private static let staleAlertsKey = "partner.staleAlertsEnabled"
    private static let snoozeUntilKey = "partner.snoozeUntil"
    private static let readingsCacheKey = "partner.readings.v1"
    private static let pumpCacheKey = "partner.pump.v1"
    private static let eventsCacheKey = "partner.events.v1"
    private static let lastAlertBandKey = "partner.lastAlertBand"
    private static let lastUrgentAtKey = "partner.lastUrgentAt"
    private static let lastLowAtKey = "partner.lastLowAt"
    private static let lastHighAtKey = "partner.lastHighAt"
    private static let lastStaleAtKey = "partner.lastStaleAt"

    @Published var unit: PartnerUnit {
        didSet {
            UserDefaults.standard.set(unit.rawValue, forKey: Self.unitKey)
            syncWidgetSnapshot(reloadTimeline: true)
        }
    }
    @Published var lowMgdL: Int {
        didSet {
            UserDefaults.standard.set(lowMgdL, forKey: Self.lowKey)
            syncWidgetSnapshot(reloadTimeline: true)
        }
    }
    @Published var highMgdL: Int {
        didSet {
            UserDefaults.standard.set(highMgdL, forKey: Self.highKey)
            syncWidgetSnapshot(reloadTimeline: true)
        }
    }
    @Published var urgentLowMgdL: Int {
        didSet { UserDefaults.standard.set(urgentLowMgdL, forKey: Self.urgentLowKey) }
    }
    @Published var serverURL: String {
        didSet {
            UserDefaults.standard.set(serverURL, forKey: Self.serverURLKey)
            syncWidgetSnapshot(reloadTimeline: true)
        }
    }
    @Published var alertsEnabled: Bool {
        didSet {
            UserDefaults.standard.set(alertsEnabled, forKey: Self.alertsEnabledKey)
            if !alertsEnabled {
                UNUserNotificationCenter.current().removeAllDeliveredNotifications()
            }
        }
    }
    @Published var highAlertsEnabled: Bool {
        didSet { UserDefaults.standard.set(highAlertsEnabled, forKey: Self.highAlertsKey) }
    }
    @Published var staleAlertsEnabled: Bool {
        didSet { UserDefaults.standard.set(staleAlertsEnabled, forKey: Self.staleAlertsKey) }
    }
    @Published var snoozedUntil: Date {
        didSet { UserDefaults.standard.set(snoozedUntil.timeIntervalSince1970, forKey: Self.snoozeUntilKey) }
    }

    @Published var readings: [PartnerReading] = [] {
        didSet {
            if let data = try? JSONEncoder().encode(readings) {
                UserDefaults.standard.set(data, forKey: Self.readingsCacheKey)
            }
            syncWidgetSnapshot()
        }
    }
    @Published var pumpStatus: PartnerPumpStatus = PartnerPumpStatus() {
        didSet {
            if let data = try? JSONEncoder().encode(pumpStatus) {
                UserDefaults.standard.set(data, forKey: Self.pumpCacheKey)
            }
            syncWidgetSnapshot()
        }
    }
    @Published var pumpEvents: [PartnerPumpEvent] = [] {
        didSet {
            if let data = try? JSONEncoder().encode(pumpEvents) {
                UserDefaults.standard.set(data, forKey: Self.eventsCacheKey)
            }
        }
    }

    @Published var isSyncing: Bool = false
    @Published var isConnected: Bool = false
    @Published var statusBanner: String = "Connecting to Ross's GlucoPulse Cloud…"
    @Published var lastUpdated: Date?

    private var pollTimer: Timer?
    private var lastAlertBand: String = "normal"
    private var lastUrgentAt: Date = .distantPast
    private var lastLowAt: Date = .distantPast
    private var lastHighAt: Date = .distantPast
    private var lastStaleAt: Date = .distantPast

    private let session: URLSession = {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 10
        cfg.timeoutIntervalForResource = 15
        cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: cfg)
    }()

    init() {
        let d = UserDefaults.standard
        unit = PartnerUnit(rawValue: d.string(forKey: Self.unitKey) ?? "") ?? .mmolL
        lowMgdL = d.object(forKey: Self.lowKey) as? Int ?? 70
        highMgdL = d.object(forKey: Self.highKey) as? Int ?? 198
        urgentLowMgdL = d.object(forKey: Self.urgentLowKey) as? Int ?? 54
        serverURL = d.string(forKey: Self.serverURLKey) ?? "https://glucopulse.nas-server.co.uk"
        alertsEnabled = d.object(forKey: Self.alertsEnabledKey) as? Bool ?? true
        highAlertsEnabled = d.object(forKey: Self.highAlertsKey) as? Bool ?? true
        staleAlertsEnabled = d.object(forKey: Self.staleAlertsKey) as? Bool ?? false
        let snoozeEpoch = d.double(forKey: Self.snoozeUntilKey)
        snoozedUntil = snoozeEpoch > 0 ? Date(timeIntervalSince1970: snoozeEpoch) : .distantPast
        lastAlertBand = d.string(forKey: Self.lastAlertBandKey) ?? "normal"
        let uAt = d.double(forKey: Self.lastUrgentAtKey)
        lastUrgentAt = uAt > 0 ? Date(timeIntervalSince1970: uAt) : .distantPast
        let lAt = d.double(forKey: Self.lastLowAtKey)
        lastLowAt = lAt > 0 ? Date(timeIntervalSince1970: lAt) : .distantPast
        let hAt = d.double(forKey: Self.lastHighAtKey)
        lastHighAt = hAt > 0 ? Date(timeIntervalSince1970: hAt) : .distantPast
        let sAt = d.double(forKey: Self.lastStaleAtKey)
        lastStaleAt = sAt > 0 ? Date(timeIntervalSince1970: sAt) : .distantPast

        if let rData = d.data(forKey: Self.readingsCacheKey),
           let savedR = try? JSONDecoder().decode([PartnerReading].self, from: rData) {
            readings = savedR
        }
        if let pData = d.data(forKey: Self.pumpCacheKey),
           let savedP = try? JSONDecoder().decode(PartnerPumpStatus.self, from: pData) {
            pumpStatus = savedP
        }
        if let eData = d.data(forKey: Self.eventsCacheKey),
           let savedE = try? JSONDecoder().decode([PartnerPumpEvent].self, from: eData) {
            pumpEvents = savedE
        }

        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in }
        scheduleNextBackgroundRefresh()

        pollTimer = Timer.scheduledTimer(withTimeInterval: 45, repeats: true) { [weak self] _ in
            Task { @MainActor in
                await self?.refreshAll()
            }
        }
    }

    var normalizedBaseURL: String {
        var b = serverURL.trimmingCharacters(in: .whitespacesAndNewlines)
        if b.isEmpty || b.contains("glucopulse.nas-server.co.uk") {
            return "https://glucopulse.nas-server.co.uk"
        }
        if !b.lowercased().hasPrefix("http://") && !b.lowercased().hasPrefix("https://") {
            b = "https://" + b
        }
        while b.hasSuffix("/") { b.removeLast() }
        return b
    }

    var latestReading: PartnerReading? {
        readings.max(by: { $0.timestamp < $1.timestamp })
    }

    var isAlertSnoozed: Bool {
        Date() < snoozedUntil
    }

    func snoozeAlerts(minutes: Int = 60) {
        snoozedUntil = Date().addingTimeInterval(Double(minutes * 60))
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: ["partner.alert"])
    }

    func clearSnooze() {
        snoozedUntil = .distantPast
    }

    func formatGlucose(_ mgdL: Int) -> String {
        switch unit {
        case .mmolL:
            return String(format: "%.1f", Double(mgdL) / 18.0182)
        case .mgdL:
            return "\(mgdL)"
        }
    }

    func formatDelta() -> String {
        guard let latest = latestReading else { return "0.0" }
        let prev = readings.reversed().first {
            let dt = latest.timestamp.timeIntervalSince($0.timestamp)
            return dt >= 150 && dt <= 960
        }
        guard let prev else { return "0.0" }
        let diff = latest.mgdL - prev.mgdL
        switch unit {
        case .mmolL:
            return String(format: "%+.1f", Double(diff) / 18.0182)
        case .mgdL:
            return String(format: "%+d", diff)
        }
    }

    func color(for mgdL: Int) -> Color {
        if mgdL <= urgentLowMgdL { return PartnerTheme.urgentRed }
        if mgdL < lowMgdL { return PartnerTheme.lowRed }
        if mgdL > highMgdL { return PartnerTheme.highAmber }
        return PartnerTheme.inRangeGreen
    }

    func readings(inLastHours hours: Int) -> [PartnerReading] {
        let cutoff = Date().addingTimeInterval(Double(-hours * 3600))
        let sub = readings.filter { $0.timestamp >= cutoff }
        return sub.isEmpty ? readings : sub
    }

    func timeInRangePercent(hours: Int) -> Int {
        let pool = readings(inLastHours: hours)
        guard !pool.isEmpty else { return 0 }
        let inRange = pool.filter { $0.mgdL >= lowMgdL && $0.mgdL <= highMgdL }.count
        return Int((Double(inRange) / Double(pool.count) * 100.0).rounded())
    }

    func timeBelowRangePercent(hours: Int) -> Int {
        let pool = readings(inLastHours: hours)
        guard !pool.isEmpty else { return 0 }
        let low = pool.filter { $0.mgdL < lowMgdL }.count
        return Int((Double(low) / Double(pool.count) * 100.0).rounded())
    }

    func timeAboveRangePercent(hours: Int) -> Int {
        let pool = readings(inLastHours: hours)
        guard !pool.isEmpty else { return 0 }
        return max(0, 100 - timeInRangePercent(hours: hours) - timeBelowRangePercent(hours: hours))
    }

    func averageMgdL(hours: Int) -> Int {
        let pool = readings(inLastHours: hours)
        guard !pool.isEmpty else { return 0 }
        let sum = pool.reduce(0) { $0 + $1.mgdL }
        return Int((Double(sum) / Double(pool.count)).rounded())
    }

    func gmiPercent(hours: Int) -> String {
        let pool = readings(inLastHours: hours)
        guard !pool.isEmpty else { return "--%" }
        let gmi = 3.31 + 0.02392 * Double(averageMgdL(hours: hours))
        return String(format: "%.1f%%", gmi)
    }

    var totalDailyInsulin: String {
        let cutoff = Date().addingTimeInterval(-24 * 3600)
        let bolusSum = pumpEvents
            .filter { $0.timestamp >= cutoff }
            .compactMap { $0.insulinUnits }
            .reduce(0, +)
        let basalRate = pumpStatus.scheduledBasalRate > 0 ? pumpStatus.scheduledBasalRate : pumpStatus.activeBasalRate
        return String(format: "%.1f U", bolusSum + basalRate * 24.0)
    }

    func scheduleNextBackgroundRefresh() {
        let req = BGAppRefreshTaskRequest(identifier: Self.bgRefreshTaskIdentifier)
        req.earliestBeginDate = Date(timeIntervalSinceNow: 12 * 60)
        try? BGTaskScheduler.shared.submit(req)
    }

    func handleBackgroundRefresh(_ task: BGAppRefreshTask) async {
        scheduleNextBackgroundRefresh()
        var cancelled = false
        task.expirationHandler = { cancelled = true }
        if !cancelled {
            await refreshAll()
        }
        task.setTaskCompleted(success: !cancelled)
    }

    func refreshAll() async {
        guard !isSyncing else { return }
        isSyncing = true
        defer { isSyncing = false }

        let base = normalizedBaseURL
        var okAny = false

        // 1. Fetch 24h G7 SGVs
        if let sgvURL = URL(string: "\(base)/api/v1/entries/sgv.json?count=650") {
            do {
                let (data, resp) = try await session.data(from: sgvURL)
                if let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode),
                   let arr = try JSONSerialization.jsonObject(with: data) as? [[String: Any]] {
                    var parsed: [PartnerReading] = []
                    for item in arr {
                        guard let sgv = (item["sgv"] as? NSNumber)?.intValue, sgv > 20,
                              let ms = (item["date"] as? NSNumber)?.doubleValue, ms > 0 else { continue }
                        let dt = Date(timeIntervalSince1970: ms / 1000.0)
                        parsed.append(PartnerReading(mgdL: sgv, timestamp: dt, trend: PartnerTrend.from(item["direction"])))
                    }
                    let sorted = parsed.sorted { $0.timestamp < $1.timestamp }
                    var deduped: [PartnerReading] = []
                    for r in sorted {
                        if let prev = deduped.last, r.timestamp.timeIntervalSince(prev.timestamp) < 110 {
                            deduped[deduped.count - 1] = r
                        } else {
                            deduped.append(r)
                        }
                    }
                    if !deduped.isEmpty {
                        let cutoff = Date().addingTimeInterval(-30 * 3600)
                        readings = deduped.filter { $0.timestamp >= cutoff }
                        okAny = true
                    }
                }
            } catch {}
        }

        // 2. Fetch live Tandem BLE Pump telemetry from TrueNAS Bridge + Nightscout fallback
        var updatedPump = pumpStatus
        var gotLiveBlePump = false
        if let bleURL = URL(string: "\(base)/api/ble-devicestatus") {
            if let (data, resp) = try? await session.data(from: bleURL),
               let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode),
               let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               !json.isEmpty {
                updatedPump.iobUnits = (json["iobUnits"] as? NSNumber)?.doubleValue ?? updatedPump.iobUnits
                updatedPump.activeBasalRate = (json["activeBasalRate"] as? NSNumber)?.doubleValue ?? updatedPump.activeBasalRate
                updatedPump.scheduledBasalRate = (json["scheduledBasalRate"] as? NSNumber)?.doubleValue ?? updatedPump.scheduledBasalRate
                updatedPump.reservoirUnits = (json["reservoirUnits"] as? NSNumber)?.doubleValue ?? updatedPump.reservoirUnits
                updatedPump.batteryPercent = (json["batteryPercent"] as? NSNumber)?.intValue ?? updatedPump.batteryPercent
                if let mode = json["controlIQMode"] as? String, !mode.isEmpty {
                    updatedPump.controlIQMode = mode
                }
                if let dev = json["device"] as? String, !dev.isEmpty {
                    updatedPump.pumpSerialNumber = dev
                }
                if let lb = (json["lastBolusUnits"] as? NSNumber)?.doubleValue, lb > 0 {
                    updatedPump.lastBolusUnits = lb
                }
                if let tsStr = json["created_at"] as? String,
                   let dt = ISO8601DateFormatter().date(from: tsStr) {
                    updatedPump.lastSyncDate = dt
                } else {
                    updatedPump.lastSyncDate = Date()
                }
                gotLiveBlePump = true
                okAny = true
            }
        }

        if !gotLiveBlePump, let nsStatusURL = URL(string: "\(base)/api/v1/devicestatus.json?count=3") {
            if let (data, resp) = try? await session.data(from: nsStatusURL),
               let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode),
               let arr = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] {
                for entry in arr {
                    if let pump = entry["pump"] as? [String: Any] {
                        if let iobDict = pump["iob"] as? [String: Any] {
                            updatedPump.iobUnits = (iobDict["bolusiob"] as? NSNumber)?.doubleValue
                                ?? (iobDict["iob"] as? NSNumber)?.doubleValue ?? updatedPump.iobUnits
                        }
                        updatedPump.reservoirUnits = (pump["reservoir"] as? NSNumber)?.doubleValue ?? updatedPump.reservoirUnits
                        if let batt = pump["battery"] as? [String: Any] {
                            updatedPump.batteryPercent = (batt["percent"] as? NSNumber)?.intValue ?? updatedPump.batteryPercent
                        }
                        if let st = pump["status"] as? [String: Any] {
                            updatedPump.controlIQMode = (st["status"] as? String) ?? updatedPump.controlIQMode
                            updatedPump.activeBasalRate = (st["activeBasalRate"] as? NSNumber)?.doubleValue ?? updatedPump.activeBasalRate
                        }
                        updatedPump.lastSyncDate = Date()
                        okAny = true
                        break
                    }
                }
            }
        }

        // 3. Fetch decoded BLE pump events + Nightscout treatments
        var mergedEvents: [String: PartnerPumpEvent] = [:]
        let iso = ISO8601DateFormatter()
        let isoFrac = ISO8601DateFormatter()
        isoFrac.formatOptions = [.withInternetDateTime, .withFractionalSeconds]

        if let bleEvURL = URL(string: "\(base)/api/tandem-source/events") {
            if let (data, resp) = try? await session.data(from: bleEvURL),
               let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode),
               let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let arr = json["events"] as? [[String: Any]] {
                for item in arr {
                    guard let id = item["id"] as? String else { continue }
                    let rawType = (item["type"] as? String) ?? ""
                    let tsStr = (item["timestamp"] as? String) ?? ""
                    let dt = isoFrac.date(from: tsStr) ?? iso.date(from: tsStr) ?? Date()
                    let ins = (item["insulinUnits"] as? NSNumber)?.doubleValue
                    let carbs = (item["carbsGrams"] as? NSNumber)?.intValue
                    let basal = (item["basalRate"] as? NSNumber)?.doubleValue
                    let note = item["note"] as? String
                    let kind: PartnerPumpEventKind
                    if rawType.lowercased().contains("auto") { kind = .autoCorrection }
                    else if (ins ?? 0) > 0 || rawType.lowercased().contains("bolus") { kind = .mealBolus }
                    else if rawType.lowercased().contains("suspend") { kind = .basalSuspend }
                    else if rawType.lowercased().contains("site") || rawType.lowercased().contains("cartridge") { kind = .siteChange }
                    else { kind = .basalModulation }

                    mergedEvents[id] = PartnerPumpEvent(
                        id: id,
                        kind: kind,
                        timestamp: dt,
                        insulinUnits: ins,
                        carbsGrams: carbs,
                        basalRate: basal,
                        note: note
                    )
                }
                okAny = true
            }
        }

        if let treatURL = URL(string: "\(base)/api/v1/treatments.json?count=45") {
            if let (data, resp) = try? await session.data(from: treatURL),
               let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode),
               let arr = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] {
                for item in arr {
                    let id = (item["_id"] as? String) ?? UUID().uuidString
                    if mergedEvents[id] != nil { continue }
                    let eventTypeStr = ((item["eventType"] as? String) ?? "").lowercased()
                    let createdAt = (item["created_at"] as? String) ?? ""
                    let dt = isoFrac.date(from: createdAt) ?? iso.date(from: createdAt) ?? Date()
                    let ins = (item["insulin"] as? NSNumber)?.doubleValue
                    let carbs = (item["carbs"] as? NSNumber)?.intValue
                    let rate = (item["rate"] as? NSNumber)?.doubleValue ?? (item["absolute"] as? NSNumber)?.doubleValue
                    let notes = item["notes"] as? String
                    let kind: PartnerPumpEventKind
                    if eventTypeStr.contains("correction") { kind = .autoCorrection }
                    else if (ins ?? 0) > 0 { kind = (carbs ?? 0) > 0 ? .mealBolus : .manualCorrection }
                    else if eventTypeStr.contains("site") || eventTypeStr.contains("insulin change") { kind = .siteChange }
                    else if rate == 0 { kind = .basalSuspend }
                    else if rate != nil || eventTypeStr.contains("basal") { kind = .basalModulation }
                    else { continue }

                    mergedEvents[id] = PartnerPumpEvent(
                        id: id,
                        kind: kind,
                        timestamp: dt,
                        insulinUnits: ins,
                        carbsGrams: carbs,
                        basalRate: rate,
                        note: notes
                    )
                }
            }
        }

        if let tsStatusURL = URL(string: "\(base)/api/tandem-source/status") {
            if let (data, resp) = try? await session.data(from: tsStatusURL),
               let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode),
               let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                if let cnt = (json["bleStoredCount"] as? NSNumber)?.intValue {
                    updatedPump.bleLogCount = cnt
                }
            }
        }

        let sortedEvents = mergedEvents.values.sorted { $0.timestamp > $1.timestamp }
        if !sortedEvents.isEmpty {
            pumpEvents = Array(sortedEvents.prefix(200))
            if let latestBolus = pumpEvents.first(where: { ($0.insulinUnits ?? 0) > 0.05 }) {
                updatedPump.lastBolusUnits = latestBolus.insulinUnits ?? updatedPump.lastBolusUnits
                updatedPump.lastBolusDate = latestBolus.timestamp
            }
        }

        pumpStatus = updatedPump
        isConnected = okAny
        if okAny {
            lastUpdated = Date()
            let f = DateFormatter()
            f.timeStyle = .short
            statusBanner = "Ross's Live Telemetry · Updated \(f.string(from: Date()))"
            checkPartnerAlerts()
            syncWidgetSnapshot(reloadTimeline: true)
        } else {
            statusBanner = "Offline · Retrying connection to GlucoPulse Cloud…"
        }
    }

    func syncWidgetSnapshot(reloadTimeline: Bool = false) {
        let sixHourCutoff = Date().addingTimeInterval(-6.5 * 3600)
        let recent: [PartnerSharedReading] = readings
            .filter { $0.timestamp >= sixHourCutoff }
            .suffix(96)
            .map { r in
                PartnerSharedReading(
                    id: r.timestamp.timeIntervalSince1970 * 1000.0,
                    date: r.timestamp,
                    mgdl: Double(r.mgdL),
                    direction: r.trend.rawValue
                )
            }
        let sharedPump = PartnerSharedPump(
            iobUnits: pumpStatus.iobUnits,
            activeBasalRate: pumpStatus.activeBasalRate,
            scheduledBasalRate: pumpStatus.scheduledBasalRate,
            reservoirUnits: pumpStatus.reservoirUnits,
            batteryPercent: pumpStatus.batteryPercent,
            controlIQMode: pumpStatus.controlIQMode,
            lastBolusUnits: pumpStatus.lastBolusUnits,
            updatedAt: pumpStatus.lastSyncDate == .distantPast ? Date() : pumpStatus.lastSyncDate
        )
        let snap = PartnerSharedSnapshot(
            updatedAt: Date(),
            isMmolL: unit == .mmolL,
            lowMgdL: lowMgdL,
            highMgdL: highMgdL,
            serverURL: normalizedBaseURL,
            readings: recent,
            pump: sharedPump
        )
        PartnerSharedBridge.save(snap)
        if reloadTimeline {
            WidgetCenter.shared.reloadAllTimelines()
        }
    }

    func sendTestAlert() {
        let content = UNMutableNotificationContent()
        if let latest = latestReading {
            content.title = "GlucoPulse Partner Connected (\(formatGlucose(latest.mgdL)) \(unit.rawValue) \(latest.trend.arrow))"
            content.body = "Ross's live G7 & t:slim X2 alerts are active. Active IOB: \(String(format: "%.2f U", pumpStatus.iobUnits))."
        } else {
            content.title = "GlucoPulse Partner Test Alert"
            content.body = "Notifications are enabled on this iPhone."
        }
        content.sound = .default
        let req = UNNotificationRequest(identifier: "partner.test.\(Int(Date().timeIntervalSince1970))", content: content, trigger: nil)
        UNUserNotificationCenter.current().add(req)
    }

    private func checkPartnerAlerts() {
        guard alertsEnabled, !isAlertSnoozed, let latest = latestReading else { return }
        let now = Date()
        let ageSec = now.timeIntervalSince(latest.timestamp)
        let d = UserDefaults.standard

        if ageSec > 25 * 60 {
            guard staleAlertsEnabled, now.timeIntervalSince(lastStaleAt) >= 60 * 60 else { return }
            lastStaleAt = now
            d.set(now.timeIntervalSince1970, forKey: Self.lastStaleAtKey)
            let content = UNMutableNotificationContent()
            content.title = "Ross's CGM Signal Delayed (\(Int(ageSec / 60))m ago)"
            content.body = "Last reading was \(formatGlucose(latest.mgdL)) \(unit.rawValue) \(latest.trend.arrow)."
            content.sound = .default
            UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "partner.alert", content: content, trigger: nil))
            return
        }

        let content = UNMutableNotificationContent()
        if latest.mgdL <= urgentLowMgdL {
            guard now.timeIntervalSince(lastUrgentAt) >= 15 * 60 else { return }
            lastAlertBand = "urgentLow"
            lastUrgentAt = now
            d.set(lastAlertBand, forKey: Self.lastAlertBandKey)
            d.set(now.timeIntervalSince1970, forKey: Self.lastUrgentAtKey)
            content.title = "URGENT LOW: Ross is \(formatGlucose(latest.mgdL)) \(unit.rawValue) \(latest.trend.arrow)"
            content.body = "Dexcom G7 is \(latest.trend.label.lowercased()). Active pump IOB: \(String(format: "%.2f U", pumpStatus.iobUnits))."
            content.sound = .default
        } else if latest.mgdL < lowMgdL {
            guard now.timeIntervalSince(lastLowAt) >= 30 * 60 else { return }
            lastAlertBand = "low"
            lastLowAt = now
            d.set(lastAlertBand, forKey: Self.lastAlertBandKey)
            d.set(now.timeIntervalSince1970, forKey: Self.lastLowAtKey)
            content.title = "Low Glucose: Ross is \(formatGlucose(latest.mgdL)) \(unit.rawValue) \(latest.trend.arrow)"
            content.body = "Below target range. Active IOB: \(String(format: "%.2f U", pumpStatus.iobUnits))."
            content.sound = .default
        } else if latest.mgdL > highMgdL {
            guard highAlertsEnabled, lastAlertBand != "high", now.timeIntervalSince(lastHighAt) >= 60 * 60 else { return }
            lastAlertBand = "high"
            lastHighAt = now
            d.set(lastAlertBand, forKey: Self.lastAlertBandKey)
            d.set(now.timeIntervalSince1970, forKey: Self.lastHighAtKey)
            content.title = "High Glucose: Ross is \(formatGlucose(latest.mgdL)) \(unit.rawValue) \(latest.trend.arrow)"
            content.body = "Above target range. Active IOB: \(String(format: "%.2f U", pumpStatus.iobUnits))."
            content.sound = .default
        } else {
            if lastAlertBand != "normal" {
                lastAlertBand = "normal"
                d.set(lastAlertBand, forKey: Self.lastAlertBandKey)
                UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: ["partner.alert"])
            }
            return
        }

        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "partner.alert", content: content, trigger: nil))
    }
}
