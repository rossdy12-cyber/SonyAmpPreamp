import SwiftUI
import Combine

// MARK: - RGB FORGE remote (drive the PC lighting from the phone)

@MainActor
final class RGBRemoteManager: ObservableObject {
    @Published var loaded = false
    @Published var loading = false
    @Published var statusMessage = "Standby"
    @Published var error: String?
    @Published var devices: [RGBDevice] = []
    @Published var selectedDevices: Set<Int> = []
    @Published var color = Color(red: 1.0, green: 0.09, blue: 0.27)
    @Published var effect = "static"
    @Published var speed: Double = 50
    @Published var brightness: Double = 80
    @Published var cgmLink = false
    @Published var cgmAlarmActive = false
    @Published var cgmMmol: Double?

    struct RGBDevice: Identifiable {
        var id: Int { index }
        let index: Int
        let name: String
        let vendor: String
        let type: String
        let ledCount: Int
        let zones: [ZoneInfo]
        struct ZoneInfo: Identifiable {
            var id: String { "\(name)-\(leds)" }
            let name: String
            let leds: Int
            let min: Int
            let max: Int
        }
    }

    private var cancellables = Set<AnyCancellable>()

    var hexColor: String {
        if let c = UIColor(color).cgColor.components, c.count >= 3 {
            let r = Int(max(0, min(255, c[0] * 255)))
            let g = Int(max(0, min(255, c[1] * 255)))
            let b = Int(max(0, min(255, c[2] * 255)))
            return String(format: "#%02x%02x%02x", r, g, b)
        }
        return "#ff1744"
    }

    func refresh() async {
        loading = true
        defer { loading = false }
        let base = JarvisSyncManager.shared.serverHost.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        guard let url = URL(string: "\(base)/api/rgb/state") else { return }
        do {
            var req = URLRequest(url: url)
            req.timeoutInterval = 12
            let (data, resp) = try await URLSession.shared.data(for: req)
            guard let http = resp as? HTTPURLResponse, http.statusCode == 200,
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                error = "Forge unreachable"
                return
            }
            error = nil
            loaded = true
            let devsJSON = json["devices"] as? [[String: Any]] ?? []
            devices = devsJSON.compactMap { d in
                guard let idx = d["index"] as? Int else { return nil }
                let zones = (d["zones"] as? [[String: Any]] ?? []).compactMap { z -> RGBDevice.ZoneInfo? in
                    guard let zn = z["name"] as? String else { return nil }
                    return RGBDevice.ZoneInfo(name: zn, leds: z["leds"] as? Int ?? 0, min: z["min"] as? Int ?? 0, max: z["max"] as? Int ?? 0)
                }
                return RGBDevice(index: idx, name: d["name"] as? String ?? "Device", vendor: d["vendor"] as? String ?? "", type: d["type"] as? String ?? "", ledCount: d["ledCount"] as? Int ?? 0, zones: zones)
            }
            if let cfg = json["config"] as? [String: Any] {
                if let hex = cfg["color"] as? String {
                    color = colorFromHex(hex)
                }
                effect = cfg["effect"] as? String ?? "static"
                speed = cfg["speed"] as? Double ?? Double(cfg["speed"] as? Int ?? 50)
                brightness = cfg["brightness"] as? Double ?? Double(cfg["brightness"] as? Int ?? 80)
            }
            cgmLink = json["cgmLink"] as? Bool ?? false
            cgmAlarmActive = json["cgmAlarmActive"] as? Bool ?? false
            cgmMmol = json["cgmMmol"] as? Double
        } catch {
            self.error = error.localizedDescription
        }
    }

    func apply(_ patch: [String: Any], status: String) async {
        statusMessage = status
        let base = JarvisSyncManager.shared.serverHost.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        guard let url = URL(string: "\(base)/api/rgb/set") else { return }
        do {
            var req = URLRequest(url: url)
            req.httpMethod = "POST"
            req.timeoutInterval = 15
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try JSONSerialization.data(withJSONObject: patch)
            let (_, resp) = try await URLSession.shared.data(for: req)
            let ok = (resp as? HTTPURLResponse)?.statusCode == 200
            statusMessage = ok ? status + " ✓" : "Forge rejected the command"
            await refresh()
        } catch {
            statusMessage = "FAILED: \(error.localizedDescription)"
        }
    }

    func applyPreset(_ name: String) async {
        let base = JarvisSyncManager.shared.serverHost.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        guard let url = URL(string: "\(base)/api/rgb/preset") else { return }
        statusMessage = "Conjuring \(name)…"
        do {
            var req = URLRequest(url: url)
            req.httpMethod = "POST"
            req.timeoutInterval = 15
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try JSONSerialization.data(withJSONObject: ["name": name])
            let (_, resp) = try await URLSession.shared.data(for: req)
            let ok = (resp as? HTTPURLResponse)?.statusCode == 200
            statusMessage = ok ? "Preset forged ✓" : "Forge rejected the preset"
            await refresh()
        } catch {
            statusMessage = "FAILED: \(error.localizedDescription)"
        }
    }

    private func colorFromHex(_ hex: String) -> Color {
        var h = hex.trimmingCharacters(in: .whitespaces)
        if h.hasPrefix("#") { h.removeFirst() }
        guard h.count == 6, let n = UInt32(h, radix: 16) else { return Color.red }
        return Color(red: Double((n >> 16) & 255) / 255, green: Double((n >> 8) & 255) / 255, blue: Double(n & 255) / 255)
    }
}

