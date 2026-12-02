import SwiftUI
import UIKit
import CoreBluetooth
import CoreLocation
import MapKit

// MARK: - Models

struct OBDDevice: Identifiable, Hashable {
    let id: UUID
    var name: String
    var rssi: Int
    var likelyOBD: Bool
}

enum ConnectionState: Equatable {
    case disconnected
    case connecting(String)
    case initializing
    case connected

    var isConnected: Bool { self == .connected }
}

struct OBDSensor: Identifiable {
    let id: String          // e.g. "010C"
    let name: String
    let unit: String
    let icon: String
    var value: Double? = nil
    var raw: String = "--"
}

// MARK: - PID catalogue

struct PIDSpec {
    let pid: String          // "010C"
    let name: String
    let unit: String
    let icon: String
    let bytesNeeded: Int
    let decode: ([UInt8]) -> Double?
}

let KTM_PID_SPECS: [PIDSpec] = [
    PIDSpec(pid: "010C", name: "Engine RPM",        unit: "rpm",  icon: "tachometer",           bytesNeeded: 2, decode: { b in b.count >= 2 ? Double((Int(b[0]) << 8 | Int(b[1]))) / 4.0 : nil }),
    PIDSpec(pid: "010D", name: "Road Speed",        unit: "km/h", icon: "speedometer",          bytesNeeded: 1, decode: { b in b.count >= 1 ? Double(b[0]) : nil }),
    PIDSpec(pid: "0105", name: "Coolant Temp",      unit: "°C",   icon: "thermometer.and.liquid.waves", bytesNeeded: 1, decode: { b in b.count >= 1 ? Double(b[0]) - 40 : nil }),
    PIDSpec(pid: "015C", name: "Oil Temp",          unit: "°C",   icon: "drop.degreesign",      bytesNeeded: 1, decode: { b in b.count >= 1 ? Double(b[0]) - 40 : nil }),
    PIDSpec(pid: "010F", name: "Intake Air Temp",   unit: "°C",   icon: "wind",                 bytesNeeded: 1, decode: { b in b.count >= 1 ? Double(b[0]) - 40 : nil }),
    PIDSpec(pid: "0111", name: "Throttle Position", unit: "%",    icon: "dial.max",             bytesNeeded: 1, decode: { b in b.count >= 1 ? Double(b[0]) * 100.0 / 255.0 : nil }),
    PIDSpec(pid: "0104", name: "Engine Load",       unit: "%",    icon: "gauge.with.needle",    bytesNeeded: 1, decode: { b in b.count >= 1 ? Double(b[0]) * 100.0 / 255.0 : nil }),
    PIDSpec(pid: "010B", name: "Intake MAP",        unit: "kPa",  icon: "wind.slash",           bytesNeeded: 1, decode: { b in b.count >= 1 ? Double(b[0]) : nil }),
    PIDSpec(pid: "010A", name: "Fuel Pressure",     unit: "kPa",  icon: "drop.fill",            bytesNeeded: 1, decode: { b in b.count >= 1 ? Double(b[0]) * 3.0 : nil }),
    PIDSpec(pid: "0106", name: "Short Fuel Trim",   unit: "%",    icon: "plus.slash.minus",     bytesNeeded: 1, decode: { b in b.count >= 1 ? (Double(b[0]) - 128) * 100.0 / 128.0 : nil }),
    PIDSpec(pid: "0107", name: "Long Fuel Trim",    unit: "%",    icon: "plus.slash.minus.circle", bytesNeeded: 1, decode: { b in b.count >= 1 ? (Double(b[0]) - 128) * 100.0 / 128.0 : nil }),
    PIDSpec(pid: "0110", name: "Air Flow (MAF)",    unit: "g/s",  icon: "fan.blades",           bytesNeeded: 2, decode: { b in b.count >= 2 ? Double((Int(b[0]) << 8 | Int(b[1]))) / 100.0 : nil }),
    PIDSpec(pid: "0142", name: "Module Voltage",    unit: "V",    icon: "bolt.car",             bytesNeeded: 2, decode: { b in b.count >= 2 ? Double((Int(b[0]) << 8 | Int(b[1]))) / 1000.0 : nil }),
    PIDSpec(pid: "0131", name: "Distance Since Clear", unit: "km", icon: "road.lanes",          bytesNeeded: 2, decode: { b in b.count >= 2 ? Double((Int(b[0]) << 8 | Int(b[1]))) : nil }),
]

// MARK: - Bluetooth / ELM327 engine

final class OBDEngine: NSObject, ObservableObject {
    static let shared = OBDEngine()

    // BLE state
    @Published var bleReady = false
    @Published var bleDenied = false
    @Published var isScanning = false
    @Published var discovered: [OBDDevice] = []
    @Published var connectionState: ConnectionState = .disconnected
    @Published var adapterInfo: String = ""

    // Live values
    @Published var rpm: Double? = nil
    @Published var speed: Double? = nil
    @Published var sensors: [OBDSensor] = KTM_PID_SPECS.map { OBDSensor(id: $0.pid, name: $0.name, unit: $0.unit, icon: $0.icon) }
    @Published var dtcCodes: [String] = []
    @Published var sessionMaxRPM: Double = 0
    @Published var sessionMaxSpeed: Double = 0
    @Published var supportedPIDs: Set<String> = []

    // Log
    @Published var logLines: [String] = []
    @Published var lastError: String? = nil

    // MARK: UDS Workshop state
    @Published var udsLog: [UDSLogEntry] = []
    @Published var udsBusy = false
    @Published var udsStatus = "Ready — connect ELM327 then tap Test 7E0 or Sweep IDs"
    @Published var udsSession = false
    @Published var udsAttached = false
    @Published var udsProtocol = ""
    @Published var udsTxHeader = "7E0"
    @Published var udsRxFilter = "7E8"
    @Published var udsDiscoveredECUs: [String] = []
    private var udsCancelFlag = false

    private var central: CBCentralManager?
    private var peripheral: CBPeripheral?
    private var writeChar: CBCharacteristic?
    private var notifyChar: CBCharacteristic?
    private var adapterServiceUUID: CBUUID?
    private var serviceForChar: CBService?

    // ELM command plumbing
    private let cmdQueue = DispatchQueue(label: "dukepulse.elm.queue", qos: .userInitiated)
    private let responseLock = NSLock()
    private var responseSemaphore = DispatchSemaphore(value: 0)
    private var responseBuffer = ""
    private var currentCommand = ""

    private var pollTimer: DispatchSourceTimer?
    private var pollIndex = 0

    // Standard OBD BLE services seen in the wild
    private let obdServiceNames: [(uuid: String, write: String, notify: String)] = [
        ("FFE0", "FFE1", "FFE1"),   // classic ELM327 mini / VEEPEAK OBD BLE
        ("FFF0", "FFF2", "FFF1"),   // Vgate iCar Pro BLE 4.0 / V-Link
        ("18F0", "2AF3", "2AF0"),   // some Anovie / KOBOBLE clones
        ("FFA0", "FFA1", "FFA1")    // rare generic
    ]

    private let knownOBDNameHints = ["OBD", "ELM", "V-LINK", "VLINK", "VGATE", "ICAR", "VEEPEAK", "OBDII", "OBD2", "OBDII", "KONNWEI", "ANCEL", "LELINK", "IOS-V", "Vgate", "IELECA"]

    // MARK: Setup

    func startBluetooth() {
        guard central == nil else { return }
        central = CBCentralManager(delegate: self, queue: .main)
    }

    func appendLog(_ line: String) {
        let stamp = DateFormatter.localizedString(from: Date(), dateStyle: .none, timeStyle: .medium)
        DispatchQueue.main.async { [weak self] in
            self?.logLines.append("[\(stamp)] \(line)")
            if let lines = self?.logLines, lines.count > 220 {
                self?.logLines.removeFirst(lines.count - 220)
            }
        }
    }

    // MARK: Scanning

    func startScan() {
        guard let central = central, central.state == .poweredOn else {
            appendLog("Bluetooth not powered on — cannot scan.")
            return
        }
        discovered.removeAll()
        isScanning = true
        // Scan for OBD service UUIDs first, plus a general sweep for unnamed adapters
        let serviceUUIDs = obdServiceNames.map { CBUUID(string: $0.uuid) }
        central.scanForPeripherals(withServices: serviceUUIDs, options: [CBCentralManagerScanOptionAllowDuplicatesKey: true])
        appendLog("Scanning for OBD2 BLE readers…")
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { [weak self] in
            guard let self = self, self.isScanning, self.discovered.isEmpty else { return }
            // Fall back to a wide scan so oddly-implemented adapters still show up
            self.central?.scanForPeripherals(withServices: nil, options: [CBCentralManagerScanOptionAllowDuplicatesKey: true])
            self.appendLog("No dedicated OBD service found yet — widening scan to all BLE devices…")
        }
    }

    func stopScan() {
        central?.stopScan()
        isScanning = false
    }

    func connect(_ device: OBDDevice) {
        guard let central = central else { return }
        stopScan()
        connectionState = .connecting(device.name)
        appendLog("Connecting to \(device.name)…")
        if let p = central.retrievePeripherals(withIdentifiers: [device.id]).first {
            peripheral = p
            p.delegate = self
            central.connect(p, options: nil)
        } else {
            appendLog("Lost handle for device — re-scan and try again.")
            connectionState = .disconnected
        }
    }

    func disconnect() {
        stopPolling()
        if let p = peripheral { central?.cancelPeripheralConnection(p) }
        peripheral = nil
        writeChar = nil
        notifyChar = nil
        connectionState = .disconnected
        appendLog("Disconnected.")
    }

    // MARK: ELM command I/O

    private func sendRaw(_ command: String, timeout: TimeInterval) -> String {
        guard let peripheral = peripheral, let writeChar = writeChar else { return "" }
        responseLock.lock()
        responseBuffer = ""
        responseLock.unlock()
        currentCommand = command
        responseSemaphore = DispatchSemaphore(value: 0)

        let payload = Data("\(command)\r".utf8)
        if writeChar.properties.contains(.write) {
            peripheral.writeValue(payload, for: writeChar, type: .withResponse)
        } else if writeChar.properties.contains(.writeWithoutResponse) {
            peripheral.writeValue(payload, for: writeChar, type: .withoutResponse)
        } else {
            peripheral.writeValue(payload, for: writeChar, type: .withResponse)
        }

        _ = responseSemaphore.wait(timeout: .now() + timeout)
        responseLock.lock()
        let out = responseBuffer
        responseLock.unlock()
        return out
    }

    private func cleanResponse(_ raw: String) -> [String] {
        let scrubbed = raw
            .replacingOccurrences(of: "SEARCHING...", with: "")
            .replacingOccurrences(of: "STOPPED", with: "")
            .replacingOccurrences(of: ">", with: "")
        return scrubbed
            .split(whereSeparator: { $0 == "\r" || $0 == "\n" })
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }

    func sendELM(_ command: String, timeout: TimeInterval = 3.0) -> [String] {
        let raw = sendRaw(command, timeout: timeout)
        return cleanResponse(raw)
    }

    // MARK: Init + polling

    private func initializeELM() {
        DispatchQueue.main.async { [weak self] in self?.connectionState = .initializing }
        appendLog("Initialising ELM327 adapter…")

        let initSequence: [(String, TimeInterval)] = [
            ("ATZ", 3.0),      // reset
            ("ATE0", 1.5),     // echo off
            ("ATL0", 1.5),     // linefeeds off
            ("ATS0", 1.5),     // spaces off
            ("ATH0", 1.5),     // headers off
            ("ATAT1", 1.5),    // adaptive timing
            ("ATSP0", 1.5)     // auto protocol (Duke 125 = ISO 15765-4 CAN 500k 11-bit)
        ]
        for (cmd, t) in initSequence {
            let lines = sendELM(cmd, timeout: t)
            appendLog("\(cmd) → \(lines.joined(separator: " | ").isEmpty ? "ok" : lines.joined(separator: " | "))")
            if cmd == "ATZ", let first = lines.first, first.uppercased().contains("ELM") {
                adapterInfo = first
            }
        }

        // Probe supported PIDs (0100 → bitfield of 01-20)
        let probe = sendELM("0100", timeout: 4.0)
        if let resp = probe.first(where: { $0.uppercased().contains("4100") }) {
            DispatchQueue.main.async { [weak self] in self?.parseSupportedPIDs(resp) }
        }

        // Identify the ECU protocol
        let desc = sendELM("ATDP", timeout: 2.0)
        if let d = desc.first { appendLog("Protocol: \(d)") }

        appendLog("ELM327 ready. Starting live polling…")
        DispatchQueue.main.async { [weak self] in
            self?.connectionState = .connected
        }
        startPolling()
    }

