import SwiftUI
import WidgetKit

// MARK: - Live Nightscout + Shared Keychain Widget Client

enum GlucoWidgetNetwork {
    static var accessGroup: String { GlucoSharedBridge.defaultAccessGroup }

    private static let session: URLSession = {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 4.0
        cfg.timeoutIntervalForResource = 4.5
        cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        cfg.urlCache = nil
        return URLSession(configuration: cfg)
    }()

    static func normalizeBase(_ raw: String) -> String {
        var b = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if b.isEmpty || b.contains("100.85.127.42") || b.contains("100.64.0.4") || b.contains("glucopulse.nas-server.co.uk") {
            return "https://glucopulse.nas-server.co.uk"
        }
        if !b.contains("://") { b = "https://" + b }
        while b.hasSuffix("/") { b.removeLast() }
        return b
    }

    static func deduplicateReadings(_ items: [GlucoSharedReading]) -> [GlucoSharedReading] {
        let sorted = items.sorted { $0.date < $1.date }
        var result: [GlucoSharedReading] = []
        for item in sorted {
            if let last = result.last, item.date.timeIntervalSince(last.date) < 120 {
                // Keep the latest reading in the same 2-minute window
                result[result.count - 1] = item
            } else {
                result.append(item)
            }
        }
        return Array(result.suffix(96))
    }

