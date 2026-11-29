import SwiftUI
import AppIntents
import Speech
import AVFoundation

// ============================================================
//  HERALD — the Action Button voice herald.
//  Action Button → opens straight into listening. Your words
//  are transcribed on-device, then routed: build/app commands
//  go to the coder on the NAS; everything else goes to
//  jarvis-core. The reply is shown and spoken aloud.
// ============================================================

let crimson = Color(red: 1.0, green: 0.09, blue: 0.27)
let bloodDim = Color(red: 0.48, green: 0.05, blue: 0.13)
let ashText = Color(red: 0.96, green: 0.89, blue: 0.91)
let ashDim = Color(red: 0.69, green: 0.53, blue: 0.56)
let cryptBg = Color(red: 0.02, green: 0.004, blue: 0.012)

// MARK: - Action Button intent

struct SummonJarvisIntent: AppIntent {
    static var title: LocalizedStringResource = "Summon Jarvis"
    static var description = IntentDescription("Open Herald and speak a command to Jarvis.")

    static var openAppWhenRun = true

    func perform() async throws -> some IntentResult {
        return .result()
    }
}

struct HeraldShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: SummonJarvisIntent(),
            phrases: [
                "Summon \(.applicationName)",
                "\(.applicationName) command",
                "Open \(.applicationName)"
            ],
            shortTitle: "Summon Jarvis",
            systemImageName: "waveform.circle.fill"
        )
    }
}

// MARK: - Settings

final class HeraldSettings: ObservableObject {
    static let shared = HeraldSettings()
    @Published var jarvisURL: String
    @Published var bridgeURL: String
    @Published var bridgeSecret: String
    @Published var autoListen: Bool
    @Published var voiceReplies: Bool

    init() {
        let d = UserDefaults.standard
        jarvisURL = d.string(forKey: "h_jarvis") ?? "http://100.64.0.4:8998"
        bridgeURL = d.string(forKey: "h_bridge") ?? "http://100.64.0.4:9395"
        // Migrate saved URLs from the pre-renumbering mesh scheme (100.85/100.76/100.102.*)
        let stalePrefixes = ["http://100.85.127.42", "http://100.76.215.23", "http://100.102.4.54"]
        let fresh: (String?, String) -> String = { saved, fallback in
            guard let s = saved else { return fallback }
            for p in stalePrefixes where s.hasPrefix(p) { return fallback }
            return s
        }
        jarvisURL = fresh(d.string(forKey: "h_jarvis"), "http://100.64.0.4:8998")
        bridgeURL = fresh(d.string(forKey: "h_bridge"), "http://100.64.0.4:9395")
        bridgeSecret = d.string(forKey: "h_secret") ?? "9e56e7ce221007db22c5377054b070b795855a3a9d5a8478"
        autoListen = d.object(forKey: "h_auto") == nil ? true : d.bool(forKey: "h_auto")
        voiceReplies = d.object(forKey: "h_voice") == nil ? true : d.bool(forKey: "h_voice")
    }

    func save() {
        let d = UserDefaults.standard
        d.set(jarvisURL, forKey: "h_jarvis")
        d.set(bridgeURL, forKey: "h_bridge")
        d.set(bridgeSecret, forKey: "h_secret")
        d.set(autoListen, forKey: "h_auto")
        d.set(voiceReplies, forKey: "h_voice")
    }
}

// MARK: - Routing (who answers what)

enum HeraldRoute {
    case coder
    case jarvis

    static func classify(_ text: String) -> HeraldRoute {
        let t = text.lowercased()
        if t.hasPrefix("code:") || t.hasPrefix("coder:") { return .coder }
        if t.hasPrefix("jarvis:") { return .jarvis }
        // "build an app", "make me an ipa", "update the glucopulse app" etc.
        if t.range(of: "\\b(build|make|create|design|update|fix|change)\\b.{0,40}\\b(app|ipa|program|tool|iphone)\\b", options: .regularExpression) != nil {
            return .coder
        }
        if t.range(of: "\\bapp\\b.{0,30}\\b(build|rebuild|update|fix|change|new)\\b", options: .regularExpression) != nil {
            return .coder
        }
        if t.contains("deepai") || t.contains("the coder") { return .coder }
        return .jarvis
    }
}

// MARK: - Speech engine

final class SpeechEngine: NSObject, ObservableObject, SFSpeechRecognizerDelegate {
    @Published var transcript = ""
    @Published var listening = false
    @Published var denied = false