struct RGBRemoteView: View {
    @EnvironmentObject var sync: JarvisSyncManager
    @StateObject private var rgb = RGBRemoteManager()
    @State private var showAll = false

    private let crimson = Color(red: 1.0, green: 0.09, blue: 0.27)
    private let bgDark = Color(red: 0.04, green: 0.01, blue: 0.02)

    private let effects: [(String, String)] = [
        ("static", "◼ STATIC"), ("breathing", "◐ BREATHING"), ("pulse", "◉ PULSE"),
        ("rainbow", "RAINBOW"), ("wave", "〰 WAVE"), ("off", "⏻ VOID")
    ]
    private let presets: [(String, String)] = [
        ("blood-moon", "BLOOD MOON"), ("void", "VOID"), ("blood-raven", "BLOOD RAVEN"),
        ("ghost", "GHOST"), ("chaos", "CHAOS")
    ]

    var body: some View {
        NavigationView {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    header

                    PCard(title: "FORGE COLOR") {
                        HStack {
                            ColorPicker("", selection: $rgb.color, supportsOpacity: false)
                                .labelsHidden()
                                .scaleEffect(1.4)
                            Spacer()
                            Button {
                                Task { await rgb.apply(["color": rgb.hexColor, "effect": "static"], status: "Forging color") }
                            } label: {
                                Text("FORGE COLOR")
                                    .font(.system(.caption, design: .monospaced).weight(.bold))
                                    .padding(.vertical, 8).padding(.horizontal, 16)
                                    .background(crimson).foregroundColor(.white).cornerRadius(6)
                            }
                        }
                    }

                    PCard(title: "EFFECTS") {
                        VStack(alignment: .leading, spacing: 8) {
                            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                                ForEach(effects, id: \.0) { eff in
                                    Button {
                                        Task {
                                            await rgb.apply(["effect": eff.0, "color": rgb.hexColor, "speed": rgb.speed, "brightness": rgb.brightness], status: "Effect: \(eff.1)")
                                        }
                                    } label: {
                                        Text(eff.1)
                                            .font(.system(size: 11, design: .monospaced).weight(.bold))
                                            .frame(maxWidth: .infinity)
                                            .padding(.vertical, 9)
                                            .background(rgb.effect == eff.0 ? crimson : Color.white.opacity(0.08))
                                            .foregroundColor(rgb.effect == eff.0 ? .white : .gray)
                                            .cornerRadius(6)
                                    }
                                }
                            }
                            HStack {
                                Text("SPD \(Int(rgb.speed))%")
                                    .font(.system(size: 9, design: .monospaced)).foregroundColor(.gray)
                                Slider(value: $rgb.speed, in: 0...100) { editing in
                                    if !editing { Task { await rgb.apply(["speed": rgb.speed], status: "Speed set") } }
                                }.tint(crimson)
                            }
                            HStack {
                                Text("BRI \(Int(rgb.brightness))%")
                                    .font(.system(size: 9, design: .monospaced)).foregroundColor(.gray)
                                Slider(value: $rgb.brightness, in: 5...100) { editing in
                                    if !editing { Task { await rgb.apply(["brightness": rgb.brightness], status: "Brightness set") } }
                                }.tint(crimson)
                            }
                        }
                    }

                    PCard(title: "GOTHIC PRESETS") {
                        VStack(alignment: .leading, spacing: 8) {
                            ForEach(presets, id: \.0) { preset in
                                Button {
                                    Task { await rgb.applyPreset(preset.0) }
                                } label: {
                                    HStack {
                                        Circle().fill(presetColor(preset.0)).frame(width: 12, height: 12)
                                        Text(preset.1)
                                            .font(.system(size: 11, design: .monospaced).weight(.bold))
                                            .foregroundColor(.white)
                                        Spacer()
                                        Image(systemName: "chevron.right").font(.caption2).foregroundColor(.gray)
                                    }
                                    .padding(.vertical, 10).padding(.horizontal, 12)
                                    .background(Color.white.opacity(0.05)).cornerRadius(6)
                                }
                            }
                        }
                    }

                    PCard(title: "DEVICES") {
                        VStack(alignment: .leading, spacing: 8) {
                            ForEach(rgb.devices) { dev in
                                Button {
                                    Task {
                                        var sel = rgb.selectedDevices
                                        if sel.contains(dev.index) { sel.remove(dev.index) } else { sel.insert(dev.index) }
                                        rgb.selectedDevices = sel
                                        await rgb.apply(["devices": Array(sel.isEmpty ? Set(rgb.devices.map(\.index)) : sel)], status: "Devices updated")
                                    }
                                } label: {
                                    HStack(spacing: 10) {
                                        Image(systemName: rgb.selectedDevices.contains(dev.index) ? "checkmark.circle.fill" : "circle")
                                            .foregroundColor(rgb.selectedDevices.contains(dev.index) ? .green : .gray)
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text((dev.vendor.isEmpty ? "" : dev.vendor + " ") + dev.name)
                                                .font(.system(size: 12, design: .monospaced).weight(.bold))
                                                .foregroundColor(.white)
                                            Text("\(dev.type) · \(dev.ledCount) LEDs" + (dev.zones.isEmpty ? "" : " · " + dev.zones.map { $0.name + " (\($0.leds))" }.joined(separator: ", ")))
                                                .font(.system(size: 9, design: .monospaced))
                                                .foregroundColor(.gray)
                                        }
                                        Spacer()
                                    }
                                    .padding(.vertical, 9).padding(.horizontal, 12)
                                    .background(Color.white.opacity(0.05)).cornerRadius(6)
                                }
                            }
                            if !rgb.devices.isEmpty {
                                Button("FORGE ALL DEVICES") {
                                    Task { await rgb.apply(["devices": []], status: "Forging all devices") }
                                }
                                .font(.system(.caption2, design: .monospaced).weight(.bold))
                                .foregroundColor(crimson)
                            }
                        }
                    }