    static func fetchEntry(completion: @escaping (GlucoseWidgetEntry) -> Void) {
        let now = Date()
        let cachedSnap = GlucoSharedBridge.load(accessGroup: accessGroup)
        let isMmolL = cachedSnap?.isMmolL ?? true
        let lowMgdL = Double(cachedSnap?.lowMgdL ?? 70)
        let highMgdL = Double(cachedSnap?.highMgdL ?? 198)
        let base = normalizeBase(cachedSnap?.nightscoutURL ?? "https://glucopulse.nas-server.co.uk")

        let group = DispatchGroup()
        let lock = NSLock()
        var netReadings: [GlucoSharedReading] = []
        var netPump: GlucoSharedPump?
        var nsFallbackPump: GlucoSharedPump?

        // 1. Fetch 6+ hours of SGV readings
        if let sgvURL = URL(string: "\(base)/api/v1/entries/sgv.json?count=210") {
            group.enter()
            var req = URLRequest(url: sgvURL)
            req.setValue("application/json", forHTTPHeaderField: "Accept")
            req.setValue("close", forHTTPHeaderField: "Connection")
            session.dataTask(with: req) { data, resp, _ in
                defer { group.leave() }
                guard let data,
                      let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode),
                      let arr = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return }
                var parsed: [GlucoSharedReading] = []
                for e in arr {
                    guard let sgv = (e["sgv"] as? NSNumber)?.doubleValue,
                          let ms = (e["date"] as? NSNumber)?.doubleValue,
                          sgv > 20 else { continue }
                    let dir = (e["direction"] as? String) ?? "Flat"
                    parsed.append(GlucoSharedReading(id: ms, date: Date(timeIntervalSince1970: ms / 1000.0), mgdl: sgv, direction: dir))
                }
                lock.lock()
                netReadings = parsed
                lock.unlock()
            }.resume()
        }

        // 2. Fetch live Tandem BLE pump telemetry from TrueNAS Bridge
        if let blePumpURL = URL(string: "\(base)/api/ble-devicestatus") {
            group.enter()
            var req = URLRequest(url: blePumpURL)
            req.setValue("application/json", forHTTPHeaderField: "Accept")
            req.setValue("close", forHTTPHeaderField: "Connection")
            session.dataTask(with: req) { data, resp, _ in
                defer { group.leave() }
                guard let data,
                      let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode),
                      let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      !json.isEmpty else { return }
                var p = GlucoSharedPump()
                p.iobUnits = (json["iobUnits"] as? NSNumber)?.doubleValue ?? 0
                p.activeBasalRate = (json["activeBasalRate"] as? NSNumber)?.doubleValue ?? 0
                p.scheduledBasalRate = (json["scheduledBasalRate"] as? NSNumber)?.doubleValue ?? 0
                p.reservoirUnits = (json["reservoirUnits"] as? NSNumber)?.doubleValue ?? 0
                p.batteryPercent = (json["batteryPercent"] as? NSNumber)?.intValue ?? 0
                p.controlIQMode = (json["controlIQMode"] as? String) ?? "Control-IQ"
                p.lastBolusUnits = (json["lastBolusUnits"] as? NSNumber)?.doubleValue ?? 0
                if let tsStr = json["created_at"] as? String,
                   let dt = ISO8601DateFormatter().date(from: tsStr) {
                    p.updatedAt = dt
                } else {
                    p.updatedAt = now
                }
                if p.hasTelemetry {
                    lock.lock()
                    netPump = p
                    lock.unlock()
                }
            }.resume()
        }

        // 3. Parallel fallback to Nightscout /api/v1/devicestatus.json
        if let nsPumpURL = URL(string: "\(base)/api/v1/devicestatus.json?count=2") {
            group.enter()
            var req = URLRequest(url: nsPumpURL)
            req.setValue("application/json", forHTTPHeaderField: "Accept")
            req.setValue("close", forHTTPHeaderField: "Connection")
            session.dataTask(with: req) { data, resp, _ in
                defer { group.leave() }
                guard let data,
                      let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode),
                      let arr = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return }
                for entry in arr {
                    if let pump = entry["pump"] as? [String: Any] {
                        var p = GlucoSharedPump()
                        if let iobDict = pump["iob"] as? [String: Any] {
                            p.iobUnits = (iobDict["bolusiob"] as? NSNumber)?.doubleValue
                                ?? (iobDict["iob"] as? NSNumber)?.doubleValue ?? 0
                        }
                        p.reservoirUnits = (pump["reservoir"] as? NSNumber)?.doubleValue ?? 0
                        if let batt = pump["battery"] as? [String: Any] {
                            p.batteryPercent = (batt["percent"] as? NSNumber)?.intValue ?? 0
                        }
                        if let st = pump["status"] as? [String: Any] {
                            p.controlIQMode = (st["status"] as? String) ?? "Control-IQ"
                            p.activeBasalRate = (st["activeBasalRate"] as? NSNumber)?.doubleValue ?? 0
                        }
                        p.updatedAt = now
                        if p.hasTelemetry {
                            lock.lock()
                            nsFallbackPump = p
                            lock.unlock()
                            break
                        }
                    }
                }
            }.resume()
        }

        group.notify(queue: .global(qos: .userInitiated)) {
            let combinedRaw = (cachedSnap?.readings ?? []) + netReadings
            let finalReadings = deduplicateReadings(combinedRaw)

            let finalPump: GlucoSharedPump
            if let np = netPump, np.hasTelemetry {
                if let cp = cachedSnap?.pump, cp.hasTelemetry, cp.updatedAt > np.updatedAt {
                    finalPump = cp
                } else {
                    finalPump = np
                }
            } else if let cp = cachedSnap?.pump, cp.hasTelemetry {
                finalPump = cp
            } else if let fp = nsFallbackPump, fp.hasTelemetry {
                finalPump = fp
            } else {
                finalPump = GlucoSharedPump()
            }

            if !finalReadings.isEmpty || finalPump.hasTelemetry {
                let updatedSnap = GlucoSharedSnapshot(
                    updatedAt: now,
                    isMmolL: isMmolL,
                    lowMgdL: Int(lowMgdL),
                    highMgdL: Int(highMgdL),
                    nightscoutURL: base,
                    readings: finalReadings,
                    pump: finalPump
                )
                GlucoSharedBridge.save(updatedSnap, accessGroup: accessGroup)
            }

            let entry = GlucoseWidgetEntry(
                date: now,
                isMmolL: isMmolL,
                lowMgdl: lowMgdL,
                highMgdl: highMgdL,
                readings: finalReadings,
                pump: finalPump,
                errorText: finalReadings.isEmpty ? "Syncing live G7 / Nightscout…" : nil
            )
            completion(entry)
        }
    }
}

// MARK: - Timeline Entry