    private let audioEngine = AVAudioEngine()
    private var recognizer: SFSpeechRecognizer?
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    var onFinal: ((String) -> Void)?

    override init() {
        super.init()
        recognizer = SFSpeechRecognizer(locale: Locale(identifier: "en-GB"))
        recognizer?.delegate = self
    }

    func requestAndStart(onFinal: @escaping (String) -> Void) {
        self.onFinal = onFinal
        SFSpeechRecognizer.requestAuthorization { [weak self] auth in
            DispatchQueue.main.async {
                guard let self = self else { return }
                guard auth == .authorized else {
                    self.denied = true
                    return
                }
                AVAudioSession.sharedInstance().requestRecordPermission { granted in
                    DispatchQueue.main.async {
                        guard granted else {
                            self.denied = true
                            return
                        }
                        self.start()
                    }
                }
            }
        }
    }

    private func start() {
        if listening { return }
        transcript = ""
        listening = true
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playAndRecord, mode: .measurement, options: [.defaultToSpeaker, .allowBluetooth])
            try session.setActive(true, options: .notifyOthersOnDeactivation)

            request = SFSpeechAudioBufferRecognitionRequest()
            guard let req = request, let rec = recognizer, rec.isAvailable else {
                listening = false
                return
            }
            req.shouldReportPartialResults = true

            let node = audioEngine.inputNode
            let format = node.outputFormat(forBus: 0)
            node.installTap(onBus: 0, bufferSize: 2048, format: format) { [weak self] buffer, _ in
                self?.request?.append(buffer)
            }
            audioEngine.prepare()
            try audioEngine.start()

            task = recognizer?.recognitionTask(with: req) { [weak self] result, error in
                guard let self = self else { return }
                var done = false
                var text = ""
                if let result = result {
                    text = result.bestTranscription.formattedString
                    DispatchQueue.main.async { self.transcript = text }
                    if result.isFinal { done = true }
                }
                if error != nil || done {
                    DispatchQueue.main.async {
                        self.stop()
                        let final = text.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !final.isEmpty {
                            self.onFinal?(final)
                        }
                    }
                }
            }
        } catch {
            listening = false
        }
    }

    func stop() {
        listening = false
        audioEngine.inputNode.removeTap(onBus: 0)
        audioEngine.stop()
        request?.endAudio()
        request = nil
        task?.cancel()
        task = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }
}

// MARK: - The dispatch (sends to jarvis-core or the coder)

final class CommandCenter: ObservableObject {
    enum Phase { case idle, listening, jarvisBusy, coderBusy, replied, failed }

    @Published var phase: Phase = .idle
    @Published var lastCommand = ""
    @Published var reply = ""
    @Published var modeTag = ""

    private let tts = AVSpeechSynthesizer()

    func dispatch(_ text: String, settings: HeraldSettings) {
        lastCommand = text
        let route = HeraldRoute.classify(text)
        let session = UserDefaults.standard.string(forKey: "h_session") ?? {
            let s = UUID().uuidString
            UserDefaults.standard.set(s, forKey: "h_session")
            return s
        }()

        Task { @MainActor in
            if route == .coder {
                phase = .coderBusy
                modeTag = "CODER"
                reply = ""
            } else {
                phase = .jarvisBusy
                modeTag = "JARVIS"
                reply = ""
            }
            do {
                let answer: String
                if route == .coder {
                    answer = try await Self.sendCoder(text, session: session, settings: settings)
                } else {
                    answer = try await Self.sendJarvis(text, session: session, settings: settings)
                }
                reply = answer
                phase = .replied
                if settings.voiceReplies {
                    speak(answer)
                }
            } catch {
                reply = "The herald stumbled: " + error.localizedDescription
                phase = .failed
            }
        }
    }