    private func parseSupportedPIDs(_ line: String) {
        let hex = line.uppercased().replacingOccurrences(of: " ", with: "")
        guard let range = hex.range(of: "4100") else { return }
        let bits = String(hex[range.upperBound...]).prefix(8)
        guard bits.count == 8, let value = UInt32(bits, radix: 16) else { return }
        var found: Set<String> = []
        for (i, spec) in KTM_PID_SPECS.enumerated() where i < 32 {
            let pidNum = UInt32(spec.pid.suffix(2), radix: 16) ?? 0
            if pidNum >= 1, pidNum <= 32 {
                let bit = UInt32(1) << (32 - pidNum)
                if value & bit != 0 { found.insert(spec.pid) }
            }
        }
        if !found.isEmpty { supportedPIDs = found }
    }

    private func startPolling() {
        stopPolling()
        let timer = DispatchSource.makeTimerSource(queue: cmdQueue)
        timer.schedule(deadline: .now(), repeating: 0.4)
        timer.setEventHandler { [weak self] in
            self?.pollNextSensor()
        }
        timer.resume()
        pollTimer = timer
    }

    func stopPolling() {
        pollTimer?.cancel()
        pollTimer = nil
    }

    private func pollNextSensor() {
        guard connectionState == .connected else { return }
        let specs = KTM_PID_SPECS
        guard !specs.isEmpty else { return }
        pollIndex = (pollIndex + 1) % specs.count
        let spec = specs[pollIndex]
        let lines = sendELM(spec.pid, timeout: 2.2)
        guard let value = decodePIDResponse(pid: spec.pid, lines: lines, spec: spec) else { return }

        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            if let idx = self.sensors.firstIndex(where: { $0.id == spec.pid }) {
                self.sensors[idx].value = value
                switch spec.unit {
                case "rpm": self.sensors[idx].raw = String(Int(value))
                case "°C", "km/h", "kPa", "g/s": self.sensors[idx].raw = String(format: "%.0f", value)
                case "%": self.sensors[idx].raw = String(format: "%.1f", value)
                case "V": self.sensors[idx].raw = String(format: "%.2f", value)
                default: self.sensors[idx].raw = String(format: "%.0f", value)
                }
            }
            switch spec.pid {
            case "010C":
                self.rpm = value
                self.sessionMaxRPM = max(self.sessionMaxRPM, value)
            case "010D":
                self.speed = value
                self.sessionMaxSpeed = max(self.sessionMaxSpeed, value)
            default:
                break
            }
        }
    }

    private func decodePIDResponse(pid: String, lines: [String], spec: PIDSpec) -> Double? {
        // With echo/spaces off the happy path is "410C1AF8"; accept spaced variants too
        for line in lines {
            var hex = line.uppercased().replacingOccurrences(of: " ", with: "")
            if hex.hasPrefix(spec.pid.uppercased() + "41") { hex = String(hex.dropFirst(spec.pid.count)) }
            guard hex.hasPrefix("41" + spec.pid.suffix(2)) else { continue }
            let payload = String(hex.dropFirst(4))
            var bytes: [UInt8] = []
            var it = payload.startIndex
            while it < payload.endIndex, bytes.count < 8 {
                let next = payload.index(it, offsetBy: 2, limitedBy: payload.endIndex) ?? payload.endIndex
                if let b = UInt8(payload[it..<next], radix: 16) { bytes.append(b) }
                it = next
            }
            guard bytes.count >= spec.bytesNeeded else { continue }
            return spec.decode(bytes)
        }
        return nil
    }

    // MARK: Fault codes

    func readFaultCodes() {
        cmdQueue.async { [weak self] in
            guard let self = self else { return }
            self.appendLog("Requesting stored fault codes (mode 03)…")
            let lines = self.sendELM("03", timeout: 4.0)
            let codes = self.parseDTCResponse(lines: lines, prefix: "43")
            DispatchQueue.main.async {
                self.dtcCodes = codes
                self.appendLog(codes.isEmpty ? "No stored fault codes found ✓" : "Found \(codes.count) fault code(s)")
            }
        }
    }

    func clearFaultCodes() {
        cmdQueue.async { [weak self] in
            guard let self = self else { return }
            self.appendLog("Clearing fault codes (mode 04)…")
            _ = self.sendELM("04", timeout: 4.0)
            DispatchQueue.main.async {
                self.dtcCodes = []
                self.appendLog("Fault codes cleared ✓")
            }
        }
    }

    private func parseDTCResponse(lines: [String], prefix: String) -> [String] {
        var hex = lines
            .map { $0.uppercased().replacingOccurrences(of: " ", with: "") }
            .filter { $0.hasPrefix(prefix) }
            .joined()
        guard hex.hasPrefix(prefix) else { return [] }
        hex = String(hex.dropFirst(2))
        var bytes: [UInt8] = []
        var it = hex.startIndex
        while it < hex.endIndex {
            let next = hex.index(it, offsetBy: 2, limitedBy: hex.endIndex) ?? hex.endIndex
            if let b = UInt8(hex[it..<next], radix: 16) { bytes.append(b) }
            it = next
        }
        var codes: [String] = []
        var i = 0
        while i + 1 < bytes.count {
            let pair = (UInt16(bytes[i]) << 8) | UInt16(bytes[i + 1])
            i += 2
            if pair == 0 { continue }
            let letterTable = ["P", "C", "B", "U"]
            let letter = letterTable[Int((pair >> 14) & 0x3)]
            let digit1 = Int((pair >> 12) & 0x3)
            let rest = String(pair & 0x0FFF, radix: 16).uppercased()
            let padded = rest.count < 3 ? String(repeating: "0", count: 3 - rest.count) + rest : rest
            codes.append("\(letter)\(digit1)\(padded)")
        }
        return Array(Set(codes)).sorted()
    }

    // MARK: Session

    func resetSessionStats() {
        sessionMaxRPM = 0
        sessionMaxSpeed = 0
    }
}

// MARK: - CBCentralManagerDelegate

struct UDSLogEntry: Identifiable, Equatable {
    let id = UUID()
    let ts: String
    let text: String
    let isTx: Bool
}

extension OBDEngine {

    // MARK: UDS Workshop (extended diagnostics over ELM327 — no security access required)

    private func appendUDSLog(_ text: String, isTx: Bool = false) {
        DispatchQueue.main.async {
            self.udsLog.append(UDSLogEntry(ts: DateFormatter.localizedString(from: Date(), dateStyle: .none, timeStyle: .medium), text: text, isTx: isTx))
            if self.udsLog.count > 300 { self.udsLog.removeFirst(self.udsLog.count - 300) }
        }
    }

    private func decodeNRC(_ code: String) -> String {
        switch code.uppercased() {
        case "10": return "GeneralReject"
        case "11": return "ServiceNotSupported"
        case "12": return "SubFunctionNotSupported"
        case "13": return "IncorrectLength"
        case "21": return "BusyRepeatRequest"
        case "22": return "ConditionsNotCorrect"
        case "24": return "RequestSequenceError"
        case "31": return "RequestOutOfRange"
        case "33": return "SecurityAccessDenied"
        case "78": return "ResponsePending"
        case "7E": return "SubFunctionNotSupportedInActiveSession"
        case "7F": return "ServiceNotSupportedInActiveSession"
        default: return "NRC 0x\(code)"
        }
    }

    private func asciiHint(fromHex hex: String) -> String? {
        guard hex.count >= 8, hex.count % 2 == 0 else { return nil }
        var bytes: [UInt8] = []
        var idx = hex.startIndex
        while idx < hex.endIndex {
            let next = hex.index(idx, offsetBy: 2)
            if let b = UInt8(hex[idx..<next], radix: 16) { bytes.append(b) }
            idx = next
        }
        let printable = bytes.filter { $0 >= 32 && $0 <= 126 }
        guard printable.count >= 4, printable.count * 2 >= bytes.count else { return nil }
        return String(bytes: bytes.map { ($0 >= 32 && $0 <= 126) ? $0 : 46 }, encoding: .ascii)
    }

    private func isHexLine(_ s: String) -> Bool {
        let clean = s.uppercased().replacingOccurrences(of: " ", with: "")
        guard !clean.isEmpty else { return false }
        return clean.allSatisfy { ($0 >= "0" && $0 <= "9") || ($0 >= "A" && $0 <= "F") }
    }

    /// Must be called on `cmdQueue`. Pauses live PID polling and configures ELM327 with
    /// ATCAF1 (automatic 8-byte ISO-TP padding + hardware-speed Flow Control) and target CAN IDs.
    /// Automatically handles both 11-bit (3 hex chars, ATSP6) and 29-bit (8 hex chars, ATSP7 + ATCP).
    func udsAttachOnQueue(txHeader: String? = nil, rxFilter: String? = nil) {
        stopPolling()
        let tx = (txHeader ?? udsTxHeader).uppercased().trimmingCharacters(in: .whitespaces)
        let rx = (rxFilter ?? udsRxFilter).uppercased().trimmingCharacters(in: .whitespaces)

        let is29Bit = tx.count == 8
        var setup = ["ATE0", "ATL0", "ATS0", "ATCAF1", "ATH0", "ATAT1", "ATST64"]
        if is29Bit {
            setup.append("ATSP7")
            setup.append("ATCP\(tx.prefix(2))")
            setup.append("ATSH\(tx.dropFirst(2))")
        } else {
            setup.append("ATSP6")
            if !tx.isEmpty { setup.append("ATSH\(tx)") }
        }
        if !rx.isEmpty && tx != "7DF" && tx != "18DB33F1" {
            setup.append("ATCRA\(rx)")
        } else {
            setup.append("ATCRA")
        }

        var summary: [String] = []
        for c in setup {
            let r = sendELM(c, timeout: 2.0).joined(separator: " ")
            summary.append("\(c)=\(r.isEmpty ? "ok" : r)")
        }
        let dp = sendELM("ATDP", timeout: 2.0).joined(separator: " ")
        let dpn = sendELM("ATDPN", timeout: 2.0).joined(separator: " ")
        if !dp.isEmpty {
            DispatchQueue.main.async { self.udsProtocol = "\(dp) (\(dpn))" }
            appendUDSLog("BUS: \(dp) [\(dpn)]")
        }
        appendUDSLog("INIT: " + summary.joined(separator: " "))
        DispatchQueue.main.async { self.udsAttached = true }
    }

    /// Must be called on `cmdQueue`. Restores normal OBD polling addressing.
    func udsDetachOnQueue() {
        for c in ["ATCRA", "ATSP0", "ATSH7DF", "ATCAF1", "ATH0", "ATAT1"] {
            _ = sendELM(c, timeout: 2.0)
        }
        DispatchQueue.main.async {
            self.udsAttached = false
            self.udsSession = false
        }
        startPolling()
    }

    func udsStopSweep() {
        udsCancelFlag = true
    }