struct GlucoseWidgetEntry: TimelineEntry {
    let date: Date
    let isMmolL: Bool
    let lowMgdl: Double
    let highMgdl: Double
    let readings: [GlucoSharedReading]
    let pump: GlucoSharedPump
    let errorText: String?

    var latest: GlucoSharedReading? { readings.last }

    var previous: GlucoSharedReading? {
        guard let l = latest else { return nil }
        return readings.reversed().first {
            let dt = l.date.timeIntervalSince($0.date)
            return dt >= 150 && dt <= 960
        }
    }

    var deltaText: String {
        guard let l = latest, let p = previous else { return "" }
        let diffMgdl = l.mgdl - p.mgdl
        if isMmolL {
            return String(format: "%+.1f", diffMgdl / 18.0182)
        } else {
            return String(format: "%+.0f", diffMgdl)
        }
    }

    var isStale: Bool {
        guard let l = latest else { return true }
        return date.timeIntervalSince(l.date) > 18 * 60
    }

    var agoText: String {
        guard let l = latest else { return "" }
        let m = max(0, Int(date.timeIntervalSince(l.date) / 60))
        return m < 1 ? "now" : "\(m)m ago"
    }

    var unitText: String { isMmolL ? "mmol/L" : "mg/dL" }

    var timeInRangePercent: Int {
        guard !readings.isEmpty else { return 0 }
        let inRange = readings.filter { $0.mgdl >= lowMgdl && $0.mgdl <= highMgdl }.count
        return Int((Double(inRange) / Double(readings.count) * 100.0).rounded())
    }

    var averageText: String {
        guard !readings.isEmpty else { return "--" }
        let avg = readings.map { $0.mgdl }.reduce(0, +) / Double(readings.count)
        return valueText(avg)
    }

    func readings(lastHours: Double) -> [GlucoSharedReading] {
        let cutoff = (latest?.date ?? date).addingTimeInterval(-lastHours * 3600)
        let sub = readings.filter { $0.date >= cutoff }
        return sub.isEmpty ? Array(readings.suffix(36)) : sub
    }

    func valueText(_ mgdl: Double) -> String {
        if isMmolL {
            return String(format: "%.1f", mgdl / 18.0182)
        }
        return String(format: "%.0f", mgdl)
    }

    func arrow(_ direction: String) -> String {
        switch direction {
        case "DoubleUp": return "⇈"
        case "SingleUp": return "↑"
        case "FortyFiveUp": return "↗"
        case "Flat": return "→"
        case "FortyFiveDown": return "↘"
        case "SingleDown": return "↓"
        case "DoubleDown": return "⇊"
        default: return "→"
        }
    }

    func color(for r: GlucoSharedReading) -> Color {
        if isStale { return Color(white: 0.65) }
        if r.mgdl <= 54 { return Color(red: 0.92, green: 0.16, blue: 0.26) }
        if r.mgdl < lowMgdl { return Color(red: 0.98, green: 0.34, blue: 0.36) }
        if r.mgdl > highMgdl { return Color(red: 0.98, green: 0.68, blue: 0.16) }
        return Color(red: 0.18, green: 0.86, blue: 0.48)
    }

    static func sample() -> GlucoseWidgetEntry {
        if let snap = GlucoSharedBridge.load(), !snap.readings.isEmpty {
            return GlucoseWidgetEntry(
                date: Date(),
                isMmolL: snap.isMmolL,
                lowMgdl: Double(snap.lowMgdL),
                highMgdl: Double(snap.highMgdL),
                readings: snap.readings,
                pump: snap.pump,
                errorText: nil
            )
        }
        let now = Date()
        var rs: [GlucoSharedReading] = []
        for i in 0..<36 {
            let t = now.addingTimeInterval(Double(i - 35) * 300)
            let v = 124.0 + 24.0 * sin(Double(i) / 5.0)
            rs.append(GlucoSharedReading(id: t.timeIntervalSince1970 * 1000, date: t, mgdl: v, direction: "Flat"))
        }
        let pump = GlucoSharedPump(
            iobUnits: 1.65,
            activeBasalRate: 0.95,
            scheduledBasalRate: 0.85,
            reservoirUnits: 152,
            batteryPercent: 85,
            controlIQMode: "Control-IQ Active",
            lastBolusUnits: 2.8,
            updatedAt: now
        )
        return GlucoseWidgetEntry(date: now, isMmolL: true, lowMgdl: 70, highMgdl: 198, readings: rs, pump: pump, errorText: nil)
    }
}