    private static func sendJarvis(_ text: String, session: String, settings: HeraldSettings) async throws -> String {
        guard let url = URL(string: settings.jarvisURL.trimmingCharacters(in: .whitespaces) + "/api/chat") else {
            throw NSError(domain: "Herald", code: 1, userInfo: [NSLocalizedDescriptionKey: "Bad jarvis URL"])
        }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 180
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let body: [String: String] = ["session_id": "herald-" + session, "message": text]
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, resp) = try await URLSession.shared.data(for: req)
        guard let http = resp as? HTTPURLResponse, http.statusCode == 200 else {
            throw NSError(domain: "Herald", code: 2, userInfo: [NSLocalizedDescriptionKey: "jarvis-core answered \((resp as? HTTPURLResponse)?.statusCode ?? -1)"])
        }
        let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        return (obj?["reply"] as? String) ?? "(empty reply)"
    }

    private static func sendCoder(_ text: String, session: String, settings: HeraldSettings) async throws -> String {
        guard let url = URL(string: settings.bridgeURL.trimmingCharacters(in: .whitespaces) + "/v1/chat") else {
            throw NSError(domain: "Herald", code: 3, userInfo: [NSLocalizedDescriptionKey: "Bad coder URL"])
        }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 1500
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(settings.bridgeSecret, forHTTPHeaderField: "x-oracle-secret")
        let body: [String: String] = ["session_id": session, "message": text]
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, resp) = try await URLSession.shared.data(for: req)
        guard let http = resp as? HTTPURLResponse, http.statusCode == 200 else {
            throw NSError(domain: "Herald", code: 4, userInfo: [NSLocalizedDescriptionKey: "The coder answered \((resp as? HTTPURLResponse)?.statusCode ?? -1)"])
        }
        let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        return (obj?["reply"] as? String) ?? "(empty reply)"
    }

    func speak(_ text: String) {
        var spoken = text
        if spoken.count > 320 {
            let idx = spoken.index(spoken.startIndex, offsetBy: 320)
            spoken = String(spoken[..<idx]) + "…"
        }
        let u = AVSpeechUtterance(string: spoken)
        u.voice = AVSpeechSynthesisVoice(language: "en-GB")
        u.rate = 0.5
        tts.speak(u)
    }
}

// MARK: - Root

@main
struct HeraldApp: App {
    var body: some Scene {
        WindowGroup {
            RootView()
                .preferredColorScheme(.dark)
        }
    }
}

struct RootView: View {
    @StateObject private var settings = HeraldSettings.shared
    @StateObject private var speech = SpeechEngine()
    @StateObject private var center = CommandCenter()
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        TabView {
            CommandView(settings: settings, speech: speech, center: center)
                .tabItem { Label("COMMAND", systemImage: "waveform.circle.fill") }
            KeysView(settings: settings)
                .tabItem { Label("KEYS", systemImage: "key.fill") }
        }
        .accentColor(crimson)
        .onChange(of: scenePhase) { phase in
            if phase == .active && settings.autoListen {
                autoListen()
            }
        }
        .onAppear {
            if settings.autoListen {
                autoListen()
            }
        }
    }

    private func autoListen() {
        guard center.phase == .idle || center.phase == .replied || center.phase == .failed else { return }
        guard !speech.listening else { return }
        speech.requestAndStart { finalText in
            center.dispatch(finalText, settings: settings)
        }
    }
}

// MARK: - COMMAND tab

struct CommandView: View {
    @ObservedObject var settings: HeraldSettings
    @ObservedObject var speech: SpeechEngine
    @ObservedObject var center: CommandCenter
    @State private var typed = ""

    var body: some View {
        ZStack {
            cryptBg.ignoresSafeArea()
            ScrollView {
                VStack(spacing: 16) {
                    orbSection
                    statusCard
                    if !center.reply.isEmpty {
                        replyCard
                    }
                    typeCard
                }
                .padding(16)
            }
        }
        .navigationTitle("")
        .overlay(alignment: .top) {
            Text("THE HERALD")
                .font(.system(size: 13, weight: .heavy, design: .monospaced))
                .foregroundColor(crimson)
                .padding(.top, 2)
        }
    }

