import SwiftUI

// MARK: - PC POWER // Warden bridge (wake / unlock / lock the PC from the phone)

struct PCPowerView: View {
    @EnvironmentObject var sync: JarvisSyncManager
    @State private var pin = UserDefaults.standard.string(forKey: "warden_pin") ?? ""
    @State private var busy = false
    @State private var status = "Standby — the bridge runs on the PC"
    @State private var locked = false
    @State private var online = false
    @State private var timer: Timer?

    private let crimson = Color(red: 1.0, green: 0.09, blue: 0.27)
    private let bgDark = Color(red: 0.04, green: 0.01, blue: 0.02)

    private var bridgeBase: String {
        // derive the agent URL from the connected PC host (agent lives on :9090)
        if let url = URL(string: sync.serverHost), let host = url.host {
            return "http://\(host):9090"
        }
        return "http://192.168.0.185:9090"
    }

    var body: some View {
        NavigationView {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    HStack {
                        Circle().fill(online ? Color.green : Color.red).frame(width: 10, height: 10)
                        Text("WARDEN BRIDGE // PC POWER")
                            .font(.system(.caption, design: .monospaced).weight(.bold))
                            .foregroundColor(crimson)
                        Spacer()
                        Button {
                            Task { await probe() }
                        } label: {
                            Image(systemName: "arrow.clockwise").foregroundColor(crimson)
                        }
                    }

                    Text(status)
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundColor(.gray)

                    if !pin.isEmpty {
                        VStack(spacing: 10) {
                            actionButton(icon: "sun.max.fill", label: "WAKE SCREEN", color: .orange) {
                                await call("api/power/wake", pin: nil)
                            }
                            actionButton(icon: "lock.open.fill", label: "UNLOCK PC", color: .green) {
                                await call("api/power/unlock", pin: pin)
                            }
                            actionButton(icon: "lock.fill", label: "LOCK PC", color: crimson) {
                                await call("api/power/lock", pin: nil)
                            }
                        }
                    } else {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("ENTER YOUR WINDOWS PIN")
                                .font(.system(size: 10, design: .monospaced).weight(.bold))
                                .foregroundColor(crimson)
                            SecureField("Windows PIN", text: $pin)
                                .font(.system(size: 14, design: .monospaced))
                                .textFieldStyle(.roundedBorder)
                                .keyboardType(.numberPad)
                            Button {
                                UserDefaults.standard.set(pin, forKey: "warden_pin")
                                status = "PIN saved on this iPhone."
                                Task { await probe() }
                            } label: {
                                Text("SAVE PIN")
                                    .font(.system(.caption, design: .monospaced).weight(.bold))
                                    .padding(.vertical, 8).padding(.horizontal, 16)
                                    .background(crimson).foregroundColor(.white).cornerRadius(6)
                            }
                            Text("Stored only on this iPhone. It is sent to the bridge only when you tap UNLOCK.")
                                .font(.system(size: 9, design: .monospaced))
                                .foregroundColor(.gray)
                        }
                    }

                    Text("The bridge agent runs on the PC as SYSTEM and types the PIN into the secure lock screen. Requires the engine task (WardenBridge) — auto-starts at boot.")
                        .font(.system(size: 9, design: .monospaced))
                        .foregroundColor(.gray)
                }
                .padding()
            }
            .background(bgDark.ignoresSafeArea())
            .navigationBarHidden(true)
        }
        .onAppear {
            if pin.isEmpty {
                pin = UserDefaults.standard.string(forKey: "warden_pin") ?? ""
            }
            Task { await probe() }
            timer?.invalidate()
            timer = Timer.scheduledTimer(withTimeInterval: 12.0, repeats: true) { _ in
                Task { @MainActor in await probe() }
            }
        }
        .onDisappear { timer?.invalidate() }
    }

    private func actionButton(icon: String, label: String, color: Color, action: @escaping () async -> Void) -> some View {
        Button {
            Task { await action() }
        } label: {
            HStack {
                Image(systemName: icon).frame(width: 24)
                Text(label)
                    .font(.system(size: 13, design: .monospaced).weight(.bold))
                    .foregroundColor(.white)
                Spacer()
                if busy { ProgressView().tint(.white) }
            }
            .padding(.vertical, 13).padding(.horizontal, 14)
            .background(color.opacity(0.85)).cornerRadius(8)
        }
    }

    private func probe() async {
        guard let url = URL(string: "\(bridgeBase)/") else { return }
        do {
            var req = URLRequest(url: url)
            req.timeoutInterval = 5
            let (data, resp) = try await URLSession.shared.data(for: req)
            guard let http = resp as? HTTPURLResponse, http.statusCode == 200,
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                online = false
                status = "Bridge unreachable (is the PC awake?)"
                return
            }
            online = true
            locked = json["locked"] as? Bool ?? false
            status = locked ? "PC is LOCKED — unlock when ready" : "PC is UNLOCKED"
        } catch {
            online = false
            status = "Bridge unreachable"
        }
    }

    private func call(_ path: String, pin: String?) async {
        busy = true
        defer { busy = false }
        var urlString = "\(bridgeBase)/\(path)"
        if let p = pin, !p.isEmpty {
            urlString += "?pin=\(p.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? p)"
        }
        guard let url = URL(string: urlString) else { return }
        do {
            var req = URLRequest(url: url)
            req.timeoutInterval = 20
            let (data, resp) = try await URLSession.shared.data(for: req)
            guard let http = resp as? HTTPURLResponse, http.statusCode == 200,
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                status = "Command failed"
                return
            }
            let msg = json["message"] as? String ?? (json["error"] as? String) ?? "done"
            status = msg
            await probe()
        } catch {
            status = "FAILED: \(error.localizedDescription)"
        }
    }
}