// MARK: - Static TimelineProvider (Zero AppIntents / linkd Failures)

struct GlucoseStaticProvider: TimelineProvider {
    func placeholder(in context: Context) -> GlucoseWidgetEntry {
        GlucoseWidgetEntry.sample()
    }

    func getSnapshot(in context: Context, completion: @escaping (GlucoseWidgetEntry) -> Void) {
        if context.isPreview, let cached = GlucoSharedBridge.load(), !cached.readings.isEmpty {
            completion(GlucoseWidgetEntry(
                date: Date(),
                isMmolL: cached.isMmolL,
                lowMgdl: Double(cached.lowMgdL),
                highMgdl: Double(cached.highMgdL),
                readings: cached.readings,
                pump: cached.pump,
                errorText: nil
            ))
            return
        }
        GlucoWidgetNetwork.fetchEntry { completion($0) }
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<GlucoseWidgetEntry>) -> Void) {
        GlucoWidgetNetwork.fetchEntry { entry in
            let next = Calendar.current.date(byAdding: .minute, value: 5, to: Date()) ?? Date().addingTimeInterval(300)
            completion(Timeline(entries: [entry], policy: .after(next)))
        }
    }
}

// MARK: - Sparkline View

struct Sparkline: View {
    let readings: [GlucoSharedReading]
    let lowMgdl: Double
    let highMgdl: Double
    let lineColor: Color

    private var lo: Double { min(readings.map { $0.mgdl }.min() ?? lowMgdl, lowMgdl) - 10 }
    private var hi: Double { max(readings.map { $0.mgdl }.max() ?? highMgdl, highMgdl) + 10 }

    private func yFor(_ mgdl: Double, height: CGFloat) -> CGFloat {
        let span = max(hi - lo, 1)
        return height - CGFloat((mgdl - lo) / span) * height
    }

    private func points(in size: CGSize) -> [CGPoint] {
        guard let first = readings.first, let last = readings.last else { return [] }
        let t0 = first.date.timeIntervalSince1970
        let tspan = max(last.date.timeIntervalSince1970 - t0, 1)
        return readings.map { r in
            let x = CGFloat((r.date.timeIntervalSince1970 - t0) / tspan) * size.width
            return CGPoint(x: x, y: yFor(r.mgdl, height: size.height))
        }
    }

    var body: some View {
        GeometryReader { geo in
            let pts = points(in: geo.size)
            let bandTop = yFor(highMgdl, height: geo.size.height)
            let bandBottom = yFor(lowMgdl, height: geo.size.height)
            ZStack {
                RoundedRectangle(cornerRadius: 4)
                    .fill(Color.green.opacity(0.14))
                    .frame(width: geo.size.width, height: max(bandBottom - bandTop, 1))
                    .position(x: geo.size.width / 2, y: (bandTop + bandBottom) / 2)

                Path { p in
                    for (i, q) in pts.enumerated() {
                        if i == 0 { p.move(to: q) } else { p.addLine(to: q) }
                    }
                }
                .stroke(lineColor, style: StrokeStyle(lineWidth: 2.2, lineCap: .round, lineJoin: .round))

                if let last = pts.last {
                    Circle()
                        .fill(lineColor)
                        .frame(width: 7, height: 7)
                        .position(last)
                }
            }
        }
    }
}

// MARK: - Primary CGM + Pump Widget Views

struct GlucoseWidgetView: View {
    @Environment(\.widgetFamily) var family
    let entry: GlucoseWidgetEntry

    private let cyanColor = Color(red: 0.62, green: 0.78, blue: 0.94)
    private let boneColor = Color(red: 0.94, green: 0.89, blue: 0.88)
    private let ashColor = Color(red: 0.64, green: 0.55, blue: 0.57)

    var body: some View {
        switch family {
        case .accessoryInline:
            inlineView
        case .accessoryCircular:
            circularView
        case .accessoryRectangular:
            rectangularView
        case .systemMedium:
            mediumView
        case .systemLarge:
            largeView
        default:
            smallView
        }
    }

