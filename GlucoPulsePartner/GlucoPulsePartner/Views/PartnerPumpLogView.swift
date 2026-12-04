import SwiftUI

enum PumpLogFilter: String, CaseIterable, Identifiable {
    case all = "All"
    case boluses = "Boluses"
    case basal = "Basal"
    case site = "Site"
    var id: String { rawValue }
}

struct PartnerPumpLogView: View {
    @EnvironmentObject private var store: PartnerStore
    @State private var selectedFilter: PumpLogFilter = .all

    private var filteredEvents: [PartnerPumpEvent] {
        switch selectedFilter {
        case .all:
            return store.pumpEvents
        case .boluses:
            return store.pumpEvents.filter {
                $0.kind == .mealBolus || $0.kind == .autoCorrection || $0.kind == .manualCorrection || ($0.insulinUnits ?? 0) > 0
            }
        case .basal:
            return store.pumpEvents.filter {
                $0.kind == .basalModulation || $0.kind == .basalSuspend || $0.basalRate != nil
            }
        case .site:
            return store.pumpEvents.filter {
                $0.kind == .siteChange
            }
        }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    cloudBridgeBanner
                    tandemSummaryStrip
                    filterSection
                    eventsListSection
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
            }
            .background(PartnerTheme.background)
            .navigationTitle("Ross's t:slim X2 Log")
            .navigationBarTitleDisplayMode(.inline)
            .refreshable {
                await store.refreshAll()
            }
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button {
                        Task { await store.refreshAll() }
                    } label: {
                        if store.isSyncing {
                            ProgressView().tint(PartnerTheme.tandemCyan)
                        } else {
                            Image(systemName: "arrow.clockwise")
                        }
                    }
                }
            }
        }
    }

    private var cloudBridgeBanner: some View {
        HStack(spacing: 10) {
            Image(systemName: "icloud.and.arrow.down.fill")
                .font(.system(size: 16, weight: .bold))
                .foregroundStyle(PartnerTheme.controlIQPurple)
            VStack(alignment: .leading, spacing: 2) {
                Text(store.pumpStatus.pumpSerialNumber)
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(PartnerTheme.textPrimary)
                Text(
                    store.pumpStatus.bleLogCount > 0
                        ? "\(store.pumpStatus.bleLogCount.formatted()) wireless BLE pump logs synced via GlucoPulse Cloud"
                        : "Live wireless BLE pump history · Read-only follower feed"
                )
                .font(.system(size: 11))
                .foregroundStyle(PartnerTheme.textSecondary)
            }
            Spacer()
        }
        .padding(14)
        .background(PartnerTheme.card, in: RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(PartnerTheme.border, lineWidth: 1))
    }

    private var tandemSummaryStrip: some View {
        HStack(spacing: 10) {
            statPill(title: "24h Total Insulin", value: store.totalDailyInsulin, color: PartnerTheme.tandemCyan)
            statPill(title: "Active IOB", value: String(format: "%.2f U", store.pumpStatus.iobUnits), color: PartnerTheme.controlIQPurple)
            statPill(title: "Cartridge Left", value: "\(Int(store.pumpStatus.reservoirUnits)) U", color: PartnerTheme.inRangeGreen)
        }
    }

    private func statPill(title: String, value: String, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(value)
                .font(.system(size: 17, weight: .heavy, design: .serif))
                .foregroundStyle(color)
            Text(title)
                .font(.system(size: 11))
                .foregroundStyle(PartnerTheme.textSecondary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(PartnerTheme.card, in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(PartnerTheme.border, lineWidth: 1))
    }

    private var filterSection: some View {
        Picker("Filter Events", selection: $selectedFilter) {
            ForEach(PumpLogFilter.allCases) { f in
                Text(f.rawValue).tag(f)
            }
        }
        .pickerStyle(.segmented)
    }

    private var eventsListSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Tandem t:slim X2 Event History")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(PartnerTheme.textPrimary)
                Spacer()
                Text("\(filteredEvents.count) events")
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(PartnerTheme.textSecondary)
            }

            if filteredEvents.isEmpty {
                Text("No matching pump events in this filter yet — pull down to refresh from Ross's GlucoPulse Cloud.")
                    .font(.system(size: 12))
                    .foregroundStyle(PartnerTheme.textSecondary)
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(PartnerTheme.card, in: RoundedRectangle(cornerRadius: 16))
                    .overlay(RoundedRectangle(cornerRadius: 16).stroke(PartnerTheme.border, lineWidth: 1))
            }

            ForEach(filteredEvents) { ev in
                HStack(alignment: .top, spacing: 12) {
                    Image(systemName: ev.kind.symbol)
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(iconColor(for: ev.kind))
                        .frame(width: 34, height: 34)
                        .background(PartnerTheme.cardElevated, in: Circle())

                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(ev.kind.rawValue)
                                .font(.system(size: 14, weight: .bold))
                                .foregroundStyle(PartnerTheme.textPrimary)
                            Spacer()
                            Text(Self.timestampLabel(ev.timestamp))
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(PartnerTheme.textSecondary)
                        }

                        HStack(spacing: 10) {
                            if let ins = ev.insulinUnits, ins > 0 {
                                Text(String(format: "%.2f U bolus", ins))
                                    .font(.system(size: 12, weight: .bold))
                                    .foregroundStyle(PartnerTheme.tandemCyan)
                            }
                            if let c = ev.carbsGrams, c > 0 {
                                Text("\(c) g carbs")
                                    .font(.system(size: 12, weight: .bold))
                                    .foregroundStyle(PartnerTheme.highAmber)
                            }
                            if let b = ev.basalRate {
                                Text(String(format: "%.2f U/hr basal", b))
                                    .font(.system(size: 12, weight: .bold))
                                    .foregroundStyle(PartnerTheme.controlIQPurple)
                            }
                        }

                        if let note = ev.note, !note.isEmpty {
                            Text(note)
                                .font(.system(size: 12))
                                .foregroundStyle(PartnerTheme.textSecondary)
                        }
                    }
                }
                .padding(14)
                .background(PartnerTheme.card, in: RoundedRectangle(cornerRadius: 16))
                .overlay(RoundedRectangle(cornerRadius: 16).stroke(PartnerTheme.border, lineWidth: 1))
            }
        }
    }

    private func iconColor(for kind: PartnerPumpEventKind) -> Color {
        switch kind {
        case .mealBolus, .manualCorrection:
            return PartnerTheme.tandemCyan
        case .autoCorrection, .basalModulation:
            return PartnerTheme.controlIQPurple
        case .siteChange:
            return PartnerTheme.inRangeGreen
        case .basalSuspend:
            return PartnerTheme.highAmber
        }
    }

    private static func timestampLabel(_ date: Date) -> String {
        let cal = Calendar.current
        let f = DateFormatter()
        if cal.isDateInToday(date) {
            f.dateFormat = "'Today' HH:mm"
        } else if cal.isDateInYesterday(date) {
            f.dateFormat = "'Yest' HH:mm"
        } else {
            f.dateFormat = "dd MMM HH:mm"
        }
        return f.string(from: date)
    }
}
