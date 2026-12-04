import SwiftUI

struct PartnerSettingsView: View {
    @EnvironmentObject private var store: PartnerStore
    @State private var feedbackMessage: String?

    var body: some View {
        NavigationStack {
            Form {
                Section("Display Units & Target Range") {
                    Picker("Glucose Units", selection: $store.unit) {
                        ForEach(PartnerUnit.allCases) { u in
                            Text(u.rawValue).tag(u)
                        }
                    }

                    HStack {
                        Text("Urgent Low Alert")
                        Spacer()
                        Text("\(store.formatGlucose(store.urgentLowMgdL)) \(store.unit.rawValue)")
                            .foregroundStyle(PartnerTheme.urgentRed)
                            .fontWeight(.bold)
                        Stepper("", value: $store.urgentLowMgdL, in: 45...65, step: 2)
                            .labelsHidden()
                    }

                    HStack {
                        Text("Low Threshold")
                        Spacer()
                        Text("\(store.formatGlucose(store.lowMgdL)) \(store.unit.rawValue)")
                            .foregroundStyle(PartnerTheme.lowRed)
                            .fontWeight(.bold)
                        Stepper("", value: $store.lowMgdL, in: 55...100, step: 5)
                            .labelsHidden()
                    }

                    HStack {
                        Text("High Threshold")
                        Spacer()
                        Text("\(store.formatGlucose(store.highMgdL)) \(store.unit.rawValue)")
                            .foregroundStyle(PartnerTheme.highAmber)
                            .fontWeight(.bold)
                        Stepper("", value: $store.highMgdL, in: 140...270, step: 4)
                            .labelsHidden()
                    }
                }

                Section {
                    Toggle("Enable Follower Glucose Alerts", isOn: $store.alertsEnabled)
                    Toggle("High Glucose Alerts", isOn: $store.highAlertsEnabled)
                        .disabled(!store.alertsEnabled)
                    Toggle("Signal Delayed (>25m) Alerts", isOn: $store.staleAlertsEnabled)
                        .disabled(!store.alertsEnabled)

                    Button {
                        if store.isAlertSnoozed {
                            store.clearSnooze()
                            feedbackMessage = "Alerts resumed."
                        } else {
                            store.snoozeAlerts(minutes: 60)
                            feedbackMessage = "Alerts muted for 1 hour."
                        }
                    } label: {
                        Label(
                            store.isAlertSnoozed ? "Alerts Muted (Tap to Resume)" : "Snooze All Alerts for 1 Hour",
                            systemImage: store.isAlertSnoozed ? "bell.slash.fill" : "bell.badge.slash"
                        )
                        .foregroundStyle(store.isAlertSnoozed ? PartnerTheme.highAmber : PartnerTheme.tandemCyan)
                    }

                    Button {
                        store.sendTestAlert()
                        feedbackMessage = "Sent test notification — lock or swipe down to preview."
                    } label: {
                        Label("Send Test Notification", systemImage: "bell.and.waves.left.and.right.fill")
                            .foregroundStyle(PartnerTheme.inRangeGreen)
                    }
                } header: {
                    Text("Partner Notifications")
                } footer: {
                    Text("Urgent Low alerts trigger when Ross drops to or below \(store.formatGlucose(store.urgentLowMgdL)) \(store.unit.rawValue). Notifications automatically clear once Ross returns to target range.")
                }

                Section {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Home Screen & Lock Screen Widgets")
                            .font(.subheadline.weight(.bold))
                            .foregroundStyle(PartnerTheme.textPrimary)
                        Text("1. Long-press your Home Screen or Lock Screen and tap '+' (Edit → Add Widget).\n2. Search for 'GlucoPulse Partner'.\n3. Choose either 'Ross's CGM & IOB' (Small, Medium, Large, or Lock Screen Circular/Rectangular/Inline) or 'Ross's t:slim X2 Pump'.")
                            .font(.caption)
                            .foregroundStyle(PartnerTheme.textSecondary)
                    }
                    .padding(.vertical, 4)

                    Button {
                        store.syncWidgetSnapshot(reloadTimeline: true)
                        feedbackMessage = "Requested immediate Home & Lock Screen widget refresh."
                    } label: {
                        Label("Refresh Widgets Now", systemImage: "rectangle.grid.2x2.fill")
                            .foregroundStyle(PartnerTheme.tandemCyan)
                    }
                } header: {
                    Text("Widgets")
                }

                Section {
                    HStack {
                        Text("Cloud Status")
                        Spacer()
                        HStack(spacing: 6) {
                            Circle()
                                .fill(store.isConnected ? PartnerTheme.inRangeGreen : PartnerTheme.highAmber)
                                .frame(width: 8, height: 8)
                            Text(store.isConnected ? "Connected (HTTPS)" : "Reconnecting…")
                                .font(.caption.weight(.bold))
                                .foregroundStyle(store.isConnected ? PartnerTheme.inRangeGreen : PartnerTheme.highAmber)
                        }
                    }

                    TextField("GlucoPulse Cloud URL", text: $store.serverURL)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .font(.system(size: 13, design: .monospaced))

                    Button {
                        store.serverURL = "https://glucopulse.nas-server.co.uk"
                        Task {
                            await store.refreshAll()
                            feedbackMessage = store.isConnected
                                ? "Connected to Ross's GlucoPulse Cloud!"
                                : "Could not reach GlucoPulse Cloud — check Wi-Fi / Mobile Data."
                        }
                    } label: {
                        Label("Verify & Sync Cloud Feed Now", systemImage: "icloud.and.arrow.down")
                            .foregroundStyle(PartnerTheme.tandemCyan)
                    }
                } header: {
                    Text("GlucoPulse Cloud Feed (Zero-Config HTTPS)")
                } footer: {
                    Text("100% Read-Only Follower Mode: GlucoPulse Partner connects over encrypted HTTPS to Ross's TrueNAS Nightscout + Tandem BLE Bridge with no VPN or login needed, and can never alter pump settings or deliver insulin.")
                }

                if let msg = feedbackMessage {
                    Section("Status") {
                        Text(msg)
                            .font(.caption)
                            .foregroundStyle(PartnerTheme.tandemCyan)
                    }
                }
            }
            .navigationTitle("Alerts & Widgets")
            .navigationBarTitleDisplayMode(.inline)
        }
    }
}