    /// Must be called on `cmdQueue`. Sends raw UDS payload with ELM327 ATCAF1 (8-byte padded CAN + auto Flow Control).
    func udsSendOnQueue(_ payload: String, timeout: TimeInterval = 5.0) -> String {
        let clean = payload.uppercased().replacingOccurrences(of: " ", with: "")
        guard !clean.isEmpty, clean.count % 2 == 0,
              UInt8(clean.prefix(2), radix: 16) != nil else { return "ERR: BAD HEX" }

        appendUDSLog("TX [\(udsTxHeader)]: \(clean)", isTx: true)
        let lines = sendELM(clean, timeout: timeout)
        if lines.isEmpty {
            let err = "ERR: TIMEOUT (adapter silent)"
            appendUDSLog("RX: \(err)")
            return err
        }

        let joinedRaw = lines.joined(separator: " | ")
        // Catch plain ELM error messages immediately and log them clearly
        let upperJoined = joinedRaw.uppercased()
        if upperJoined.contains("NO DATA") || upperJoined.contains("UNABLE TO CONNECT") ||
           upperJoined.contains("CAN ERROR") || upperJoined.contains("BUS INIT") ||
           upperJoined == "?" {
            let err = "ERR: \(joinedRaw)"
            appendUDSLog("RX: \(err)")
            return err
        }

        // Reassemble ELM327 ATCAF1 multi-line ("014" / "0:..." / "1:...") OR single-line hex OR ATH1 headered frames
        var collected = ""
        var expectedBytes = 0
        let hasIndexedLines = lines.contains { $0.contains(":") }

        if hasIndexedLines {
            for line in lines {
                let t = line.uppercased().replacingOccurrences(of: " ", with: "")
                if let colon = t.firstIndex(of: ":") {
                    let after = String(t[t.index(after: colon)...])
                    if isHexLine(after) { collected += after }
                } else if t.count == 3, let lenVal = Int(t, radix: 16) {
                    expectedBytes = lenVal
                }
            }
        } else {
            for line in lines {
                var t = line.uppercased().replacingOccurrences(of: " ", with: "")
                guard isHexLine(t) else { continue }
                // Handle optional 11-bit header (e.g. 7E8...) if an adapter kept ATH1 on
                if t.count >= 7 && (t.hasPrefix("7E") || t.hasPrefix("7")) && (t.count % 2 == 1) {
                    t = String(t.dropFirst(3))
                    if let pci = Int(t.prefix(1), radix: 16) {
                        if pci == 0, t.count >= 2, let l = Int(t.dropFirst(1).prefix(1), radix: 16) {
                            collected += String(t.dropFirst(2).prefix(l * 2))
                            continue
                        } else if pci == 1, t.count >= 4 {
                            expectedBytes = (Int(t.dropFirst(1).prefix(1), radix: 16) ?? 0) * 256 + (Int(t.dropFirst(2).prefix(2), radix: 16) ?? 0)
                            collected += String(t.dropFirst(4))
                            continue
                        } else if pci == 2, t.count >= 2 {
                            collected += String(t.dropFirst(2))
                            continue
                        }
                    }
                }
                collected += t
            }
        }

        if collected.isEmpty {
            let err = "ERR: UNPARSED (\(joinedRaw))"
            appendUDSLog("RX: \(err)")
            return err
        }
        if expectedBytes > 0 {
            collected = String(collected.prefix(expectedBytes * 2))
        }

        // Handle 7F xx 78 (ResponsePending) embedded before real reply
        if collected.hasPrefix("7F") && collected.count >= 6 {
            let svc = String(collected.dropFirst(2).prefix(2))
            let nrc = String(collected.dropFirst(4).prefix(2))
            if nrc == "78" && collected.count > 6 {
                collected = String(collected.dropFirst(6))
            } else {
                let neg = "NEG \(nrc) \(decodeNRC(nrc)) (svc \(svc))"
                appendUDSLog("RX: \(neg) [raw: \(joinedRaw)]")
                return neg
            }
        }

        let pos = "POS \(collected)"
        if let txt = asciiHint(fromHex: String(collected.dropFirst(min(6, collected.count)))) {
            appendUDSLog("RX: \(pos)  \"\(txt)\"")
            return "\(pos) (\"\(txt)\")"
        }
        appendUDSLog("RX: \(pos)")
        return pos
    }

    // ---- public UI actions (all serialized cleanly on cmdQueue) ----

    func udsSelectTarget(tx: String, rx: String) {
        let cleanTx = tx.uppercased().trimmingCharacters(in: .whitespaces)
        let cleanRx = rx.uppercased().trimmingCharacters(in: .whitespaces)
        udsTxHeader = cleanTx
        udsRxFilter = cleanRx
        guard connectionState.isConnected else { return }
        udsBusy = true
        udsStatus = "Switching target → TX \(cleanTx) / RX \(cleanRx.isEmpty ? "ANY" : cleanRx)…"
        cmdQueue.async { [weak self] in
            guard let self = self else { return }
            self.udsAttachOnQueue(txHeader: cleanTx, rxFilter: cleanRx)
            DispatchQueue.main.async {
                self.udsSession = false
                self.udsStatus = "Target TX \(cleanTx) / RX \(cleanRx.isEmpty ? "ANY" : cleanRx) ready"
                self.udsBusy = false
            }
        }
    }

    /// Tests what services the confirmed Engine ECU (7E0/7E8) actually supports (OBD Mode 09, KWP2000, UDS).
    func udsProbe7E0Services() {
        udsCancelFlag = false
        DispatchQueue.main.async {
            self.udsBusy = true
            self.udsStatus = "Probing 7E0/7E8 for OBD Mode 09, KWP2000 & UDS services…"
        }
        cmdQueue.async { [weak self] in
            guard let self = self else { return }
            self.udsAttachOnQueue(txHeader: "7E0", rxFilter: "7E8")
            let probes: [(String, String)] = [
                ("OBD PIDs", "0100"),
                ("Mode09 Caps", "0900"),
                ("OBD VIN", "0902"),
                ("OBD CalID", "0904"),
                ("OBD ECU Name", "090A"),
                ("UDS Default", "1001"),
                ("UDS Ext", "1003"),
                ("KWP Default", "1081"),
                ("KWP Diag", "1085"),
                ("KWP Ext", "1092"),
                ("KWP ReadID", "1A80"),
                ("KWP Local00", "2100"),
                ("UDS PartNo", "22F187"),
                ("UDS VIN", "22F190"),
                ("TesterPres", "3E00"),
                ("KWP Pres", "3E")
            ]
            var hits = 0
            for (label, cmd) in probes {
                if self.udsCancelFlag { break }
                let resp = self.udsSendOnQueue(cmd, timeout: 1.5)
                if resp.hasPrefix("POS") || resp.hasPrefix("NEG") {
                    hits += 1
                    self.appendUDSLog("★ \(label) (\(cmd)) → \(resp)")
                }
            }
            DispatchQueue.main.async {
                self.udsStatus = "7E0 service probe done — \(hits) responding service(s) logged."
                self.udsBusy = false
            }
        }
    }

    /// Probes 29-bit CAN (ATSP7, 500 kbps) for functional 18DB33F1 and physical 18DAxxF1 Bosch/KTM modules.
    func udsHunt29BitECUs() {
        udsCancelFlag = false
        DispatchQueue.main.async {
            self.udsBusy = true
            self.udsStatus = "Hunting 29-bit CAN ECUs (ATSP7 18DAxxF1)…"
        }
        cmdQueue.async { [weak self] in
            guard let self = self else { return }
            self.stopPolling()
            self.appendUDSLog("29-BIT HUNT START (ATSP7 / 500k 29-bit)")
            for c in ["ATE0", "ATL0", "ATS0", "ATCAF1", "ATH1", "ATCRA", "ATSP7", "ATST0C", "ATCP18"] {
                _ = self.sendELM(c, timeout: 1.5)
            }
            var found: [String] = []
            func check(_ txFull: String, _ probe: String, _ lines: [String]) {
                for line in lines {
                    let u = line.uppercased().replacingOccurrences(of: " ", with: "")
                    if u.isEmpty || u.contains("NODATA") || u.contains("ERROR") || u.contains("UNABLE") || u == "?" || u == "OK" { continue }
                    let hdr = u.count >= 8 ? String(u.prefix(8)) : u
                    let tag = "29b TX \(txFull) → RX \(hdr) (\(probe): \(u.prefix(24)))"
                    self.appendUDSLog("★ FOUND: \(tag)")
                    if !found.contains(where: { $0.hasPrefix("29b TX \(txFull) → RX \(hdr)") }) {
                        found.append(tag)
                    }
                }
            }

            // Functional 29-bit broadcast
            _ = self.sendELM("ATSHDB33F1", timeout: 1.0)
            for p in ["0100", "3E00", "1003"] {
                if self.udsCancelFlag { break }
                check("18DB33F1", p, self.sendELM(p, timeout: 0.8))
            }

            // Common Bosch/Continental/KTM 29-bit target node addresses
            let nodes = ["00", "01", "10", "11", "12", "14", "17", "18", "20", "28", "29", "30", "33", "40", "50", "60", "61", "70", "72", "80", "90", "A0", "B0", "C0", "D0", "E0", "F0"]
            for n in nodes {
                if self.udsCancelFlag { break }
                let tx = "18DA\(n)F1"
                _ = self.sendELM("ATSHDA\(n)F1", timeout: 0.8)
                check(tx, "3E00", self.sendELM("3E00", timeout: 0.5))
                check(tx, "1003", self.sendELM("1003", timeout: 0.5))
            }

            self.udsAttachOnQueue(txHeader: "7E0", rxFilter: "7E8")
            DispatchQueue.main.async {
                if !found.isEmpty { self.udsDiscoveredECUs.append(contentsOf: found) }
                self.udsStatus = found.isEmpty
                    ? "29-bit hunt finished — 0 replies on ATSP7."
                    : "29-bit hunt found \(found.count) module(s)!"
                self.udsBusy = false
            }
        }
    }

    /// Fast full 11-bit CAN ID UDS hunter (e.g. 0x700...0x7FF or 0x600...0x6FF) at ATST 0A (~40ms/ID).
    func udsSweep11BitRange(start: Int, end: Int) {
        udsCancelFlag = false
        let label = String(format: "0x%03X–0x%03X", start, end)
        DispatchQueue.main.async {
            self.udsBusy = true
            self.udsStatus = "Sweeping 11-bit CAN IDs \(label)…"
        }
        cmdQueue.async { [weak self] in
            guard let self = self else { return }
            self.stopPolling()
            self.appendUDSLog("11-BIT SWEEP START: \(label) (ATSP6, ATST0A)")
            for c in ["ATE0", "ATL0", "ATS0", "ATCAF1", "ATH1", "ATCRA", "ATSP6", "ATST0A"] {
                _ = self.sendELM(c, timeout: 1.5)
            }
            var found: [String] = []
            let total = end - start + 1
            for idVal in start...end {
                if self.udsCancelFlag {
                    self.appendUDSLog("SWEEP CANCELLED at \(String(format: "%03X", idVal))")
                    break
                }
                let tx = String(format: "%03X", idVal)
                if (idVal - start) % 16 == 0 {
                    let done = idVal - start
                    DispatchQueue.main.async {
                        self.udsStatus = "Sweeping \(label) — TX \(tx) (\(done)/\(total)) · \(found.count) found"
                    }
                }
                _ = self.sendELM("ATSH\(tx)", timeout: 0.5)
                let lines = self.sendELM("3E00", timeout: 0.4)
                for line in lines {
                    let u = line.uppercased().replacingOccurrences(of: " ", with: "")
                    if u.isEmpty || u.contains("NODATA") || u.contains("ERROR") || u.contains("STOPPED") || u == "?" || u == "OK" { continue }
                    let hdr = u.count >= 3 ? String(u.prefix(3)) : u
                    let tag = "TX \(tx) → RX \(hdr) (3E00: \(u.prefix(20)))"
                    self.appendUDSLog("★ FOUND: \(tag)")
                    found.append(tag)
                }
            }
            self.udsAttachOnQueue()
            DispatchQueue.main.async {
                if !found.isEmpty { self.udsDiscoveredECUs.append(contentsOf: found) }
                self.udsStatus = "Sweep \(label) done — \(found.count) responding ID(s) found."
                self.udsBusy = false
            }
        }
    }

    /// Passive 2-second CAN bus sniffer (ATMA) — discovers every active broadcast arbitration ID on the bike.
    func udsSniffLiveCAN() {
        udsCancelFlag = false
        DispatchQueue.main.async {
            self.udsBusy = true
            self.udsStatus = "Sniffing live KTM CAN bus traffic (2s)…"
        }
        cmdQueue.async { [weak self] in
            guard let self = self else { return }
            self.stopPolling()
            for c in ["ATE0", "ATL0", "ATS0", "ATH1", "ATCRA", "ATSP6"] {
                _ = self.sendELM(c, timeout: 1.5)
            }
            // Start ATMA for 1.8s, then send CR to cleanly abort monitor mode
            let raw = self.sendRaw("ATMA", timeout: 1.8)
            _ = self.sendRaw("", timeout: 1.0) // abort ATMA back to '>' prompt
            let lines = self.cleanResponse(raw)
            var seen: [String: String] = [:]
            for line in lines {
                let u = line.uppercased().replacingOccurrences(of: " ", with: "")
                guard u.count >= 5, self.isHexLine(u) else { continue }
                let id = String(u.prefix(3))
                if seen[id] == nil { seen[id] = String(u.dropFirst(3).prefix(16)) }
            }
            let sortedIDs = seen.keys.sorted()
            self.appendUDSLog("CAN SNIFF: \(sortedIDs.count) live IDs: \(sortedIDs.joined(separator: ", "))")
            for id in sortedIDs.prefix(25) {
                self.appendUDSLog("  LIVE \(id): \(seen[id] ?? "")")
            }
            self.udsAttachOnQueue()
            DispatchQueue.main.async {
                self.udsStatus = "Live CAN sniff saw \(sortedIDs.count) active bus ID(s) — see log."
                self.udsBusy = false
            }
        }
    }

    func udsScanECUs() {
        udsProbe7E0Services()
    }

