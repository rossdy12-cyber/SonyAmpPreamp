import SwiftUI
import EventKit
import UIKit

private enum VespersTheme: String {
    case crimson
    case purple

    var accent: Color {
        switch self {
        case .crimson: return Color(red: 0.96, green: 0.12, blue: 0.25)
        case .purple: return Color(red: 0.70, green: 0.43, blue: 1.0)
        }
    }

    var background: Color {
        switch self {
        case .crimson: return Color(red: 0.035, green: 0.006, blue: 0.015)
        case .purple: return Color(red: 0.018, green: 0.006, blue: 0.035)
        }
    }

    var panel: Color {
        switch self {
        case .crimson: return Color(red: 0.085, green: 0.014, blue: 0.029)
        case .purple: return Color(red: 0.070, green: 0.025, blue: 0.110)
        }
    }

    var muted: Color {
        switch self {
        case .crimson: return Color(red: 0.91, green: 0.72, blue: 0.78)
        case .purple: return Color(red: 0.83, green: 0.74, blue: 0.94)
        }
    }
}

@MainActor
private final class VespersAppearance: ObservableObject {
    @Published var isPurpleTheme: Bool {
        didSet { UserDefaults.standard.set(isPurpleTheme, forKey: "vespers.purpleTheme") }
    }
    @Published private(set) var isChangingIcon = false
    @Published private(set) var iconError: String?

    init() {
        isPurpleTheme = UserDefaults.standard.bool(forKey: "vespers.purpleTheme")
    }

    var theme: VespersTheme { isPurpleTheme ? .purple : .crimson }

    func changeAppIcon() {
        guard UIApplication.shared.supportsAlternateIcons else {
            iconError = "This installation does not support alternate app icons."
            return
        }
        let iconName = isPurpleTheme ? "PurpleIcon" : nil
        guard UIApplication.shared.alternateIconName != iconName else { return }
        isChangingIcon = true
        iconError = nil
        UIApplication.shared.setAlternateIconName(iconName) { [weak self] error in
            self?.isChangingIcon = false
            if let error {
                self?.iconError = "Could not change the app icon: \(error.localizedDescription)"
            } else {
                self?.iconError = nil
            }
        }
    }
}

@main
struct VespersApp: App {
    @StateObject private var calendar = VespersCalendarStore()
    @StateObject private var appearance = VespersAppearance()

    var body: some Scene {
        WindowGroup {
            VespersRootView()
                .environmentObject(calendar)
                .environmentObject(appearance)
                .preferredColorScheme(.dark)
                .tint(appearance.theme.accent)
                .task { await calendar.refreshAuthorizationAndEvents() }
        }
    }
}

// MARK: - Calendar access

@MainActor
final class VespersCalendarStore: ObservableObject {
    @Published private(set) var events: [EKEvent] = []
    @Published private(set) var calendars: [EKCalendar] = []
    @Published private(set) var access = EKEventStore.authorizationStatus(for: .event)
    @Published private(set) var loadError: String?

    let store = EKEventStore()
    private let calendar = Calendar.current

    var hasAccess: Bool { access == .fullAccess || access == .authorized }

    func refreshAuthorizationAndEvents() async {
        access = EKEventStore.authorizationStatus(for: .event)
        if hasAccess {
            loadEvents(around: Date())
        } else if access == .notDetermined {
            await requestAccessAndLoad()
        }
    }

    func requestAccessAndLoad() async {
        do {
            if #available(iOS 17.0, *) {
                try await store.requestFullAccessToEvents()
            } else {
                try await store.requestAccess(to: .event)
            }
            access = EKEventStore.authorizationStatus(for: .event)
            loadError = nil
            loadEvents(around: Date())
        } catch {
            access = EKEventStore.authorizationStatus(for: .event)
            loadError = "Calendar access was not granted. Enable it in Settings to see events."
        }
    }

    func loadEvents(around date: Date) {
        access = EKEventStore.authorizationStatus(for: .event)
        guard hasAccess else {
            events = []
            calendars = []
            return
        }
        let monthStart = calendar.dateInterval(of: .month, for: date)?.start ?? date
        let start = calendar.date(byAdding: .month, value: -1, to: monthStart) ?? monthStart
        let end = calendar.date(byAdding: .month, value: 3, to: monthStart) ?? monthStart
        calendars = store.calendars(for: .event)
        let predicate = store.predicateForEvents(withStart: start, end: end, calendars: calendars)
        events = store.events(matching: predicate).sorted { $0.startDate < $1.startDate }
        loadError = nil
    }

    func events(on date: Date) -> [EKEvent] {
        events.filter { calendar.isDate($0.startDate, inSameDayAs: date) }
            .sorted { $0.startDate < $1.startDate }
    }
}