    private var noData: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text("GLUCOPULSE").font(.system(size: 10, weight: .heavy, design: .serif)).foregroundStyle(ashColor)
            Text("Syncing…").font(.system(size: 16, weight: .bold, design: .serif)).foregroundStyle(boneColor)
            Text(entry.errorText ?? "Connecting to TrueNAS Nightscout")
                .font(.caption2)
                .foregroundStyle(ashColor)
                .lineLimit(2)
        }
    }

    private var smallView: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 4) {
                Circle()
                    .fill(entry.isStale ? Color.yellow : Color.green)
                    .frame(width: 6, height: 6)
                Text("GLUCOPULSE")
                    .font(.system(size: 9, weight: .heavy, design: .serif))
                    .foregroundStyle(ashColor)
                Spacer()
                Text(entry.agoText)
                    .font(.system(size: 10, weight: .medium, design: .rounded))
                    .foregroundStyle(ashColor)
            }

            if let l = entry.latest {
                HStack(alignment: .firstTextBaseline, spacing: 3) {
                    Text(entry.valueText(l.mgdl))
                        .font(.system(size: 36, weight: .black, design: .serif))
                        .minimumScaleFactor(0.6)
                        .lineLimit(1)
                    Text(entry.arrow(l.direction))
                        .font(.system(size: 21, weight: .bold))
                }
                .foregroundStyle(entry.color(for: l))

                HStack(spacing: 4) {
                    Text(entry.deltaText.isEmpty ? entry.unitText : "\(entry.deltaText) \(entry.unitText)")
                        .font(.system(size: 11, weight: .semibold, design: .monospaced))
                        .foregroundStyle(boneColor.opacity(0.9))
                    Spacer()
                }

                Sparkline(
                    readings: entry.readings(lastHours: 2.5),
                    lowMgdl: entry.lowMgdl,
                    highMgdl: entry.highMgdl,
                    lineColor: entry.color(for: l)
                )
                .frame(height: 26)
                .padding(.top, 2)

                if entry.pump.hasTelemetry {
                    HStack(spacing: 4) {
                        Image(systemName: "drop.fill")
                            .font(.system(size: 8))
                            .foregroundStyle(cyanColor)
                        Text(String(format: "IOB %.2fU", entry.pump.iobUnits))
                            .font(.system(size: 10, weight: .bold, design: .monospaced))
                            .foregroundStyle(cyanColor)
                        Spacer()
                        if entry.pump.batteryPercent > 0 {
                            Text("\(entry.pump.batteryPercent)%")
                                .font(.system(size: 9, weight: .semibold, design: .monospaced))
                                .foregroundStyle(ashColor)
                        }
                    }
                }
            } else {
                Spacer()
                noData
                Spacer()
            }
        }
    }

    private var mediumView: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 4) {
                    Circle()
                        .fill(entry.isStale ? Color.yellow : Color.green)
                        .frame(width: 6, height: 6)
                    Text("GLUCOPULSE")
                        .font(.system(size: 10, weight: .heavy, design: .serif))
                        .foregroundStyle(ashColor)
                }

                if let l = entry.latest {
                    HStack(alignment: .firstTextBaseline, spacing: 3) {
                        Text(entry.valueText(l.mgdl))
                            .font(.system(size: 38, weight: .black, design: .serif))
                            .minimumScaleFactor(0.6)
                            .lineLimit(1)
                        Text(entry.arrow(l.direction))
                            .font(.system(size: 22, weight: .bold))
                    }
                    .foregroundStyle(entry.color(for: l))

                    Text("\(entry.deltaText.isEmpty ? entry.unitText : "\(entry.deltaText) \(entry.unitText)") · \(entry.agoText)")
                        .font(.system(size: 11, weight: .medium, design: .monospaced))
                        .foregroundStyle(ashColor)
                        .lineLimit(1)

                    Spacer(minLength: 2)

                    if entry.pump.hasTelemetry {
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Label(String(format: "%.2f U", entry.pump.iobUnits), systemImage: "drop.fill")
                                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                                    .foregroundStyle(cyanColor)
                                if entry.pump.activeBasalRate > 0 {
                                    Text(String(format: "%.2f U/h", entry.pump.activeBasalRate))
                                        .font(.system(size: 10, weight: .semibold, design: .monospaced))
                                        .foregroundStyle(Color(red: 0.75, green: 0.54, blue: 0.92))
                                }
                            }
                            HStack(spacing: 6) {
                                if entry.pump.reservoirUnits > 0 {
                                    Text("\(Int(entry.pump.reservoirUnits))U cart")
                                        .font(.system(size: 9, weight: .medium, design: .monospaced))
                                        .foregroundStyle(ashColor)
                                }
                                if entry.pump.batteryPercent > 0 {
                                    Text("⚡\(entry.pump.batteryPercent)%")
                                        .font(.system(size: 9, weight: .medium, design: .monospaced))
                                        .foregroundStyle(ashColor)
                                }
                            }
                        }
                    } else {
                        Text("TIR \(entry.timeInRangePercent)% · Avg \(entry.averageText)")
                            .font(.system(size: 10, weight: .semibold, design: .monospaced))
                            .foregroundStyle(cyanColor)
                    }
                } else {
                    noData
                }
            }
            .frame(maxWidth: 142, alignment: .leading)

            if let l = entry.latest {
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("LAST 3 HOURS")
                            .font(.system(size: 9, weight: .heavy, design: .serif))
                            .foregroundStyle(ashColor)
                        Spacer()
                        Text("TIR \(entry.timeInRangePercent)%")
                            .font(.system(size: 10, weight: .bold, design: .monospaced))
                            .foregroundStyle(.green)
                    }
                    Sparkline(
                        readings: entry.readings(lastHours: 3.0),
                        lowMgdl: entry.lowMgdl,
                        highMgdl: entry.highMgdl,
                        lineColor: entry.color(for: l)
                    )
                }
            }
        }
    }

    private var largeView: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let l = entry.latest {
                HStack(alignment: .center) {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 5) {
                            Circle()
                                .fill(entry.isStale ? Color.yellow : Color.green)
                                .frame(width: 7, height: 7)
                            Text("DEXCOM G7 + T:SLIM X2")
                                .font(.system(size: 10, weight: .heavy, design: .serif))
                                .foregroundStyle(ashColor)
                        }
                        HStack(alignment: .firstTextBaseline, spacing: 4) {
                            Text(entry.valueText(l.mgdl))
                                .font(.system(size: 46, weight: .black, design: .serif))
                            Text(entry.arrow(l.direction))
                                .font(.system(size: 26, weight: .bold))
                            Text(entry.unitText)
                                .font(.system(size: 13, weight: .semibold, design: .monospaced))
                                .foregroundStyle(ashColor)
                        }
                        .foregroundStyle(entry.color(for: l))
                    }
                    Spacer()
                    VStack(alignment: .trailing, spacing: 3) {
                        if !entry.deltaText.isEmpty {
                            Text("\(entry.deltaText) \(entry.unitText)")
                                .font(.system(size: 13, weight: .bold, design: .monospaced))
                                .foregroundStyle(boneColor)
                        }
                        Text(entry.agoText)
                            .font(.system(size: 12, weight: .medium, design: .rounded))
                            .foregroundStyle(ashColor)
                        Text("TIR \(entry.timeInRangePercent)% · Avg \(entry.averageText)")
                            .font(.system(size: 11, weight: .bold, design: .monospaced))
                            .foregroundStyle(.green)
                    }
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text("LAST 6 HOURS")
                        .font(.system(size: 9, weight: .heavy, design: .serif))
                        .foregroundStyle(ashColor)
                    Sparkline(
                        readings: entry.readings(lastHours: 6.0),
                        lowMgdl: entry.lowMgdl,
                        highMgdl: entry.highMgdl,
                        lineColor: entry.color(for: l)
                    )
                }
                .frame(maxHeight: .infinity)

                if entry.pump.hasTelemetry {
                    HStack(spacing: 8) {
                        statPill(title: "ACTIVE IOB", value: String(format: "%.2f U", entry.pump.iobUnits), color: cyanColor)
                        statPill(title: "BASAL", value: String(format: "%.2f U/h", entry.pump.activeBasalRate), color: Color(red: 0.75, green: 0.54, blue: 0.92))
                        statPill(title: "CARTRIDGE", value: "\(Int(entry.pump.reservoirUnits)) U", color: .green)
                        statPill(title: "BATTERY", value: "\(entry.pump.batteryPercent)%", color: .orange)
                    }
                }
            } else {
                Spacer()
                noData
                Spacer()
            }
        }
    }

    private func statPill(title: String, value: String, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.system(size: 8, weight: .bold, design: .serif))
                .foregroundStyle(ashColor)
            Text(value)
                .font(.system(size: 12, weight: .bold, design: .monospaced))
                .foregroundStyle(color)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 5)
        .padding(.horizontal, 7)
        .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
    }

    private var circularView: some View {
        ZStack {
            AccessoryWidgetBackground()
            if let l = entry.latest {
                VStack(spacing: -1) {
                    Text("\(entry.valueText(l.mgdl))\(entry.arrow(l.direction))")
                        .font(.system(size: 14, weight: .black, design: .rounded))
                        .minimumScaleFactor(0.6)
                    if entry.pump.iobUnits > 0 {
                        Text(String(format: "%.1fU", entry.pump.iobUnits))
                            .font(.system(size: 9, weight: .bold, design: .rounded))
                            .foregroundStyle(.secondary)
                    } else {
                        Text(entry.agoText)
                            .font(.system(size: 8, weight: .medium, design: .rounded))
                            .foregroundStyle(.secondary)
                    }
                }
            } else {
                Text("--")
            }
        }
    }

    private var rectangularView: some View {
        VStack(alignment: .leading, spacing: 2) {
            if let l = entry.latest {
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text("\(entry.valueText(l.mgdl)) \(entry.arrow(l.direction))")
                        .font(.system(.headline, design: .rounded).weight(.black))
                    if entry.pump.iobUnits > 0 {
                        Text(String(format: "IOB %.1fU", entry.pump.iobUnits))
                            .font(.system(size: 11, weight: .semibold, design: .rounded))
                    } else {
                        Text("\(entry.unitText) · \(entry.agoText)")
                            .font(.caption2)
                    }
                }
                Sparkline(
                    readings: entry.readings(lastHours: 3.0),
                    lowMgdl: entry.lowMgdl,
                    highMgdl: entry.highMgdl,
                    lineColor: .white
                )
                .frame(height: 22)
            } else {
                Text("GlucoPulse: syncing…")
            }
        }
    }

    private var inlineView: some View {
        if let l = entry.latest {
            let iobPart = entry.pump.iobUnits > 0 ? String(format: " · IOB %.1fU", entry.pump.iobUnits) : ""
            return Text("🩸 \(entry.valueText(l.mgdl)) \(entry.arrow(l.direction)) (\(entry.agoText))\(iobPart)")
        }
        return Text("GlucoPulse: syncing…")
    }
}