    func udsEnterSession(_ sessionHex: String = "1003") {
        DispatchQueue.main.async { self.udsBusy = true; self.udsStatus = "Attaching & entering session (\(sessionHex))…" }
        cmdQueue.async { [weak self] in
            guard let self = self else { return }
            self.udsAttachOnQueue()
            let resp = self.udsSendOnQueue(sessionHex, timeout: 4.0)
            let ok = resp.hasPrefix("POS 50")
            DispatchQueue.main.async {
                self.udsSession = ok
                self.udsStatus = ok ? "In session \(sessionHex) (\(resp))" : "Session \(sessionHex) → \(resp)"
                self.udsBusy = false
            }
        }
    }

    func udsLeaveSession() {
        DispatchQueue.main.async { self.udsBusy = true; self.udsStatus = "Leaving UDS & resuming live polling…" }
        cmdQueue.async { [weak self] in
            guard let self = self else { return }
            if self.udsSession { _ = self.udsSendOnQueue("1001", timeout: 2.0) }
            self.udsDetachOnQueue()
            DispatchQueue.main.async {
                self.udsSession = false
                self.udsStatus = "Left workshop — normal live polling resumed"
                self.udsBusy = false
            }
        }
    }

    func udsReadPreset(_ title: String, payload: String) {
        DispatchQueue.main.async { self.udsBusy = true; self.udsStatus = "Sending \(title) (\(payload))…" }
        cmdQueue.async { [weak self] in
            guard let self = self else { return }
            if !self.udsAttached { self.udsAttachOnQueue() }
            let resp = self.udsSendOnQueue(payload, timeout: 5.0)
            DispatchQueue.main.async {
                self.udsStatus = "\(title): \(resp.prefix(140))"
                self.udsBusy = false
            }
        }
    }

    func udsSendRawAsync(_ payload: String) {
        DispatchQueue.main.async { self.udsBusy = true; self.udsStatus = "TX \(payload)…" }
        cmdQueue.async { [weak self] in
            guard let self = self else { return }
            if !self.udsAttached { self.udsAttachOnQueue() }
            let resp = self.udsSendOnQueue(payload, timeout: 5.0)
            DispatchQueue.main.async {
                self.udsStatus = String(resp.prefix(140))
                self.udsBusy = false
            }
        }
    }

    /// Probe DIDs F180..F1FF — read-only discovery sweep for identity/service/clock data.
    func udsProbeDIDRange() {
        DispatchQueue.main.async { self.udsBusy = true; self.udsStatus = "Sweeping DIDs F180–F1FF on \(self.udsTxHeader) (read-only)…" }
        cmdQueue.async { [weak self] in
            guard let self = self else { return }
            if !self.udsAttached { self.udsAttachOnQueue() }
            var hits = 0
            let start: UInt16 = 0xF180
            for i in start...0xF1FF {
                let hex = String(i, radix: 16).uppercased()
                let resp = self.udsSendOnQueue("22" + hex, timeout: 2.0)
                if resp.hasPrefix("POS 62") {
                    hits += 1
                    self.appendUDSLog("★ DID \(hex) → \(resp)")
                }
            }
            DispatchQueue.main.async {
                self.udsStatus = "DID sweep done on \(self.udsTxHeader) — \(hits) responding DIDs logged."
                self.udsBusy = false
            }
        }
    }
}
extension OBDEngine: CBCentralManagerDelegate {

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        switch central.state {
        case .poweredOn:
            bleReady = true
            bleDenied = false
            appendLog("Bluetooth powered on.")
        case .poweredOff:
            bleReady = false
            appendLog("Bluetooth is off.")
        case .unauthorized:
            bleReady = false
            bleDenied = true
            appendLog("Bluetooth permission denied — enable it in iOS Settings.")
        case .unsupported:
            bleReady = false
            appendLog("Bluetooth LE unsupported on this device.")
        default:
            bleReady = false
        }
    }

    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral, advertisementData: [String: Any], rssi RSSI: NSNumber) {
        let name = peripheral.name ?? (advertisementData[CBAdvertisementDataLocalNameKey] as? String) ?? "Unknown"
        if let idx = discovered.firstIndex(where: { $0.id == peripheral.identifier }) {
            discovered[idx].rssi = RSSI.intValue
            return
        }
        guard name != "Unknown" else { return }
        let serviceKeys = obdServiceNames.map { "\($0.uuid)" }
        let advertised = (advertisementData[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID])?.map { $0.uuidString } ?? []
        let likely = knownOBDNameHints.contains { name.uppercased().contains($0) } || advertised.contains { s in serviceKeys.contains(s) }
        let device = OBDDevice(id: peripheral.identifier, name: name, rssi: RSSI.intValue, likelyOBD: likely)
        discovered.append(device)
        discovered.sort { a, b in
            if a.likelyOBD != b.likelyOBD { return a.likelyOBD }
            return a.rssi > b.rssi
        }
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        appendLog("Connected — discovering services…")
        peripheral.delegate = self
        peripheral.discoverServices(nil)
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        appendLog("Connection failed: \(error?.localizedDescription ?? "unknown error")")
        connectionState = .disconnected
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        if connectionState == .connected || connectionState == .initializing {
            appendLog("Adapter disconnected (\(error?.localizedDescription ?? "normal"))")
            stopPolling()
            connectionState = .disconnected
        }
    }
}

// MARK: - CBPeripheralDelegate

extension OBDEngine: CBPeripheralDelegate {

    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard let services = peripheral.services, !services.isEmpty else {
            appendLog("No services on adapter.")
            return
        }
        let wanted = obdServiceNames.map { $0.uuid }
        for service in services {
            if wanted.contains(service.uuid.uuidString) {
                adapterServiceUUID = service.uuid
                serviceForChar = service
                appendLog("Found OBD service \(service.uuid.uuidString)")
                peripheral.discoverCharacteristics(nil, for: service)
                return
            }
        }
        // Fall back to first service that has writable characteristics
        if let first = services.first {
            adapterServiceUUID = first.uuid
            serviceForChar = first
            appendLog("Using fallback service \(first.uuid.uuidString)")
            peripheral.discoverCharacteristics(nil, for: first)
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        guard let chars = service.characteristics else { return }
        let serviceName = service.uuid.uuidString
        let layout = obdServiceNames.first { $0.uuid == serviceName }

        var write: CBCharacteristic?
        var notify: CBCharacteristic?

        if let l = layout {
            write = chars.first { $0.uuid.uuidString == l.write }
            notify = chars.first { $0.uuid.uuidString == l.notify }
        }
        if write == nil {
            write = chars.first { $0.properties.contains(.write) || $0.properties.contains(.writeWithoutResponse) }
        }
        if notify == nil {
            notify = chars.first { $0.properties.contains(.notify) || $0.properties.contains(.indicate) }
        }

        guard let w = write, let n = notify else {
            appendLog("Adapter service missing write/notify characteristics.")
            return
        }

        writeChar = w
        notifyChar = n
        appendLog("Write char \(w.uuid.uuidString), notify char \(n.uuid.uuidString) — subscribing…")
        peripheral.setNotifyValue(true, for: n)
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?) {
        if let error = error {
            appendLog("Subscribe failed: \(error.localizedDescription)")
            return
        }
        appendLog("Subscribed ✓ — handshaking with ELM327…")
        cmdQueue.async { [weak self] in
            self?.initializeELM()
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard characteristic == notifyChar, let data = characteristic.value else { return }
        let chunk = String(data: data, encoding: .ascii) ?? String(data: data, encoding: .isoLatin1) ?? ""
        guard !chunk.isEmpty else { return }

        responseLock.lock()
        responseBuffer += chunk
        let complete = responseBuffer.contains(">")
        let current = responseBuffer
        responseLock.unlock()

        if complete {
            responseSemaphore.signal()
        }
        if chunk.contains("NO DATA") || chunk.contains("UNABLE") || chunk.contains("ERROR") {
            appendLog("ELM: \(chunk.trimmingCharacters(in: .whitespacesAndNewlines))")
        }
        _ = current
    }
}

// MARK: - DTC descriptions

let DTC_DESCRIPTIONS: [String: String] = [
    "P0087": "Fuel rail pressure too low",
    "P0106": "MAP sensor range/performance",
    "P0107": "MAP sensor circuit low",
    "P0108": "MAP sensor circuit high",
    "P0111": "Intake air temp sensor range",
    "P0112": "IAT sensor circuit low",
    "P0113": "IAT sensor circuit high",
    "P0116": "Coolant temp sensor range",
    "P0117": "Coolant temp circuit low",
    "P0118": "Coolant temp circuit high",
    "P0121": "Throttle position sensor range",
    "P0122": "TPS circuit low",
    "P0123": "TPS circuit high",
    "P0130": "O2 sensor circuit (bank 1)",
    "P0131": "O2 sensor low voltage",
    "P0132": "O2 sensor high voltage",
    "P0133": "O2 sensor slow response",
    "P0134": "O2 sensor no activity",
    "P0171": "System too lean (bank 1)",
    "P0172": "System too rich (bank 1)",
    "P0217": "Engine over-temperature",
    "P0218": "Transmission over-temperature",
    "P0230": "Fuel pump primary circuit",
    "P0261": "Cylinder 1 injector low",
    "P0262": "Cylinder 1 injector high",
    "P0264": "Cylinder 2 injector low",
    "P0265": "Cylinder 2 injector high",
    "P0300": "Random/multiple misfire",
    "P0301": "Cylinder 1 misfire",
    "P0302": "Cylinder 2 misfire",
    "P0327": "Knock sensor circuit low",
    "P0335": "Crank position sensor A",
    "P0340": "Cam position sensor circuit",
    "P0500": "Vehicle speed sensor fault",
    "P0562": "System voltage low",
    "P0563": "System voltage high",
    "P0603": "ECU keep-alive memory error",
    "P0605": "ECU read-only memory error",
    "P0650": "MIL control circuit",
    "P0700": "Transmission control system",
    "C0010": "ABS hydraulic pump circuit",
    "C0031": "Left front wheel speed sensor",
    "C0034": "Right front wheel speed sensor",
    "C0040": "Left front wheel speed sensor",
    "U0100": "Lost comm with ECM/PCM",
    "U0121": "Lost comm with ABS module",
    "U0140": "Lost comm with body control module"
]

func describeDTC(_ code: String) -> String {
    if let known = DTC_DESCRIPTIONS[code] { return known }
    guard let first = code.first else { return "Unknown fault" }
    let area: String
    switch first {
    case "P": area = "Powertrain (engine/transmission)"
    case "C": area = "Chassis (ABS/suspension)"
    case "B": area = "Body (interior/comfort)"
    case "U": area = "Network (communication)"
    default: area = "Unknown system"
    }
    return "Manufacturer-specific — \(area)"
}

// MARK: - Root app

@main
struct DukePulseApp: App {
    @StateObject private var engine = OBDEngine.shared

    var body: some Scene {
        WindowGroup {
            DukePulseRootView()
                .environmentObject(engine)
                .preferredColorScheme(.dark)
        }
    }
}

struct WorkshopView: View {
    @EnvironmentObject var engine: OBDEngine
    @State private var cmdText = ""
    @State private var customTx = ""
    @State private var customRx = ""
    @State private var copiedNotice = false

    private let targets: [(label: String, tx: String, rx: String)] = [
        ("ECU 7E0", "7E0", "7E8"),
        ("MOD1 7E1", "7E1", "7E9"),
        ("DASH 7E2", "7E2", "7EA"),
        ("BCAST 7DF", "7DF", "")
    ]

