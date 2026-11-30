import SwiftUI
import AVFoundation

final class VideoHostView: UIView {
    private let displayLayer: AVSampleBufferDisplayLayer

    init(displayLayer: AVSampleBufferDisplayLayer) {
        self.displayLayer = displayLayer
        super.init(frame: .zero)
        backgroundColor = .black
        self.layer.addSublayer(displayLayer)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        displayLayer.frame = bounds
        CATransaction.commit()
    }
}

struct PlayerView: UIViewRepresentable {
    let player: H264Player

    func makeUIView(context: Context) -> VideoHostView {
        VideoHostView(displayLayer: player.layer)
    }

    func updateUIView(_ uiView: VideoHostView, context: Context) {
        uiView.setNeedsLayout()
    }
}

struct ContentView: View {
    @StateObject private var player = H264Player()
    @State private var showSettings = false
    @State private var showText = false
    @State private var textInput = ""
    @State private var urlField = GolemConfig.base
    @State private var keyField = GolemConfig.key
    @State private var healthText = "unchecked"
    @State private var healthOK = false
    @State private var dragStart: CGPoint? = nil
    @State private var dragStartTime = Date()

    private var statusColor: Color {
        if player.state == "live" { return Theme.ember }
        if player.state.contains("connect") || player.state.contains("reconnect") { return Theme.ash }
        return Theme.blood
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            PlayerView(player: player).ignoresSafeArea()
            touchLayer
            VStack(spacing: 0) {
                topBar
                Spacer()
                bottomBar
            }
        }
        .background(Color.black)
        .onAppear {
            player.start()
            checkHealth()
        }
        .sheet(isPresented: $showSettings) { settingsSheet }
        .sheet(isPresented: $showText) { textSheet }
    }

    private var touchLayer: some View {
        GeometryReader { geo in
            let size = geo.size
            Color.black.opacity(0.001)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0, coordinateSpace: .local)
                        .onChanged { v in
                            if dragStart == nil { dragStart = v.startLocation; dragStartTime = Date() }
                        }
                        .onEnded { v in
                            defer { dragStart = nil }
                            let a = point(v.startLocation, in: size)
                            let b = point(v.location, in: size)
                            let dx = abs(v.location.x - v.startLocation.x)
                            let dy = abs(v.location.y - v.startLocation.y)
                            if max(dx, dy) < 14 {
                                Bridge.shared.tap(a.0, a.1)
                            } else {
                                let ms = max(80, Int(Date().timeIntervalSince(dragStartTime) * 1000))
                                Bridge.shared.swipe(a.0, a.1, b.0, b.1, min(ms, 1200))
                            }
                        }
                )
        }
    }

    private func point(_ p: CGPoint, in size: CGSize) -> (Int, Int) {
        let videoAspect = 720.0 / 1560.0
        let viewAspect = size.width / max(size.height, 1)
        var rect = CGRect(origin: .zero, size: size)
        if viewAspect > videoAspect {
            rect.size.width = size.height * videoAspect
            rect.origin.x = (size.width - rect.size.width) / 2
        } else {
            rect.size.height = size.width / videoAspect
            rect.origin.y = (size.height - rect.size.height) / 2
        }
        let nx = (p.x - rect.minX) / max(rect.width, 1)
        let ny = (p.y - rect.minY) / max(rect.height, 1)
        let x = Int((nx * 720).rounded())
        let y = Int((ny * 1560).rounded())
        return (min(max(x, 0), 719), min(max(y, 0), 1559))
    }

    private var topBar: some View {
        HStack(spacing: 10) {
            Circle().fill(statusColor).frame(width: 8, height: 8)
            Text("GOLEM").font(Theme.mono(13, .bold)).foregroundColor(Theme.bone)
            Text(player.state.uppercased()).font(Theme.mono(9)).foregroundColor(Theme.ash)
            Text("V1.0.5 F\(player.frames) L\(player.layer.status.rawValue)").font(Theme.mono(8)).foregroundColor(Theme.ash)
            Spacer()
            GolemButton(title: "STORE") { Bridge.shared.launch("com.android.vending") }
            GolemButton(title: "\u{2699}") { showSettings = true }
        }
        .padding(.horizontal, 14)
        .padding(.top, 12)
        .padding(.bottom, 10)
        .background(LinearGradient(colors: [Color.black.opacity(0.85), Color.black.opacity(0)], startPoint: .top, endPoint: .bottom))
    }

    private var bottomBar: some View {
        HStack(spacing: 8) {
            GolemButton(title: "\u{25C0} BACK") { Bridge.shared.key(4) }
            GolemButton(title: "\u{25A0} HOME") { Bridge.shared.key(3) }
            GolemButton(title: "\u{25CF} RECENTS") { Bridge.shared.key(187) }
            GolemButton(title: "TYPE") { textInput = ""; showText = true }
        }
        .padding(.horizontal, 10)
        .padding(.bottom, 20)
        .padding(.top, 14)
        .background(LinearGradient(colors: [Color.black.opacity(0), Color.black.opacity(0.9)], startPoint: .top, endPoint: .bottom))
    }

    private var settingsSheet: some View {
        NavigationView {
            Form {
                Section(header: Text("CRYPT LINK").font(Theme.mono(10))) {
                    TextField("Bridge URL", text: $urlField)
                        .font(Theme.mono(12))
                        .autocapitalization(.none)
                        .disableAutocorrection(true)
                        .foregroundColor(Theme.bone)
                    TextField("Bridge key", text: $keyField)
                        .font(Theme.mono(12))
                        .autocapitalization(.none)
                        .disableAutocorrection(true)
                        .foregroundColor(Theme.bone)
                }
                Section {
                    Button("SEAL THE LINK") {
                        GolemConfig.base = urlField.trimmingCharacters(in: .whitespacesAndNewlines)
                        GolemConfig.key = keyField.trimmingCharacters(in: .whitespacesAndNewlines)
                        checkHealth()
                    }
                    Button("RECONNECT STREAM") { player.stop(); DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { player.start() } }
                }
                Section(header: Text("STATUS").font(Theme.mono(10))) {
                    Text(healthText)
                        .font(Theme.mono(10))
                        .foregroundColor(healthOK ? Theme.ember : Theme.ash)
                }
            }
            .navigationTitle("GOLEM")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("DONE") { showSettings = false } } }
        }
        .preferredColorScheme(.dark)
    }

    private var textSheet: some View {
        NavigationView {
            Form {
                Section(header: Text("SEND TEXT TO ANDROID").font(Theme.mono(10))) {
                    TextField("text", text: $textInput)
                        .font(Theme.mono(12))
                        .autocapitalization(.none)
                        .foregroundColor(Theme.bone)
                    Button("SEND") {
                        Bridge.shared.text(textInput)
                        showText = false
                    }
                }
            }
            .navigationTitle("TYPE")
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("CLOSE") { showText = false } } }
        }
        .preferredColorScheme(.dark)
    }

    private func checkHealth() {
        healthText = "checking…"
        Bridge.shared.health { ok, text in
            healthOK = ok
            healthText = (ok ? "LINKED — " : "FAILED — ") + String(text.prefix(160))
        }
    }
}