// MARK: - Dedicated Tandem t:slim X2 Pump Telemetry Widget

struct PumpTelemetryWidgetView: View {
    @Environment(\.widgetFamily) var family
    let entry: GlucoseWidgetEntry

    private let cyanColor = Color(red: 0.62, green: 0.78, blue: 0.94)
    private let purpleColor = Color(red: 0.75, green: 0.54, blue: 0.92)
    private let boneColor = Color(red: 0.94, green: 0.89, blue: 0.88)
    private let ashColor = Color(red: 0.64, green: 0.55, blue: 0.57)

    var body: some View {
        if family == .systemMedium {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("TANDEM T:SLIM X2")
                        .font(.system(size: 9, weight: .heavy, design: .serif))
                        .foregroundStyle(ashColor)
                    Text(String(format: "%.2f U", entry.pump.iobUnits))
                        .font(.system(size: 32, weight: .black, design: .serif))
                        .foregroundStyle(cyanColor)
                    Text("Active Insulin on Board")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(ashColor)
                    Spacer(minLength: 2)
                    Text(entry.pump.controlIQMode.isEmpty ? "Control-IQ Active" : entry.pump.controlIQMode)
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(purpleColor)
                        .lineLimit(1)
                }
                Spacer()
                VStack(alignment: .leading, spacing: 6) {
                    pumpRow(icon: "waveform.path.ecg", label: "Basal", value: String(format: "%.2f U/hr", entry.pump.activeBasalRate), color: purpleColor)
                    pumpRow(icon: "syringe.fill", label: "Cartridge", value: "\(Int(entry.pump.reservoirUnits)) U", color: .green)
                    pumpRow(icon: "bolt.fill", label: "Battery", value: "\(entry.pump.batteryPercent)%", color: .orange)
                    if let l = entry.latest {
                        pumpRow(icon: "drop.fill", label: "G7 CGM", value: "\(entry.valueText(l.mgdl)) \(entry.arrow(l.direction))", color: entry.color(for: l))
                    }
                }
            }
        } else {
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("T:SLIM X2")
                        .font(.system(size: 9, weight: .heavy, design: .serif))
                        .foregroundStyle(ashColor)
                    Spacer()
                    Text("\(entry.pump.batteryPercent)%")
                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                        .foregroundStyle(.orange)
                }
                Text(String(format: "%.2f U", entry.pump.iobUnits))
                    .font(.system(size: 30, weight: .black, design: .serif))
                    .foregroundStyle(cyanColor)
                    .minimumScaleFactor(0.7)
                    .lineLimit(1)
                Text("Active IOB")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(ashColor)
                Spacer(minLength: 2)
                HStack {
                    Text(String(format: "%.2f U/h", entry.pump.activeBasalRate))
                        .font(.system(size: 11, weight: .bold, design: .monospaced))
                        .foregroundStyle(purpleColor)
                    Spacer()
                    Text("\(Int(entry.pump.reservoirUnits))U")
                        .font(.system(size: 11, weight: .bold, design: .monospaced))
                        .foregroundStyle(.green)
                }
            }
        }
    }

    private func pumpRow(icon: String, label: String, value: String, color: Color) -> some View {
        HStack(spacing: 6) {
            Image(systemName: icon)
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(color)
                .frame(width: 14)
            Text(label)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(ashColor)
            Spacer()
            Text(value)
                .font(.system(size: 11, weight: .bold, design: .monospaced))
                .foregroundStyle(boneColor)
        }
    }
}