    var body: some View {
        ScrollView {
            VStack(spacing: 12) {
                Text("UDS WORKSHOP — KTM DIAGNOSTICS")
                    .font(.system(size: 13, weight: .heavy, design: .monospaced))
                    .foregroundColor(Color(red: 1.0, green: 0.42, blue: 0.04))

                if !engine.udsProtocol.isEmpty {
                    Text("BUS: \(engine.udsProtocol)")
                        .font(.system(size: 10, weight: .semibold, design: .monospaced))
                        .foregroundColor(.cyan.opacity(0.9))
                }

                // Target ECU selector chips
                HStack(spacing: 6) {
                    ForEach(targets.indices, id: \.self) { idx in
                        let t = targets[idx]
                        let selected = engine.udsTxHeader == t.tx
                        Button {
                            engine.udsSelectTarget(tx: t.tx, rx: t.rx)
                        } label: {
                            Text(t.label)
                                .font(.system(size: 10, weight: .bold, design: .monospaced))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 7)
                                .background(selected ? Color(red: 1.0, green: 0.42, blue: 0.04) : Color.white.opacity(0.08))
                                .foregroundColor(.white)
                                .cornerRadius(7)
                        }
                        .disabled(engine.udsBusy)
                    }
                }

                // Custom 11-bit (e.g. 731/739) or 29-bit (e.g. 18DA17F1/18DAF117) target
                HStack(spacing: 6) {
                    TextField("TX e.g. 7E0 or 18DA10F1", text: $customTx)
                        .textFieldStyle(.roundedBorder)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.characters)
                        .font(.system(size: 11, design: .monospaced))
                    TextField("RX (opt)", text: $customRx)
                        .textFieldStyle(.roundedBorder)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.characters)
                        .font(.system(size: 11, design: .monospaced))
                        .frame(width: 90)
                    Button("SET") {
                        let tx = customTx.trimmingCharacters(in: .whitespaces)
                        guard !tx.isEmpty else { return }
                        engine.udsSelectTarget(tx: tx, rx: customRx.trimmingCharacters(in: .whitespaces))
                    }
                    .font(.system(size: 10, weight: .heavy, design: .monospaced))
                    .padding(.horizontal, 10).padding(.vertical, 8)
                    .background(Color.white.opacity(0.14)).foregroundColor(.white).cornerRadius(7)
                    .disabled(engine.udsBusy)
                }

                // Discovery Suite (4 fast KTM bus hunters)
                Group {
                    HStack(spacing: 8) {
                        Button {
                            engine.udsProbe7E0Services()
                        } label: {
                            Text("TEST 7E0 PROTOCOLS")
                                .frame(maxWidth: .infinity).padding(10)
                                .background(Color(red: 0.08, green: 0.34, blue: 0.50))
                                .foregroundColor(.white).cornerRadius(8)
                        }
                        .disabled(engine.udsBusy || !engine.connectionState.isConnected)

                        Button {
                            engine.udsHunt29BitECUs()
                        } label: {
                            Text("HUNT 29-BIT ECUs")
                                .frame(maxWidth: .infinity).padding(10)
                                .background(Color(red: 0.28, green: 0.16, blue: 0.50))
                                .foregroundColor(.white).cornerRadius(8)
                        }
                        .disabled(engine.udsBusy || !engine.connectionState.isConnected)
                    }
                    .font(.system(size: 10, weight: .heavy, design: .monospaced))

                    HStack(spacing: 8) {
                        Button {
                            engine.udsSweep11BitRange(start: 0x700, end: 0x7FF)
                        } label: {
                            Text("SWEEP 0x700–7FF")
                                .frame(maxWidth: .infinity).padding(9)
                                .background(Color(red: 0.08, green: 0.28, blue: 0.36))
                                .foregroundColor(.white).cornerRadius(8)
                        }
                        .disabled(engine.udsBusy || !engine.connectionState.isConnected)

                        Button {
                            engine.udsSweep11BitRange(start: 0x600, end: 0x6FF)
                        } label: {
                            Text("SWEEP 0x600–6FF")
                                .frame(maxWidth: .infinity).padding(9)
                                .background(Color(red: 0.08, green: 0.28, blue: 0.36))
                                .foregroundColor(.white).cornerRadius(8)
                        }
                        .disabled(engine.udsBusy || !engine.connectionState.isConnected)

                        Button {
                            engine.udsSniffLiveCAN()
                        } label: {
                            Text("SNIFF CAN")
                                .frame(maxWidth: .infinity).padding(9)
                                .background(Color(red: 0.14, green: 0.36, blue: 0.24))
                                .foregroundColor(.white).cornerRadius(8)
                        }
                        .disabled(engine.udsBusy || !engine.connectionState.isConnected)
                    }
                    .font(.system(size: 10, weight: .heavy, design: .monospaced))

                    if engine.udsBusy {
                        Button {
                            engine.udsStopSweep()
                        } label: {
                            Text("STOP SWEEP")
                                .frame(maxWidth: .infinity).padding(8)
                                .background(Color.red.opacity(0.75))
                                .foregroundColor(.white).cornerRadius(8)
                        }
                        .font(.system(size: 10, weight: .heavy, design: .monospaced))
                    }
                }

                HStack(spacing: 8) {
                    Button {
                        engine.udsEnterSession("1003")
                    } label: {
                        Text("ENTER UDS (1003)").frame(maxWidth: .infinity).padding(10)
                            .background(engine.udsSession ? Color(red: 0.2, green: 0.5, blue: 0.2).opacity(0.85) : Color(red: 1.0, green: 0.42, blue: 0.04))
                            .foregroundColor(.white).cornerRadius(8)
                    }
                    .disabled(engine.udsBusy || !engine.connectionState.isConnected)
                    Button {
                        engine.udsLeaveSession()
                    } label: {
                        Text("LEAVE / POLL").frame(maxWidth: .infinity).padding(10)
                            .background(Color(red: 0.3, green: 0.3, blue: 0.35)).foregroundColor(.white).cornerRadius(8)
                    }
                    .disabled(engine.udsBusy || (!engine.udsAttached && !engine.udsSession))
                }
                .font(.system(size: 11, weight: .heavy, design: .monospaced))

                Text(engine.udsStatus)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundColor(.white.opacity(0.85))
                    .multilineTextAlignment(.center)

                if !engine.udsDiscoveredECUs.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("DISCOVERED MODULES:")
                            .font(.system(size: 10, weight: .heavy, design: .monospaced))
                            .foregroundColor(.green)
                        ForEach(engine.udsDiscoveredECUs, id: \.self) { hit in
                            Text(hit)
                                .font(.system(size: 10, design: .monospaced))
                                .foregroundColor(.white.opacity(0.9))
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
                    .background(Color.green.opacity(0.12))
                    .cornerRadius(8)
                }

                Group {
                    HStack(spacing: 8) {
                        engineButton("TESTER PRESENT (3E00)", "3E00")
                        engineButton("KWP EXT (1081)", "1081")
                    }
                    engineButton("READ VIN (OBD 0902)", "0902")
                    engineButton("READ ECU PART NO (22 F187)", "22F187")
                    engineButton("READ CALIBRATION ID (22 F189)", "22F189")
                    engineButton("READ VIN UDS (22 F190)", "22F190")
                    HStack(spacing: 8) {
                        engineButton("DTC SETTING OFF (2801)", "2801")
                        engineButton("DTC SETTING ON (2802)", "2802")
                    }
                    engineButton("SWEEP DIDs F180–F1FF (seeks clock/service data)", "SWEEP")
                }

                Divider().overlay(Color.white.opacity(0.15))

                Text("RAW TESTER (TX \(engine.udsTxHeader))")
                    .font(.system(size: 13, weight: .heavy, design: .monospaced))
                    .foregroundColor(Color(red: 1.0, green: 0.42, blue: 0.04))
                HStack(spacing: 8) {
                    TextField("hex payload e.g. 22F190 or 0902", text: $cmdText)
                        .textFieldStyle(.roundedBorder)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.characters)
                        .font(.system(size: 13, design: .monospaced))
                    Button {
                        let t = cmdText.trimmingCharacters(in: .whitespaces)
                        guard !t.isEmpty else { return }
                        cmdText = ""
                        engine.udsSendRawAsync(t)
                    } label: {
                        Image(systemName: "paperplane.fill").foregroundColor(Color(red: 1.0, green: 0.42, blue: 0.04))
                    }
                    .disabled(engine.udsBusy || !engine.connectionState.isConnected)
                }

                HStack {
                    Text("UDS LOG")
                        .font(.system(size: 11, weight: .heavy, design: .monospaced))
                        .foregroundColor(.white.opacity(0.6))
                    Spacer()
                    Button {
                        let txt = engine.udsLog.map { "\($0.ts) \($0.text)" }.joined(separator: "\n")
                        UIPasteboard.general.string = txt
                        copiedNotice = true
                        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) { copiedNotice = false }
                    } label: {
                        Text(copiedNotice ? "COPIED!" : "COPY LOG")
                            .font(.system(size: 10, weight: .bold, design: .monospaced))
                            .padding(.horizontal, 8).padding(.vertical, 4)
                            .background(Color.white.opacity(0.12))
                            .foregroundColor(.white)
                            .cornerRadius(6)
                    }
                    .disabled(engine.udsLog.isEmpty)
                }

                ForEach(Array(engine.udsLog.suffix(80).reversed())) { e in
                    HStack(alignment: .top, spacing: 6) {
                        Text(e.ts).font(.system(size: 9, design: .monospaced)).foregroundColor(.white.opacity(0.5))
                        Text(e.text).font(.system(size: 10, design: .monospaced)).foregroundColor(e.isTx ? .cyan : .white.opacity(0.88))
                        Spacer()
                    }
                }
                if !engine.connectionState.isConnected {
                    Text("Connect the ELM327 in the CONNECT tab first — the workshop pauses live polling while active.")
                        .font(.system(size: 10)).foregroundColor(.yellow)
                }
                Text("Write services (2E / 31) are attempted only on your say-so via the raw tester. Calibration/flash access is protected by the ECU's security key and is not attempted here.")
                    .font(.system(size: 9)).foregroundColor(.white.opacity(0.45))
            }
            .padding(.horizontal, 14)
            .padding(.top, 52)
            .padding(.bottom, 28)
        }
        .navigationTitle("UDS Workshop")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func engineButton(_ title: String, _ payload: String) -> some View {
        Button {
            if payload == "SWEEP" {
                engine.udsProbeDIDRange()
            } else if payload == "1081" {
                engine.udsEnterSession("1081")
            } else {
                engine.udsReadPreset(title, payload: payload)
            }
        } label: {
            Text(title).frame(maxWidth: .infinity).padding(10)
                .background(Color(red: 0.14, green: 0.05, blue: 0.02)).foregroundColor(.white.opacity(0.95)).cornerRadius(8)
        }
        .disabled(engine.udsBusy || !engine.connectionState.isConnected)
        .font(.system(size: 11, weight: .heavy, design: .monospaced))
    }
}

struct DukePulseRootView: View {
    @EnvironmentObject var engine: OBDEngine
    @State private var tab = 0

    var body: some View {
        TabView(selection: $tab) {
            DashboardView().tabItem { Label("Dash", systemImage: "gauge.high") }.tag(0)
            SensorsView().tabItem { Label("Sensors", systemImage: "waveform.path.ecg") }.tag(1)
            GarageView().tabItem { Label("Garage", systemImage: "motorcycle") }.tag(2)
            DiagnosticsView().tabItem { Label("Faults", systemImage: "wrench.and.screwdriver") }.tag(3)
            ConnectView().tabItem { Label("Connect", systemImage: "antenna.radiowaves.left.and.right") }.tag(4)
            HelmetView().tabItem { Label("Helm", systemImage: "eyeglasses") }.tag(5)
            WorkshopView().tabItem { Label("Shop", systemImage: "wrench.and.screwdriver.fill") }.tag(6)
        }
        .tint(Color(red: 1.0, green: 0.42, blue: 0.04))
        .onAppear { engine.startBluetooth() }
        .background(Color(red: 0.03, green: 0.03, blue: 0.045).ignoresSafeArea())
    }
}

// MARK: - Shared UI bits

struct KTMCard<Content: View>: View {
    let content: Content
    init(@ViewBuilder content: () -> Content) { self.content = content() }
    var body: some View {
        content
            .padding(16)
            .background(
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .fill(Color(red: 0.07, green: 0.07, blue: 0.095))
                    .overlay(
                        RoundedRectangle(cornerRadius: 20, style: .continuous)
                            .stroke(Color.white.opacity(0.06), lineWidth: 1)
                    )
            )
    }
}

let ktmOrange = Color(red: 1.0, green: 0.42, blue: 0.04)

struct ConnectionBadge: View {
    @EnvironmentObject var engine: OBDEngine

    var text: String {
        switch engine.connectionState {
        case .disconnected: return "Not connected"
        case .connecting(let n): return "Connecting \(n)…"
        case .initializing: return "Initialising ELM327…"
        case .connected: return "Live • \(engine.adapterInfo.isEmpty ? "ELM327" : engine.adapterInfo)"
        }
    }

    var color: Color {
        switch engine.connectionState {
        case .connected: return .green
        case .disconnected: return .gray
        default: return .orange
        }
    }

    var body: some View {
        HStack(spacing: 6) {
            Circle().fill(color).frame(width: 8, height: 8)
            Text(text).font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(Capsule().fill(Color.white.opacity(0.06)))
    }
}

// MARK: - Tab 1: Dashboard

struct DashboardView: View {
    @EnvironmentObject var engine: OBDEngine

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    HStack {
                        ConnectionBadge()
                        Spacer()
                        Button {
                            engine.resetSessionStats()
                        } label: {
                            Image(systemName: "arrow.counterclockwise.circle")
                                .font(.title3)
                        }
                    }
                    .padding(.horizontal, 4)

