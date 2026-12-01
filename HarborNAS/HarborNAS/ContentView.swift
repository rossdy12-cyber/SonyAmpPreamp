import SwiftUI

private let harborBackground = Color(red: 0.09, green: 0.10, blue: 0.18)
private let card = Color.white.opacity(0.08)
private let muted = Color(red: 0.78, green: 0.74, blue: 0.83)
private let accent = Color(red: 0.96, green: 0.66, blue: 0.78)

struct ContentView: View {
    @EnvironmentObject private var model: HarborModel
    @State private var password = ""
    @State private var pending: PendingAction?
    @Environment(\.openURL) private var openURL
    struct PendingAction: Identifiable {
        let app: HarborApp
        let operation: String
        var id: String { "\(app.id)-\(operation)" }
    }
    var body: some View {
        ZStack {
            harborBackground.ignoresSafeArea()
            RadialGradient(colors: [.purple.opacity(0.5), .clear], center: .topTrailing, startRadius: 0, endRadius: 480).ignoresSafeArea()
            if model.connected { dashboard } else { login }
        }
        .alert(item: $pending) { item in
            Alert(title: Text(item.operation == "remove" ? "Remove \(item.app.title)?" : "Install \(item.app.title)?"),
                  message: Text(item.operation == "remove" ? "The container will be removed. Its data remains on disk." : "This downloads an image and exposes port \(item.app.port) on your network. App data is stored on the system disk."),
                  primaryButton: .destructive(Text(item.operation == "remove" ? "Remove" : "Install")) {
                      Task { await model.perform(item.app, item.operation) }
                  }, secondaryButton: .cancel())
        }
    }
    private var login: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                brand
                Spacer().frame(height: 20)
                Text("YOUR PERSONAL CLOUD").font(.caption.bold()).tracking(2).foregroundColor(accent)
                Text("Welcome home.").font(.system(size: 38, weight: .bold, design: .rounded))
                Text("Connect to your Harbor NAS on your local network.").foregroundColor(muted)
                TextField("https://192.168.1.50:8443", text: $model.address).keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled().fieldStyle()
                TextField("Certificate SHA-256 fingerprint", text: $model.fingerprint, axis: .vertical).lineLimit(2...3).textInputAutocapitalization(.characters).autocorrectionDisabled().fieldStyle()
                SecureField("Harbor dashboard password", text: $password).textContentType(.password).fieldStyle()
                Button {
                    let value = password; password = ""
                    Task { await model.connect(password: value) }
                } label: { HStack { Text(model.busy ? "Connecting…" : "Connect"); Spacer(); Image(systemName: "arrow.right") }.fontWeight(.semibold).padding(15).background(LinearGradient(colors: [.pink.opacity(0.8), .purple], startPoint: .leading, endPoint: .trailing)).cornerRadius(12) }
                .disabled(model.busy || password.isEmpty)
                if let error = model.error { Text(error).font(.caption).foregroundColor(.orange) }
                Text("On your NAS, run sudo harbor-nas-fingerprint and compare the fingerprint before connecting. Your password is not saved on the phone.").font(.caption).foregroundColor(muted)
            }.padding(24)
        }
    }
    private var dashboard: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                HStack { brand; Spacer(); Button("Sign out") { Task { await model.signOut() } }.font(.caption).foregroundColor(muted) }
                HStack {
                    VStack(alignment: .leading, spacing: 7) {
                        Text("YOUR PERSONAL CLOUD").font(.caption2.bold()).tracking(2).foregroundColor(accent)
                        Text("Welcome home.").font(.system(size: 34, weight: .bold, design: .rounded))
                        Text(model.status?.hostname ?? "Your NAS").font(.subheadline).foregroundColor(muted)
                    }
                    Spacer()
                    Circle().fill(LinearGradient(colors: [.orange, .pink, .purple], startPoint: .topLeading, endPoint: .bottomTrailing)).frame(width: 75, height: 75).shadow(color: .pink.opacity(0.4), radius: 25)
                }.padding(.vertical, 14)
                if let error = model.error { Text(error).font(.caption).foregroundColor(.orange) }
                if let status = model.status {
                    VStack(spacing: 12) {
                        metric(status.storageScope, used: status.storageUsed, total: status.storageTotal)
                        metric("Memory", used: status.memoryUsed, total: status.memoryTotal)
                        HStack { Text("CPU load · 1 minute"); Spacer(); Text(String(format: "%.2f · %d CPUs", status.cpuLoad, status.cpuCount)).foregroundColor(muted) }.font(.subheadline)
                        if !status.dockerAvailable { Text("Docker is unavailable on the NAS.").font(.caption).foregroundColor(.orange) }
                    }.cardStyle()
                } else { ProgressView().frame(maxWidth: .infinity).cardStyle() }
                HStack { Text("Your apps").font(.title3.bold()); Spacer(); Button("Refresh") { Task { await model.refresh() } }.font(.caption).foregroundColor(accent) }
                if model.apps.isEmpty { Text("No apps installed yet. Choose one from the library below.").font(.subheadline).foregroundColor(muted).frame(maxWidth: .infinity, alignment: .leading).cardStyle() }
                ForEach(model.apps) { app in appRow(app, installed: true) }
                Text("App library").font(.title3.bold()).padding(.top, 8)
                Text("Apps run on your NAS. Review security and data needs before installing.").font(.caption).foregroundColor(muted)
                ForEach(model.catalog.filter { candidate in !model.apps.contains(where: { $0.id == candidate.id }) }) { app in appRow(app, installed: false) }
                Text("Harbor NAS · Experimental · Keep independent backups").font(.caption2).foregroundColor(muted).padding(.top)
            }.padding(22)
        }.refreshable { await model.refresh() }
    }
    private var brand: some View { HStack(spacing: 9) { Image(systemName: "house.fill").font(.caption).padding(10).background(LinearGradient(colors: [.orange, .pink, .purple], startPoint: .topLeading, endPoint: .bottomTrailing)).cornerRadius(11); Text("harbor").fontWeight(.bold) } }
    private func metric(_ title: String, used: Double, total: Double) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack { Text(title); Spacer(); Text("\(bytes(used)) / \(bytes(total))").foregroundColor(muted) }.font(.subheadline)
            ProgressView(value: total > 0 ? min(used / total, 1) : 0).tint(accent)
        }
    }
    private func bytes(_ value: Double) -> String { ByteCountFormatter.string(fromByteCount: Int64(value), countStyle: .binary) }
    private func appRow(_ app: HarborApp, installed: Bool) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top) {
                Text(app.icon).font(.title3.bold()).frame(width: 42, height: 42).background(.purple.opacity(0.55)).cornerRadius(12)
                VStack(alignment: .leading, spacing: 4) { Text(app.title).fontWeight(.semibold); Text(app.description).font(.caption).foregroundColor(muted) }
                Spacer()
                if let state = app.state { Text(state).font(.caption2).foregroundColor(state == "running" ? .mint : .orange) }
            }
            HStack {
                if installed {
                    if app.state == "running" {
                        Button("Open") { if let url = model.appURL(app) { openURL(url) } }
                        Button("Stop") { Task { await model.perform(app, "stop") } }
                    } else { Button("Start") { Task { await model.perform(app, "start") } } }
                    Spacer()
                    Button("Remove") { pending = PendingAction(app: app, operation: "remove") }.foregroundColor(.orange)
                } else { Button("Install · port \(app.port)") { pending = PendingAction(app: app, operation: "install") } }
            }.font(.caption.bold()).buttonStyle(.bordered).disabled(model.busy)
        }.cardStyle()
    }
}
private extension View {
    func fieldStyle() -> some View { self.padding(14).background(Color.white.opacity(0.08)).cornerRadius(12) }
    func cardStyle() -> some View { self.padding(16).background(card).overlay(RoundedRectangle(cornerRadius: 16).stroke(Color.white.opacity(0.14))).cornerRadius(16) }
}