// MARK: - Plain calendar

struct VespersRootView: View {
    @EnvironmentObject private var calendarStore: VespersCalendarStore
    @EnvironmentObject private var appearance: VespersAppearance
    @Environment(\.scenePhase) private var scenePhase
    @State private var displayedMonth = Calendar.current.startOfDay(for: Date())
    @State private var selectedDate = Calendar.current.startOfDay(for: Date())
    @State private var showingNewEvent = false
    @State private var showingAppearance = false

    private let calendar = Calendar.current
    private let columns = Array(repeating: GridItem(.flexible(), spacing: 0), count: 7)

    private var monthDates: [Date?] {
        guard let interval = calendar.dateInterval(of: .month, for: displayedMonth),
              let days = calendar.range(of: .day, in: .month, for: displayedMonth) else { return [] }
        let leading = (calendar.component(.weekday, from: interval.start) - calendar.firstWeekday + 7) % 7
        var dates: [Date?] = Array(repeating: nil, count: leading)
        for day in days {
            dates.append(calendar.date(byAdding: .day, value: day - 1, to: interval.start))
        }
        while dates.count % 7 != 0 { dates.append(nil) }
        return dates
    }

    private var weekdays: [String] {
        let symbols = calendar.veryShortStandaloneWeekdaySymbols
        let offset = calendar.firstWeekday - 1
        return Array(symbols.dropFirst(offset)) + Array(symbols.prefix(offset))
    }

    private var selectedEvents: [EKEvent] { calendarStore.events(on: selectedDate) }