                    if engine.connectionState != .connected {
                        NotConnectedCard()
                    } else {
                        RPMSpeedGauges()
                        EngineHealthTiles()
                        SessionStatsCard()
                    }
                }
                .padding(16)
            }
            .background(Color(red: 0.03, green: 0.03, blue: 0.045).ignoresSafeArea())
            .navigationTitle("DukePulse")
            .navigationBarTitleDisplayMode(.inline)
        }
    }
}

struct NotConnectedCard: View {
    @EnvironmentObject var engine: OBDEngine

    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: "motorcycle")
                .font(.system(size: 52))
                .foregroundStyle(ktmOrange)
            Text("No OBD2 reader connected")
                .font(.headline)
            Text("Plug your Bluetooth ELM327 reader into the Duke 125's 4-pin diagnostic connector under the seat, ignition ON, then connect from the Connect tab.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            NavigationLink(destination: ConnectView()) {
                Label("Find my reader", systemImage: "dot.radiowaves.left.and.right")
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(.black)
                    .padding(.horizontal, 18)
                    .padding(.vertical, 10)
                    .background(Capsule().fill(ktmOrange))
            }
        }
        .padding(24)
        .frame(maxWidth: .infinity)
        .background(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .fill(Color(red: 0.07, green: 0.07, blue: 0.095))
        )
    }
}

struct GaugeRing: View {
    let label: String
    let value: String
    let unit: String
    let fraction: Double
    let color: Color

    var body: some View {
        VStack(spacing: 6) {
            ZStack {
                Circle()
                    .stroke(Color.white.opacity(0.07), lineWidth: 10)
                Circle()
                    .trim(from: 0, to: CGFloat(min(1, max(0.02, fraction))))
                    .stroke(
                        AngularGradient(colors: [color.opacity(0.45), color], center: .center),
                        style: StrokeStyle(lineWidth: 10, lineCap: .round)
                    )
                    .rotationEffect(.degrees(-90))
                VStack(spacing: 0) {
                    Text(value)
                        .font(.system(size: 30, weight: .heavy, design: .rounded))
                        .foregroundStyle(.white)
                        .contentTransition(.numericText())
                    Text(unit)
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(color)
                }
            }
            .frame(width: 128, height: 128)
            Text(label)
                .font(.caption.weight(.bold))
                .foregroundStyle(.secondary)
        }
    }
}

struct RPMSpeedGauges: View {
    @EnvironmentObject var engine: OBDEngine

    var body: some View {
        HStack(spacing: 14) {
            GaugeRing(
                label: "ENGINE RPM",
                value: engine.rpm.map { String(Int($0)) } ?? "--",
                unit: "rpm",
                fraction: (engine.rpm ?? 0) / 10500.0,
                color: (engine.rpm ?? 0) > 9200 ? Color.red : ktmOrange
            )
            GaugeRing(
                label: "SPEED",
                value: engine.speed.map { String(Int($0)) } ?? "--",
                unit: "km/h",
                fraction: (engine.speed ?? 0) / 160.0,
                color: .cyan
            )
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .fill(Color(red: 0.07, green: 0.07, blue: 0.095))
                .overlay(
                    RoundedRectangle(cornerRadius: 22, style: .continuous)
                        .stroke(Color.white.opacity(0.06), lineWidth: 1)
                )
        )
    }
}

struct EngineHealthTiles: View {
    @EnvironmentObject var engine: OBDEngine

    var coolant: Double? { engine.sensors.first { $0.id == "0105" }?.value }
    var oil: Double? { engine.sensors.first { $0.id == "015C" }?.value }
    var throttle: Double? { engine.sensors.first { $0.id == "0111" }?.value }
    var voltage: Double? { engine.sensors.first { $0.id == "0142" }?.value }

    var coolantColor: Color {
        guard let c = coolant else { return .gray }
        if c >= 110 { return .red }
        if c >= 98 { return .orange }
        return .green
    }

    var body: some View {
        LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 12) {
            EngineTile(title: "Coolant", value: coolant.map { "\(Int($0))°C" } ?? "--",
                       sub: coolant.map { $0 >= 110 ? "OVERHEATING" : ($0 >= 98 ? "Running hot" : "Normal") } ?? "waiting…",
                       icon: "thermometer.and.liquid.waves", tint: coolantColor)
            EngineTile(title: "Oil Temp", value: oil.map { "\(Int($0))°C" } ?? "--",
                       sub: oil.map { $0 >= 130 ? "Very hot" : "OK" } ?? "waiting…",
                       icon: "drop.degreesign", tint: oil.map { $0 >= 130 ? Color.red : Color.green } ?? .gray)
            EngineTile(title: "Throttle", value: throttle.map { "\(Int($0))%" } ?? "--",
                       sub: throttle.map { $0 >= 95 ? "Wide open" : "Position" } ?? "waiting…",
                       icon: "dial.max", tint: ktmOrange)
            EngineTile(title: "Battery", value: voltage.map { String(format: "%.1fV", $0) } ?? "--",
                       sub: voltage.map { $0 < 12.2 ? "Low — charge it" : ($0 > 15 ? "Over-charge" : "Charging OK") } ?? "waiting…",
                       icon: "bolt.car", tint: voltage.map { $0 < 12.2 ? Color.orange : Color.green } ?? .gray)
        }
    }
}

struct EngineTile: View {
    let title: String
    let value: String
    let sub: String
    let icon: String
    let tint: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Image(systemName: icon).font(.caption).foregroundStyle(tint)
                Text(title).font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
                Spacer()
            }
            Text(value)
                .font(.title2.weight(.heavy).monospacedDigit())
                .foregroundStyle(.white)
            Text(sub)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(tint)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(Color(red: 0.07, green: 0.07, blue: 0.095))
                .overlay(
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .stroke(tint.opacity(0.25), lineWidth: 1)
                )
        )
    }
}

struct SessionStatsCard: View {
    @EnvironmentObject var engine: OBDEngine

    var body: some View {
        KTMCard {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text("SESSION PEAKS")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(ktmOrange)
                    Text("Max \(Int(engine.sessionMaxRPM)) rpm • \(Int(engine.sessionMaxSpeed)) km/h")
                        .font(.subheadline.weight(.semibold).monospacedDigit())
                        .foregroundStyle(.white)
                }
                Spacer()
                Image(systemName: "chart.line.uptrend.xyaxis")
                    .font(.title3)
                    .foregroundStyle(ktmOrange)
            }
        }
    }
}

// MARK: - Tab 2: Sensors

struct SensorsView: View {
    @EnvironmentObject var engine: OBDEngine

    var body: some View {
        NavigationStack {
            List {
                if engine.connectionState != .connected {
                    Section {
                        HStack {
                            Image(systemName: "exclamationmark.triangle")
                                .foregroundStyle(.orange)
                            Text("Connect an OBD2 reader to see live sensor data.")
                                .font(.footnote)
                        }
                    }
                }
                Section("Live ECU data (KTM Duke 125)") {
                    ForEach(engine.sensors) { sensor in
                        HStack {
                            Image(systemName: sensor.icon)
                                .frame(width: 30)
                                .foregroundStyle(ktmOrange)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(sensor.name)
                                    .font(.subheadline.weight(.semibold))
                                if engine.supportedPIDs.isEmpty == false,
                                   engine.supportedPIDs.contains(sensor.id) == false {
                                    Text("not supported by ECU")
                                        .font(.caption2)
                                        .foregroundStyle(.orange)
                                }
                            }
                            Spacer()
                            Text(sensor.value == nil ? "--" : formatSensorValue(sensor))
                                .font(.headline.monospacedDigit())
                                .foregroundStyle(sensor.value == nil ? Color.gray : Color.white)
                            Text(sensor.unit)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .frame(width: 38, alignment: .leading)
                        }
                        .listRowBackground(Color(red: 0.07, green: 0.07, blue: 0.095))
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(Color(red: 0.03, green: 0.03, blue: 0.045))
            .navigationTitle("Sensors")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) { ConnectionBadge() }
            }
        }
    }

    private func formatSensorValue(_ s: OBDSensor) -> String {
        switch s.unit {
        case "%", "V": return String(format: "%.1f", s.value ?? 0)
        default: return String(format: "%.0f", s.value ?? 0)
        }
    }
}

// MARK: - Tab 3: Diagnostics

struct DiagnosticsView: View {
    @EnvironmentObject var engine: OBDEngine
    @State private var confirmClear = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    HStack {
                        Button {
                            engine.readFaultCodes()
                        } label: {
                            Label("Read Codes", systemImage: "doc.text.magnifyingglass")
                                .font(.subheadline.weight(.bold))
                                .foregroundStyle(.black)
                                .padding(.horizontal, 16)
                                .padding(.vertical, 10)
                                .background(Capsule().fill(ktmOrange))
                        }
                        .disabled(engine.connectionState != .connected)

                        Button(role: .destructive) {
                            confirmClear = true
                        } label: {
                            Label("Clear Codes", systemImage: "trash")
                                .font(.subheadline.weight(.bold))
                                .padding(.horizontal, 16)
                                .padding(.vertical, 10)
                                .background(Capsule().stroke(Color.red, lineWidth: 1.5))
                        }
                        .disabled(engine.connectionState != .connected || engine.dtcCodes.isEmpty)
                        .confirmationDialog(
                            "Clear all stored fault codes from the ECU?",
                            isPresented: $confirmClear,
                            titleVisibility: .visible
                        ) {
                            Button("Clear codes", role: .destructive) { engine.clearFaultCodes() }
                            Button("Cancel", role: .cancel) {}
                        } message: {
                            Text("This erases stored DTCs and the freeze frame. Only clear codes after fixing the fault.")
                        }
                        Spacer()
                    }

                    if engine.dtcCodes.isEmpty {
                        KTMCard {
                            VStack(spacing: 10) {
                                Image(systemName: "checkmark.seal")
                                    .font(.system(size: 40))
                                    .foregroundStyle(.green)
                                Text("No fault codes loaded")
                                    .font(.headline)
                                Text("Tap Read Codes with the bike's ignition ON to scan the ECU for stored DTCs.")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .multilineTextAlignment(.center)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 10)
                        }
                    } else {
                        ForEach(engine.dtcCodes, id: \.self) { code in
                            HStack(alignment: .top, spacing: 12) {
                                Text(code)
                                    .font(.title3.weight(.heavy).monospacedDigit())
                                    .foregroundStyle(code.hasPrefix("P") ? ktmOrange : .orange)
                                    .frame(width: 84, alignment: .leading)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(describeDTC(code))
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(.white)
                                    Text(dtcSystemHint(code))
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                            }
                            .padding(14)
                            .background(
                                RoundedRectangle(cornerRadius: 16, style: .continuous)
                                    .fill(Color(red: 0.07, green: 0.07, blue: 0.095))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                                            .stroke(Color.red.opacity(0.3), lineWidth: 1)
                                    )
                            )
                        }
                    }

                    CommandLogCard()
                }
                .padding(16)
            }
            .background(Color(red: 0.03, green: 0.03, blue: 0.045).ignoresSafeArea())
            .navigationTitle("Faults")
            .navigationBarTitleDisplayMode(.inline)
        }
    }

    private func dtcSystemHint(_ code: String) -> String {
        switch code.prefix(1) {
        case "P": return "Powertrain — engine / fueling / ignition"
        case "C": return "Chassis — ABS, wheels, suspension"
        case "B": return "Body — comfort / dash systems"
        case "U": return "Network — module communication"
        default: return "Unknown"
        }
    }
}

struct CommandLogCard: View {
    @EnvironmentObject var engine: OBDEngine

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("ADAPTER LOG")
                .font(.caption.weight(.bold))
                .foregroundStyle(ktmOrange)
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(Array(engine.logLines.suffix(40).enumerated()), id: \.offset) { _, line in
                        Text(line)
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
            .frame(height: 180)
        }
        .padding(14)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(Color(red: 0.05, green: 0.05, blue: 0.07))
                .overlay(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .stroke(Color.white.opacity(0.05), lineWidth: 1)
                )
        )
    }
}

// MARK: - Tab 4: Connect

struct ConnectView: View {
    @EnvironmentObject var engine: OBDEngine
    @State private var autoScanDone = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    connectionHeader