                    PCard(title: "CGM LINK") {
                        VStack(alignment: .leading, spacing: 6) {
                            Toggle(isOn: Binding(
                                get: { rgb.cgmLink },
                                set: { on in
                                    rgb.cgmLink = on
                                    Task { await rgb.apply(["cgmLink": on], status: on ? "CGM LINK engaged" : "CGM LINK released") }
                                }
                            )) {
                                Text("Low alarm — red & blue at ≤4.0 mmol/L")
                                    .font(.system(size: 11, design: .monospaced))
                                    .foregroundColor(.white)
                            }.tint(crimson)
                            if rgb.cgmAlarmActive {
                                Text("LOW ALARM ACTIVE (\(rgb.cgmMmol.map { String(format: "%.1f", $0) } ?? "?") mmol/L)")
                                    .font(.system(size: 10, design: .monospaced).weight(.bold))
                                    .foregroundColor(.red)
                            } else if rgb.cgmLink {
                                Text("watching (\(rgb.cgmMmol.map { String(format: "%.1f", $0) } ?? "—") mmol/L)")
                                    .font(.system(size: 10, design: .monospaced))
                                    .foregroundColor(.gray)
                            }
                        }
                    }

                    if let err = rgb.error {
                        Text(err)
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundColor(.orange)
                    }
                    Text(rgb.statusMessage)
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundColor(.gray)
                }
                .padding()
            }
            .background(bgDark.ignoresSafeArea())
            .navigationBarHidden(true)
            .task { await rgb.refresh() }
            .refreshable { await rgb.refresh() }
        }
    }

    private var header: some View {
        HStack {
            Circle().fill(sync.isConnected ? Color.green : Color.orange).frame(width: 10, height: 10)
            Text("RGB FORGE // REMOTE")
                .font(.system(.caption, design: .monospaced).weight(.bold))
                .foregroundColor(crimson)
            Spacer()
            Button {
                Task { await rgb.refresh() }
            } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundColor(crimson)
            }
        }
    }

    private func presetColor(_ name: String) -> Color {
        switch name {
        case "blood-moon": return Color(red: 1.0, green: 0.09, blue: 0.27)
        case "void": return Color(red: 0.23, green: 0.04, blue: 0.09)
        case "blood-raven": return Color(red: 0.83, green: 0, blue: 0)
        case "ghost": return Color(red: 0, green: 0.9, blue: 1.0)
        default: return Color(red: 1.0, green: 0.4, blue: 0.7)
        }
    }
}

private struct PCard<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title)
                .font(.system(size: 10, design: .monospaced).weight(.heavy))
                .foregroundColor(crimson2)
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(Color.black.opacity(0.5))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(crimson2.opacity(0.35), lineWidth: 1))
    }
    private var crimson2: Color { Color(red: 1.0, green: 0.09, blue: 0.27) }
}