    var body: some View {
        NavigationStack {
            ZStack {
                appearance.theme.background.ignoresSafeArea()
                VStack(spacing: 12) {
                    monthNavigation
                    weekdayHeader
                    monthGrid
                    Divider()
                    selectedDayHeader
                    eventList
                }
                .padding(.horizontal)
                .padding(.top, 8)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            }
            .navigationTitle("Calendar")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button { showingAppearance = true } label: {
                        Image(systemName: "paintpalette")
                    }
                    .accessibilityLabel("Appearance")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button { showingNewEvent = true } label: {
                        Image(systemName: "plus")
                    }
                    .accessibilityLabel("Add event")
                }
            }
            .toolbarBackground(appearance.theme.background, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .sheet(isPresented: $showingAppearance) {
                VespersAppearanceSheet()
                    .environmentObject(appearance)
            }
            .sheet(isPresented: $showingNewEvent) {
                VespersNewEventSheet(date: selectedDate, store: calendarStore.store, calendars: calendarStore.calendars) {
                    calendarStore.loadEvents(around: displayedMonth)
                }
            }
            .task(id: displayedMonth) { calendarStore.loadEvents(around: displayedMonth) }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active { calendarStore.loadEvents(around: displayedMonth) }
            }
            .onReceive(NotificationCenter.default.publisher(for: .EKEventStoreChanged)) { _ in
                calendarStore.loadEvents(around: displayedMonth)
            }
        }
        .preferredColorScheme(.dark)
        .tint(appearance.theme.accent)
    }

    private var monthNavigation: some View {
        HStack {
            Button { moveMonth(-1) } label: {
                Image(systemName: "chevron.left").frame(width: 44, height: 44)
            }
            .accessibilityLabel("Previous month")

            Spacer()
            Text(displayedMonth.formatted(.dateTime.month(.wide).year()))
                .font(.title2.weight(.semibold))
                .foregroundStyle(appearance.theme.muted)
                .lineLimit(1)
                .minimumScaleFactor(0.78)
                .accessibilityAddTraits(.isHeader)
            Spacer()

            Button("Today") {
                let today = calendar.startOfDay(for: Date())
                displayedMonth = today
                selectedDate = today
            }
            .buttonStyle(.borderless)

            Button { moveMonth(1) } label: {
                Image(systemName: "chevron.right").frame(width: 44, height: 44)
            }
            .accessibilityLabel("Next month")
        }
    }

    private var weekdayHeader: some View {
        HStack(spacing: 0) {
            ForEach(Array(weekdays.enumerated()), id: \.offset) { item in
                Text(item.element)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                    .accessibilityLabel(item.element)
            }
        }
    }

    private var monthGrid: some View {
        LazyVGrid(columns: columns, spacing: 4) {
            ForEach(Array(monthDates.enumerated()), id: \.offset) { item in
                if let date = item.element {
                    dayButton(date)
                } else {
                    Color.clear.frame(height: 48)
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Calendar month")
    }

    private func dayButton(_ date: Date) -> some View {
        let isSelected = calendar.isDate(date, inSameDayAs: selectedDate)
        let hasEvents = calendarStore.events.contains { calendar.isDate($0.startDate, inSameDayAs: date) }
        return Button {
            selectedDate = calendar.startOfDay(for: date)
        } label: {
            VStack(spacing: 3) {
                Text(date.formatted(.dateTime.day()))
                    .font(.body)
                    .foregroundStyle(isSelected ? Color.white : appearance.theme.muted)
                    .frame(width: 34, height: 34)
                    .background {
                        if isSelected { Circle().fill(appearance.theme.accent) }
                    }
                Circle()
                    .fill(hasEvents ? appearance.theme.accent : Color.clear)
                    .frame(width: 4, height: 4)
            }
            .frame(maxWidth: .infinity, minHeight: 48)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(date.formatted(date: .complete, time: .omitted) + (hasEvents ? ", has events" : ""))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private var selectedDayHeader: some View {
        HStack {
            Text(selectedDate.formatted(.dateTime.weekday(.wide).month(.wide).day()))
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
            Spacer()
            Text("\(selectedEvents.count) events")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private var eventList: some View {
        if !calendarStore.hasAccess {
            VStack(spacing: 12) {
                Text(calendarStore.loadError ?? "Allow calendar access to see your events.")
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                Button("Allow Calendar Access") {
                    Task { await calendarStore.requestAccessAndLoad() }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if selectedEvents.isEmpty {
            Text("No events")
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            List(Array(selectedEvents.enumerated()), id: \.offset) { item in
                let event = item.element
                HStack(spacing: 12) {
                    Text(event.isAllDay ? "All day" : event.startDate.formatted(date: .omitted, time: .shortened))
                        .font(.subheadline)
                        .foregroundStyle(appearance.theme.muted)
                        .frame(minWidth: 62, alignment: .leading)
                    VStack(alignment: .leading, spacing: 3) {
                        Text((event.title?.isEmpty == false ? event.title : nil) ?? "Untitled event")
                            .font(.body)
                            .foregroundStyle(appearance.theme.muted)
                        Text(event.calendar.title)
                            .font(.caption)
                            .foregroundStyle(appearance.theme.muted.opacity(0.72))
                    }
                }
                .padding(.vertical, 4)
                .listRowBackground(appearance.theme.panel)
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
        }
    }

    private func moveMonth(_ amount: Int) {
        guard let next = calendar.date(byAdding: .month, value: amount, to: displayedMonth) else { return }
        displayedMonth = next
        if let interval = calendar.dateInterval(of: .month, for: next), !interval.contains(selectedDate) {
            selectedDate = interval.start
        }
    }
}

// MARK: - Appearance

private struct VespersAppearanceSheet: View {
    @EnvironmentObject private var appearance: VespersAppearance
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section("Calendar theme") {
                    Toggle(isOn: $appearance.isPurpleTheme) {
                        VStack(alignment: .leading, spacing: 5) {
                            Text("Purple & Black")
                                .font(.body.weight(.semibold))
                                .foregroundStyle(appearance.theme.muted)
                            Text(appearance.isPurpleTheme
                                 ? "Purple is on. Turn off for Vampire Red & Black."
                                 : "Off means Vampire Red & Black.")
                                .font(.footnote)
                                .foregroundStyle(appearance.theme.muted.opacity(0.72))
                        }
                    }
                    .tint(appearance.theme.accent)
                    .accessibilityLabel("Purple and black theme")
                }

                Section("App icon") {
                    Label(
                        appearance.isPurpleTheme ? "Purple & Black icon" : "Vampire Red & Black icon",
                        systemImage: "app"
                    )
                    Button("Change App Icon") { appearance.changeAppIcon() }
                        .disabled(appearance.isChangingIcon)
                    Text("Icon changes are separate from the theme switch and may require confirmation from iOS.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    Text("Lauren can keep Purple & Black on her phone; your theme and icon preferences are stored separately on this device.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    if let iconError = appearance.iconError {
                        Text(iconError)
                            .font(.footnote)
                            .foregroundStyle(.red)
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(appearance.theme.background.ignoresSafeArea())
            .tint(appearance.theme.accent)
            .navigationTitle("Appearance")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(appearance.theme.background, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .preferredColorScheme(.dark)
    }

}

// MARK: - Create an event

private struct VespersNewEventSheet: View {
    let date: Date
    let store: EKEventStore
    let calendars: [EKCalendar]
    let onSave: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var title = ""
    @State private var startsAt: Date
    @State private var endsAt: Date
    @State private var allDay = false
    @State private var selectedCalendarID: String?
    @State private var errorMessage: String?

    init(date: Date, store: EKEventStore, calendars: [EKCalendar], onSave: @escaping () -> Void) {
        self.date = date
        self.store = store
        self.calendars = calendars
        self.onSave = onSave
        let start = Calendar.current.date(bySettingHour: 9, minute: 0, second: 0, of: date) ?? date
        _startsAt = State(initialValue: start)
        _endsAt = State(initialValue: Calendar.current.date(byAdding: .hour, value: 1, to: start) ?? start.addingTimeInterval(3600))
        _selectedCalendarID = State(initialValue: calendars.first?.calendarIdentifier)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Event") {
                    TextField("Title", text: $title)
                    Toggle("All day", isOn: $allDay)
                    if !allDay {
                        DatePicker("Starts", selection: $startsAt, displayedComponents: [.date, .hourAndMinute])
                        DatePicker("Ends", selection: $endsAt, displayedComponents: [.date, .hourAndMinute])
                    }
                }
                if !calendars.isEmpty {
                    Section("Calendar") {
                        Picker("Save to", selection: $selectedCalendarID) {
                            ForEach(calendars, id: \.calendarIdentifier) { item in
                                Text(item.title).tag(Optional(item.calendarIdentifier))
                            }
                        }
                    }
                }
                if let errorMessage {
                    Section { Text(errorMessage).foregroundStyle(.red) }
                }
            }
            .navigationTitle("New Event")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save", action: save)
                        .disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
    }

    private func save() {
        let status = EKEventStore.authorizationStatus(for: .event)
        guard status == .fullAccess || status == .authorized else {
            errorMessage = "Allow calendar access before creating an event."
            return
        }
        guard let targetCalendar = calendars.first(where: { $0.calendarIdentifier == selectedCalendarID }) ?? store.defaultCalendarForNewEvents else {
            errorMessage = "No writable calendar is available."
            return
        }

        let event = EKEvent(eventStore: store)
        event.title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        event.isAllDay = allDay
        event.startDate = allDay ? Calendar.current.startOfDay(for: date) : startsAt
        event.endDate = allDay
            ? Calendar.current.date(byAdding: .day, value: 1, to: Calendar.current.startOfDay(for: date)) ?? date.addingTimeInterval(86400)
            : max(endsAt, startsAt.addingTimeInterval(900))
        event.calendar = targetCalendar

        do {
            try store.save(event, span: .thisEvent)
            onSave()
            dismiss()
        } catch {
            errorMessage = "Could not save event: \(error.localizedDescription)"
        }
    }
}