                    if engine.bleDenied {
                        KTMCard {
                            VStack(spacing: 8) {
                                Image(systemName: "lock.badge.clock").font(.title).foregroundStyle(.orange)
                                Text("Bluetooth permission needed").font(.headline)
                                Text("Allow Bluetooth access for DukePulse in iOS Settings → Privacy → Bluetooth.")
                                    .font(.caption).foregroundStyle(.secondary)
                                    .multilineTextAlignment(.center)
                            }
                            .frame(maxWidth: .infinity)
                        }
                    }

                    if engine.connectionState == .connected || engine.connectionState == .initializing || engine.connectionState != .disconnected {
                        disconnectCard
                    } else {
                        deviceList
                        scanHelpCard
                    }
                }
                .padding(16)
            }
            .background(Color(red: 0.03, green: 0.03, blue: 0.045).ignoresSafeArea())
            .navigationTitle("Connect")
            .navigationBarTitleDisplayMode(.inline)
            .onAppear {
                engine.startBluetooth()
                if !autoScanDone {
                    autoScanDone = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak engine] in
                        guard let engine = engine, !engine.isScanning else { return }
                        engine.startScan()
                    }
                }
            }
            .onDisappear { engine.stopScan() }
        }
    }

    private var connectionHeader: some View {
        KTMCard {
            VStack(spacing: 10) {
                Image(systemName: engine.connectionState == .connected ? "dot.radiowaves.left.and.right" : "antenna.radiowaves.left.and.right.slash")
                    .font(.system(size: 40))
                    .foregroundStyle(engine.connectionState == .connected ? Color.green : .gray)
                Text(engine.connectionState == .connected ? "Connected to \(engine.adapterInfo.isEmpty ? "ELM327 reader" : engine.adapterInfo)" : "Duke 125 diagnostic link")
                    .font(.headline)
                ConnectionBadge()
            }
            .frame(maxWidth: .infinity)
        }
    }

    private var disconnectCard: some View {
        KTMCard {
            Button(role: .destructive) {
                engine.disconnect()
            } label: {
                Label("Disconnect reader", systemImage: "xmark.circle")
                    .font(.subheadline.weight(.bold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
            }
            .buttonStyle(.bordered)
        }
    }

    private var deviceList: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(engine.isScanning ? "SCANNING…" : "NEARBY READERS")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(ktmOrange)
                Spacer()
                Button {
                    if engine.isScanning { engine.stopScan() } else { engine.startScan() }
                } label: {
                    Text(engine.isScanning ? "Stop" : "Scan")
                        .font(.caption.weight(.bold))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 5)
                        .background(Capsule().fill(engine.isScanning ? Color.gray.opacity(0.3) : ktmOrange))
                        .foregroundStyle(engine.isScanning ? Color.white : Color.black)
                }
                if engine.isScanning {
                    ProgressView().controlSize(.small)
                }
            }

            if engine.discovered.isEmpty {
                KTMCard {
                    VStack(spacing: 8) {
                        ProgressView().tint(ktmOrange)
                        Text("Looking for ELM327 / Vgate / OBDII readers…")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                }
            } else {
                ForEach(engine.discovered) { device in
                    Button {
                        engine.connect(device)
                    } label: {
                        HStack {
                            Image(systemName: device.likelyOBD ? "car.obd" : "flipphone")
                                .font(.title3)
                                .foregroundStyle(device.likelyOBD ? ktmOrange : .gray)
                                .frame(width: 34)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(device.name)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.white)
                                if device.likelyOBD {
                                    Text("OBD2 reader detected")
                                        .font(.caption2.weight(.semibold))
                                        .foregroundStyle(ktmOrange)
                                }
                            }
                            Spacer()
                            Text("\(max(0, device.rssi)) dBm")
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.secondary)
                            Image(systemName: "chevron.right")
                                .font(.caption)
                                .foregroundStyle(.gray)
                        }
                        .padding(14)
                        .background(
                            RoundedRectangle(cornerRadius: 16, style: .continuous)
                                .fill(Color(red: 0.07, green: 0.07, blue: 0.095))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                                        .stroke(device.likelyOBD ? ktmOrange.opacity(0.4) : Color.white.opacity(0.06), lineWidth: 1)
                                )
                        )
                    }
                }
            }
        }
    }

    private var scanHelpCard: some View {
        KTMCard {
            VStack(alignment: .leading, spacing: 8) {
                Text("HOW TO CONNECT")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(ktmOrange)
                VStack(alignment: .leading, spacing: 6) {
                    howToStep("1", "Plug the ELM327 reader into the 4-pin diagnostic connector under the Duke 125 seat / side panel.")
                    howToStep("2", "Turn the ignition ON (engine can be off) — the reader's LED should light up.")
                    howToStep("3", "Keep the reader within ~2 m for pairing, then tap it in the list above.")
                    howToStep("4", "DukePulse auto-detects the CAN protocol and starts live polling.")
                }
            }
        }
    }

    private func howToStep(_ n: String, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Text(n)
                .font(.caption2.weight(.heavy))
                .foregroundStyle(.black)
                .frame(width: 18, height: 18)
                .background(Circle().fill(ktmOrange))
            Text(text)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

// MARK: - Garage: Trip Logging, Fuel & Service (GPS + OBD)

struct TrackPoint: Codable {
    let lat: Double
    let lon: Double
    let t: Date
}

struct Trip: Codable, Identifiable {
    let id: UUID
    let date: Date
    var distanceMeters: Double
    var durationSeconds: Double
    var maxSpeedKmh: Double
    var avgSpeedKmh: Double
    var maxRPM: Double
    var engineSeconds: Int
    var track: [TrackPoint]
}

struct FuelEntry: Codable, Identifiable {
    let id: UUID
    let date: Date
    var litres: Double
    var totalCost: Double
    var odometerKm: Double
}

struct ServiceItem: Codable, Identifiable {
    let id: UUID
    var name: String
    var intervalKm: Double
    var lastDoneOdoKm: Double
    var note: String
}

final class GarageStore: ObservableObject {
    static let shared = GarageStore()

    @Published var trips: [Trip] = []
    @Published var fuelEntries: [FuelEntry] = []
    @Published var serviceItems: [ServiceItem] = []

    private let docs: URL

    init() {
        docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
        trips = load("trips.json", [Trip].self) ?? []
        fuelEntries = (load("fuel.json", [FuelEntry].self) ?? []).sorted { $0.odometerKm > $1.odometerKm }
        if let saved = load("service.json", [ServiceItem].self), !saved.isEmpty {
            serviceItems = saved
        } else {
            serviceItems = Self.defaultItems()
        }
    }

    static func defaultItems() -> [ServiceItem] {
        [
            ServiceItem(id: UUID(), name: "Oil & filter change", intervalKm: 7500, lastDoneOdoKm: 0, note: "Editable — set to your KTM service schedule"),
            ServiceItem(id: UUID(), name: "Chain clean & lube", intervalKm: 1000, lastDoneOdoKm: 0, note: "Every ~1,000 km or after rain"),
            ServiceItem(id: UUID(), name: "Valve clearance check", intervalKm: 20000, lastDoneOdoKm: 0, note: "Per workshop manual interval")
        ]
    }

    private func load<T: Decodable>(_ name: String, _ type: T.Type) -> T? {
        guard let data = try? Data(contentsOf: docs.appendingPathComponent(name)) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    private func persist<T: Encodable>(_ value: T, _ name: String) {
        if let data = try? JSONEncoder().encode(value) {
            try? data.write(to: docs.appendingPathComponent(name), options: .atomic)
        }
    }

    func saveTrips() { persist(trips, "trips.json") }
    func saveFuel() { persist(fuelEntries, "fuel.json") }
    func saveService() { persist(serviceItems, "service.json") }

    func addTrip(_ trip: Trip) {
        trips.insert(trip, at: 0)
        saveTrips()
    }

    func deleteTrip(_ trip: Trip) {
        trips.removeAll { $0.id == trip.id }
        saveTrips()
    }

    func addFuelEntry(litres: Double, totalCost: Double, odometerKm: Double) {
        fuelEntries.insert(FuelEntry(id: UUID(), date: Date(), litres: litres, totalCost: totalCost, odometerKm: odometerKm), at: 0)
        fuelEntries.sort { $0.odometerKm > $1.odometerKm }
        saveFuel()
    }

    // App odometer = user-entered base + all logged GPS distance (finished + in-progress)
    func currentOdoKm(baseOdoKm: Double, inProgressMeters: Double) -> Double {
        let logged = trips.reduce(0.0) { $0 + $1.distanceMeters }
        return baseOdoKm + (logged + inProgressMeters) / 1000.0
    }

    var totalLoggedKm: Double {
        trips.reduce(0.0) { $0 + $1.distanceMeters } / 1000.0
    }
}

final class TripRecorder: NSObject, ObservableObject, CLLocationManagerDelegate {
    @Published var isLogging = false
    @Published var currentDistanceM: Double = 0
    @Published var currentDurationSec: Double = 0
    @Published var currentMaxSpeedKmh: Double = 0
    @Published var currentPoints: Int = 0
    @Published var currentEngineSeconds: Int = 0
    @Published var locationDenied = false

    private let manager = CLLocationManager()
    private var startDate: Date?
    private var lastLocation: CLLocation?
    private var track: [TrackPoint] = []
    private var speedSamples: [Double] = []
    private var maxRPM: Double = 0
    private var tickTimer: Timer?

    override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyBest
        manager.distanceFilter = 10
        manager.pausesLocationUpdatesAutomatically = true
        manager.activityType = .automotiveNavigation
    }

    func start() {
        let status = manager.authorizationStatus
        if status == .denied || status == .restricted {
            locationDenied = true
            return
        }
        locationDenied = false
        if status == .notDetermined {
            manager.requestWhenInUseAuthorization()
        }
        startDate = Date()
        track = []
        speedSamples = []
        lastLocation = nil
        currentDistanceM = 0
        currentDurationSec = 0
        currentMaxSpeedKmh = 0
        currentPoints = 0
        currentEngineSeconds = 0
        maxRPM = 0
        isLogging = true
        manager.startUpdatingLocation()
        tickTimer = Timer.scheduledTimer(withTimeInterval: 5.0, repeats: true) { [weak self] _ in
            self?.tick()
        }
    }

    func stop() {
        manager.stopUpdatingLocation()
        tickTimer?.invalidate()
        tickTimer = nil
        isLogging = false
        guard let start = startDate, currentDistanceM > 30 else {
            startDate = nil
            return
        }
        let duration = Date().timeIntervalSince(start)
        let avg = speedSamples.isEmpty ? 0.0 : speedSamples.reduce(0, +) / Double(speedSamples.count)
        let trip = Trip(
            id: UUID(),
            date: start,
            distanceMeters: currentDistanceM,
            durationSeconds: duration,
            maxSpeedKmh: currentMaxSpeedKmh,
            avgSpeedKmh: avg,
            maxRPM: maxRPM,
            engineSeconds: currentEngineSeconds,
            track: track
        )
        GarageStore.shared.addTrip(trip)
        startDate = nil
    }

    private func tick() {
        guard isLogging, let start = startDate else { return }
        currentDurationSec = Date().timeIntervalSince(start)
        // Pull live OBD values into the trip record
        let engine = OBDEngine.shared
        if let rpm = engine.rpm {
            maxRPM = max(maxRPM, rpm)
            if rpm > 250 { currentEngineSeconds += 5 }  // engine actually running
        }
        if let kmh = engine.speed {
            speedSamples.append(kmh)
        }
        if let last = lastLocation, track.last.map({ Date().timeIntervalSince($0.t) }) ?? 999 >= 5 {
            track.append(TrackPoint(lat: last.coordinate.latitude, lon: last.coordinate.longitude, t: Date()))
            currentPoints = track.count
        }
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard isLogging else { return }
        for loc in locations {
            guard loc.horizontalAccuracy >= 0 && loc.horizontalAccuracy < 30 else { continue }
            if let prev = lastLocation {
                let d = prev.distance(from: loc)
                if d > 3 && d < 400 {  // reject GPS jitter and teleports
                    currentDistanceM += d
                }
            }
            let kmh = max(0, loc.speed * 3.6)
            currentMaxSpeedKmh = max(currentMaxSpeedKmh, kmh)
            lastLocation = loc
        }
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let status = manager.authorizationStatus
        locationDenied = (status == .denied || status == .restricted)
        if status == .authorizedWhenInUse || status == .authorizedAlways, isLogging {
            manager.startUpdatingLocation()
        }
    }
}

// MARK: - Garage Tab

struct GarageView: View {
    @StateObject private var store = GarageStore.shared
    @StateObject private var recorder = TripRecorder()
    @AppStorage("dukepulse.baseOdo") private var baseOdo: Double = 0
    @State private var showFuelSheet = false
    @State private var showOdoSheet = false

    var currentOdo: Double { store.currentOdoKm(baseOdoKm: baseOdo, inProgressMeters: recorder.isLogging ? recorder.currentDistanceM : 0) }

    var body: some View {
        NavigationStack {
            List {
                recorderSection
                tripsSection
                fuelSection
                serviceSection
                odoSection
            }
            .scrollContentBackground(.hidden)
            .background(Color(red: 0.03, green: 0.03, blue: 0.045))
            .navigationTitle("Garage")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button {
                        showFuelSheet = true
                    } label: {
                        Image(systemName: "drop.circle")
                    }
                }
            }
            .sheet(isPresented: $showFuelSheet) {
                FuelEntrySheet(defaultOdo: currentOdo)
            }
            .sheet(isPresented: $showOdoSheet) {
                OdometerSheet(baseOdo: baseOdo)
                    .environmentObject(store)
            }
        }
        .environmentObject(store)
        .environmentObject(recorder)
    }

    private var recorderSection: some View {
        Section {
            VStack(spacing: 12) {
                HStack {
                    Image(systemName: recorder.isLogging ? "record.circle" : "location.circle")
                        .font(.title2)
                        .foregroundStyle(recorder.isLogging ? Color.red : ktmOrange)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(recorder.isLogging ? "Recording ride…" : "Ride logger")
                            .font(.subheadline.weight(.bold))
                        if recorder.isLogging {
                            Text(String(format: "%.1f km • %d:%02d • %d pts", recorder.currentDistanceM / 1000, Int(recorder.currentDurationSec) / 60, Int(recorder.currentDurationSec) % 60, recorder.currentPoints))
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                        } else {
                            Text("GPS track + live OBD (speed, RPM, engine hours)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    Button {
                        recorder.isLogging ? recorder.stop() : recorder.start()
                    } label: {
                        Text(recorder.isLogging ? "Stop" : "Start")
                            .font(.subheadline.weight(.bold))
                            .padding(.horizontal, 16)
                            .padding(.vertical, 8)
                            .background(Capsule().fill(recorder.isLogging ? Color.red : ktmOrange))
                            .foregroundStyle(.white)
                    }
                }
                if recorder.locationDenied {
                    Text("Location access denied — enable it in iOS Settings to log rides.")
                        .font(.caption2)
                        .foregroundStyle(.orange)
                }
            }
        }
    }

    private var tripsSection: some View {
        Section("Trips (\(store.trips.count)) — \(String(format: "%.0f", store.totalLoggedKm)) km logged") {
            if store.trips.isEmpty {
                Text("No trips yet. Hit Start before you ride — distance, top speed, engine hours and your GPS track get saved automatically when you stop.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            ForEach(store.trips) { trip in
                NavigationLink(destination: TripDetailView(trip: trip)) {
                    HStack {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(trip.date, format: .dateTime.day().month().hour().minute())
                                .font(.subheadline.weight(.semibold))
                            Text(String(format: "%.1f km • %d:%02d • avg %.0f km/h", trip.distanceMeters / 1000, Int(trip.durationSeconds) / 3600, (Int(trip.durationSeconds) / 60) % 60, trip.avgSpeedKmh))
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Image(systemName: "map")
                            .foregroundStyle(ktmOrange)
                    }
                }
            }
            .onDelete { indexSet in
                indexSet.forEach { idx in
                    if idx < store.trips.count { store.deleteTrip(store.trips[idx]) }
                }
            }
        }
    }

    private var fuelSection: some View {
        Section {
            ForEach(store.fuelEntries) { entry in
                fuelRow(entry)
            }
            if store.fuelEntries.count >= 2 {
                HStack {
                    Text("Average")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text(String(format: "%.2f L/100km • %.0f mpg (UK)", averageLitresPer100km, averageLitresPer100km > 0 ? 282.481 / averageLitresPer100km : 0))
                        .font(.caption.weight(.bold).monospacedDigit())
                        .foregroundStyle(ktmOrange)
                }
            }
        } header: {
            Text("Fuel log")
        } footer: {
            Text("Consumption is computed from GPS-measured distance between fill-ups, so accuracy improves as the log grows.")
        }
    }

    private func fuelRow(_ entry: FuelEntry) -> some View {
        let consumption = consumptionFor(entry)
        return VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(entry.date, format: .dateTime.day().month().year())
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Text(String(format: "%.2f L", entry.litres))
                    .font(.subheadline.monospacedDigit())
            }
            HStack {
                Text(String(format: "odo %.0f km", entry.odometerKm))
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
                if let consumption = consumption {
                    Spacer()
                    Text(String(format: "%.2f L/100km • %.0f mpg (UK)", consumption, 282.481 / consumption))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(ktmOrange)
                }
            }
        }
    }

    private func consumptionFor(_ entry: FuelEntry) -> Double? {
        guard let idx = store.fuelEntries.firstIndex(where: { $0.id == entry.id }),
              idx + 1 < store.fuelEntries.count else { return nil }
        let seg = entry.odometerKm - store.fuelEntries[idx + 1].odometerKm
        guard seg > 20 && entry.litres > 0 else { return nil }  // ignore tiny/overlapping segments
        return entry.litres / seg * 100.0
    }

    private var averageLitresPer100km: Double {
        let vals = store.fuelEntries.compactMap { consumptionFor($0) }
        guard !vals.isEmpty else { return 0 }
        return vals.reduce(0, +) / Double(vals.count)
    }

    private var serviceSection: some View {
        Section("Service reminders (engine-km based)") {
            ForEach($store.serviceItems) { $item in
                ServiceProgressRow(item: $item, currentOdoKm: currentOdo)
            }
            Text("Distances come from logged GPS trips plus your odometer baseline — edit the intervals to match your KTM workshop manual.")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
    }

    private var odoSection: some View {
        Section("Odometer") {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text(String(format: "%.0f km", currentOdo))
                        .font(.title3.weight(.heavy).monospacedDigit())
                        .foregroundStyle(.white)
                    Text(String(format: "baseline %.0f km + %.0f km logged", baseOdo, store.totalLoggedKm))
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Set baseline") {
                    showOdoSheet = true
                }
                .font(.caption.weight(.bold))
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(Capsule().fill(ktmOrange))
                .foregroundStyle(.black)
            }
        }
    }
}