// MARK: - Widget Definitions

private let widgetGradient = LinearGradient(
    colors: [
        Color(red: 0.025, green: 0.010, blue: 0.016),
        Color(red: 0.115, green: 0.032, blue: 0.058)
    ],
    startPoint: .topLeading,
    endPoint: .bottomTrailing
)

struct GlucoPulseGlucoseWidget: Widget {
    let kind = "GlucoPulseGlucoseWidget"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: GlucoseStaticProvider()) { entry in
            GlucoseWidgetView(entry: entry)
                .containerBackground(for: .widget) {
                    widgetGradient
                }
        }
        .configurationDisplayName("GlucoPulse CGM & IOB")
        .description("Live Dexcom G7 glucose, trend arrow, 3h/6h graph, and Tandem t:slim X2 IOB telemetry.")
        .supportedFamilies([
            .systemSmall,
            .systemMedium,
            .systemLarge,
            .accessoryCircular,
            .accessoryRectangular,
            .accessoryInline
        ])
    }
}

struct GlucoPulsePumpWidget: Widget {
    let kind = "GlucoPulsePumpWidget"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: GlucoseStaticProvider()) { entry in
            PumpTelemetryWidgetView(entry: entry)
                .containerBackground(for: .widget) {
                    widgetGradient
                }
        }
        .configurationDisplayName("GlucoPulse t:slim X2 Pump")
        .description("Live Tandem t:slim X2 Active IOB, Control-IQ Basal rate, Cartridge insulin, and Battery.")
        .supportedFamilies([
            .systemSmall,
            .systemMedium
        ])
    }
}

@main
struct GlucoPulseWidgetBundle: WidgetBundle {
    var body: some Widget {
        GlucoPulseGlucoseWidget()
        GlucoPulsePumpWidget()
    }
}