    var orbSection: some View {
        VStack(spacing: 12) {
            Button {
                if speech.listening {
                    speech.stop()
                } else {
                    speech.requestAndStart { finalText in
                        center.dispatch(finalText, settings: settings)
                    }
                }
            } label: {
                ZStack {
                    Circle()
                        .fill(bloodDim)
                        .frame(width: 150, height: 150)
                    Circle()
                        .stroke(crimson, lineWidth: 3)
                        .frame(width: 150, height: 150)
                    Image(systemName: speech.listening ? "waveform" : "mic.fill")
                        .font(.system(size: 52, weight: .heavy))
                        .foregroundColor(speech.listening ? crimson : ashText)
                }
            }
            .buttonStyle(PlainButtonStyle())

            if speech.listening {
                Text(speech.transcript.isEmpty ? "listening… speak your command" : speech.transcript)
                    .font(.system(size: 13, design: .monospaced))
                    .foregroundColor(ashText)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 10)
            } else if speech.denied {
                Text("Microphone or speech permission denied — grant it in Settings → Herald.")
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundColor(crimson)
                    .multilineTextAlignment(.center)
            } else {
                Text("tap the orb — or the Action Button — and speak")
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundColor(ashDim)
            }
        }
        .padding(.top, 10)
    }

    var statusCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(center.modeTag.isEmpty ? "STANDBY" : center.modeTag)
                    .font(.system(size: 11, weight: .heavy, design: .monospaced))
                    .foregroundColor(center.modeTag == "CODER" ? crimson : ashDim)
                Spacer()
                Text(center.phase == .coderBusy ? "FORGING…" : "")
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundColor(ashDim)
            }
            if center.phase == .jarvisBusy {
                Text("Jarvis is thinking…")
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundColor(ashText)
            }
            if center.phase == .coderBusy {
                Text("The coder is working — app builds can take several minutes. Keep this screen open.")
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundColor(ashText)
            }
            if !center.lastCommand.isEmpty {
                Text("“" + center.lastCommand + "”")
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundColor(ashDim)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(red: 0.1, green: 0.015, blue: 0.04))
        .cornerRadius(10)
    }

    var replyCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(center.phase == .failed ? "THE VEIL RESISTED" : "THE ANSWER")
                .font(.system(size: 11, weight: .heavy, design: .monospaced))
                .foregroundColor(center.phase == .failed ? crimson : ashDim)
            Text(center.reply)
                .font(.system(size: 12, design: .monospaced))
                .foregroundColor(ashText)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(red: 0.08, green: 0.01, blue: 0.03))
        .cornerRadius(10)
    }

    var typeCard: some View {
        HStack(spacing: 10) {
            TextField("or type a command…", text: $typed)
                .font(.system(size: 13, design: .monospaced))
                .foregroundColor(ashText)
                .padding(.vertical, 10)
                .padding(.horizontal, 12)
                .background(Color(red: 0.1, green: 0.015, blue: 0.04))
                .cornerRadius(8)
            Button {
                let t = typed.trimmingCharacters(in: .whitespaces)
                guard !t.isEmpty else { return }
                typed = ""
                speech.stop()
                center.dispatch(t, settings: settings)
            } label: {
                Image(systemName: "paperplane.fill")
                    .font(.system(size: 15, weight: .heavy))
                    .foregroundColor(.white)
                    .frame(width: 42, height: 42)
                    .background(crimson)
                    .cornerRadius(8)
            }
        }
    }
}

// MARK: - KEYS tab

struct KeysView: View {
    @ObservedObject var settings: HeraldSettings

    var body: some View {
        ZStack {
            cryptBg.ignoresSafeArea()
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text("HERALD KEYS")
                        .font(.system(size: 14, weight: .heavy, design: .monospaced))
                        .foregroundColor(crimson)

                    field("JARVIS-CORE URL", $settings.jarvisURL)
                    field("CODER BRIDGE URL", $settings.bridgeURL)
                    field("BRIDGE SECRET", $settings.bridgeSecret)

                    Toggle(isOn: $settings.autoListen) {
                        Text("AUTO-LISTEN ON OPEN")
                            .font(.system(size: 11, weight: .heavy, design: .monospaced))
                            .foregroundColor(ashText)
                    }
                    .tint(crimson)

                    Toggle(isOn: $settings.voiceReplies) {
                        Text("SPEAK REPLIES ALOUD")
                            .font(.system(size: 11, weight: .heavy, design: .monospaced))
                            .foregroundColor(ashText)
                    }
                    .tint(crimson)

                    Button {
                        settings.save()
                    } label: {
                        Text("SEAL THE KEYS")
                            .font(.system(size: 12, weight: .heavy, design: .monospaced))
                            .foregroundColor(.white)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 12)
                            .background(crimson)
                            .cornerRadius(9)
                    }

                    Text("HOW IT LISTENS: set the Action Button (Settings → Action Button) to “Summon Jarvis”. Every press opens Herald already listening. Build/app commands go to the coder on the NAS; everything else goes to jarvis-core.")
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundColor(ashDim)
                }
                .padding(18)
            }
        }
    }

    func field(_ title: String, _ binding: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.system(size: 10, weight: .heavy, design: .monospaced))
                .foregroundColor(crimson)
            TextField("", text: binding)
                .font(.system(size: 12, design: .monospaced))
                .foregroundColor(ashText)
                .autocorrectionDisabled(true)
                .textInputAutocapitalization(.never)
                .padding(.vertical, 9)
                .padding(.horizontal, 10)
                .background(Color(red: 0.1, green: 0.015, blue: 0.04))
                .cornerRadius(8)
        }
    }
}