struct ServiceProgressRow: View {
    @Binding var item: ServiceItem
    let currentOdoKm: Double

    private var sinceKm: Double { max(0, currentOdoKm - item.lastDoneOdoKm) }
    private var fraction: Double { item.intervalKm > 0 ? min(1, sinceKm / item.intervalKm) : 0 }
    private var dueKm: Double { item.intervalKm - sinceKm }
    private var isDue: Bool { dueKm <= 0 }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(item.name)
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Text(isDue ? "DUE" : String(format: "%.0f km left", dueKm))
                    .font(.caption.weight(.bold).monospacedDigit())
                    .foregroundStyle(isDue ? Color.red : (fraction > 0.85 ? Color.orange : Color.green))
            }
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.white.opacity(0.08))
                    Capsule()
                        .fill(isDue ? Color.red : ktmOrange)
                        .frame(width: max(4, geo.size.width * CGFloat(fraction)))
                }
            }
            .frame(height: 6)
            HStack {
                Text(item.note)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Mark done") {
                    item.lastDoneOdoKm = currentOdoKm
                    GarageStore.shared.saveService()
                }
                .font(.caption2.weight(.bold))
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background(Capsule().fill(Color.white.opacity(0.1)))
                .foregroundStyle(ktmOrange)
            }
        }
        .padding(.vertical, 4)
    }
}

struct TripDetailView: View {
    let trip: Trip

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                TrackMapView(points: trip.track)
                    .frame(height: 280)
                    .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))

                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 12) {
                    GarageStat(title: "Distance", value: String(format: "%.1f km", trip.distanceMeters / 1000))
                    GarageStat(title: "Duration", value: String(format: "%d:%02d", Int(trip.durationSeconds) / 3600, (Int(trip.durationSeconds) / 60) % 60))
                    GarageStat(title: "Max speed", value: String(format: "%.0f km/h", trip.maxSpeedKmh))
                    GarageStat(title: "Avg speed", value: String(format: "%.0f km/h", trip.avgSpeedKmh))
                    GarageStat(title: "Max RPM", value: String(format: "%.0f", trip.maxRPM))
                    GarageStat(title: "Engine on", value: String(format: "%d min", trip.engineSeconds / 60))
                }
            }
            .padding(16)
        }
        .background(Color(red: 0.03, green: 0.03, blue: 0.045).ignoresSafeArea())
        .navigationTitle(trip.date.formatted(date: .abbreviated, time: .shortened))
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct GarageStat: View {
    let title: String
    let value: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.secondary)
            Text(value)
                .font(.headline.monospacedDigit())
                .foregroundStyle(.white)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(Color(red: 0.07, green: 0.07, blue: 0.095))
        )
    }
}

struct TrackMapView: UIViewRepresentable {
    let points: [TrackPoint]

    func makeUIView(context: Context) -> MKMapView {
        let map = MKMapView()
        map.isScrollEnabled = false
        map.isZoomEnabled = false
        map.isRotateEnabled = false
        map.delegate = context.coordinator
        return map
    }

    func updateUIView(_ map: MKMapView, context: Context) {
        guard context.coordinator.renderedCount != points.count else { return }
        context.coordinator.renderedCount = points.count
        map.removeOverlays(map.overlays)
        guard points.count >= 2 else { return }
        let coords = points.map { CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lon) }
        let polyline = MKPolyline(coordinates: coords, count: coords.count)
        map.addOverlay(polyline)
        map.setVisibleMapRect(polyline.boundingMapRect, edgePadding: UIEdgeInsets(top: 30, left: 30, bottom: 30, right: 30), animated: false)
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    final class Coordinator: NSObject, MKMapViewDelegate {
        var renderedCount = -1

        func mapView(_ mapView: MKMapView, rendererFor overlay: MKOverlay) -> MKOverlayRenderer {
            if let line = overlay as? MKPolyline {
                let r = MKPolylineRenderer(polyline: line)
                r.strokeColor = UIColor(red: 1.0, green: 0.42, blue: 0.04, alpha: 0.9)
                r.lineWidth = 4
                return r
            }
            return MKOverlayRenderer(overlay: overlay)
        }
    }
}

struct FuelEntrySheet: View {
    @Environment(\.dismiss) private var dismiss
    let defaultOdo: Double
    @State private var litresText = ""
    @State private var costText = ""
    @State private var odoText = ""

    var body: some View {
        NavigationStack {
            Form {
                Section("Fill-up") {
                    TextField("Litres (e.g. 11.5)", text: $litresText)
                        .keyboardType(.decimalPad)
                    TextField("Total cost £ (e.g. 18.20)", text: $costText)
                        .keyboardType(.decimalPad)
                    TextField("Odometer km", text: $odoText)
                        .keyboardType(.numberPad)
                }
                Section {
                    Text(String(format: "Suggested odometer: %.0f km (baseline + logged GPS distance). Adjust to match the dash.", defaultOdo))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Add fill-up")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        let litres = Double(litresText.replacingOccurrences(of: ",", with: ".")) ?? 0
                        let cost = Double(costText.replacingOccurrences(of: ",", with: ".")) ?? 0
                        let odo = Double(odoText) ?? defaultOdo
                        if litres > 0 {
                            GarageStore.shared.addFuelEntry(litres: litres, totalCost: cost, odometerKm: odo)
                            dismiss()
                        }
                    }
                    .disabled((Double(litresText.replacingOccurrences(of: ",", with: ".")) ?? 0) <= 0)
                }
            }
            .onAppear { if odoText.isEmpty { odoText = String(format: "%.0f", defaultOdo) } }
        }
        .preferredColorScheme(.dark)
    }
}

struct OdometerSheet: View {
    @Environment(\.dismiss) private var dismiss
    @AppStorage("dukepulse.baseOdo") var baseOdo: Double = 0
    @State private var text = ""

    var body: some View {
        NavigationStack {
            Form {
                Section("Odometer baseline") {
                    TextField("Current odometer km (from the dash)", text: $text)
                        .keyboardType(.numberPad)
                    Text("Set this to the bike's current odometer reading once. DukePulse then adds every GPS-logged trip distance on top.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Set odometer")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        if let v = Double(text) { baseOdo = v }
                        dismiss()
                    }
                    .disabled(Double(text) == nil)
                }
            }
            .onAppear { text = String(format: "%.0f", baseOdo) }
        }
        .preferredColorScheme(.dark)
    }
}
