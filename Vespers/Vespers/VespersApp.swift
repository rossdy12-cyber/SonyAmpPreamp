import SwiftUI
import EventKit
import UIKit

@main
struct VespersApp: App {
    @StateObject private var calendar = VespersCalendarStore()

    var body: some Scene {
        WindowGroup {
            VespersRootView()
                .environmentObject(calendar)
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
    @Environment(\.scenePhase) private var scenePhase
    @State private var displayedMonth = Calendar.current.startOfDay(for: Date())
    @State private var selectedDate = Calendar.current.startOfDay(for: Date())
    @State private var showingNewEvent = false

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

    #if VESPERS_WINDOW_DEBUG
    private var windowDebugText: String {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        guard let scene = scenes.first else { return "No UIWindowScene" }
        let screen = scene.screen.bounds
        let windows = scene.windows.enumerated().map { index, window in
            let frame = window.frame
            let bounds = window.bounds
            let transform = window.transform
            let rootFrame = window.rootViewController?.view.frame ?? .zero
            let safe = window.safeAreaInsets
            return String(format: "W%d frame %.0f,%.0f %.0fx%.0f bounds %.0fx%.0f xform %.2f/%.2f root %.0fx%.0f safe %.0f/%.0f key %@", index, frame.minX, frame.minY, frame.width, frame.height, bounds.width, bounds.height, transform.a, transform.d, rootFrame.width, rootFrame.height, safe.top, safe.bottom, window.isKeyWindow.description)
        }
        return ( [String(format: "SCREEN %.0fx%.0f", screen.width, screen.height)] + windows ).joined(separator: "\\n")
    }
    #endif

    var body: some View {
        NavigationStack {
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
            .navigationTitle("Calendar")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { showingNewEvent = true } label: {
                        Image(systemName: "plus")
                    }
                    .accessibilityLabel("Add event")
                }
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
            #if VESPERS_WINDOW_DEBUG
            .overlay(alignment: .topLeading) {
                Text(windowDebugText)
                    .font(.system(size: 9, weight: .bold, design: .monospaced))
                    .foregroundStyle(.black)
                    .padding(5)
                    .background(Color.yellow.opacity(0.88))
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .padding(.top, 60)
                    .allowsHitTesting(false)
            }
            #endif
        }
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
                    .foregroundStyle(isSelected ? Color.white : Color.primary)
                    .frame(width: 34, height: 34)
                    .background {
                        if isSelected { Circle().fill(Color.accentColor) }
                    }
                Circle()
                    .fill(hasEvents ? Color.accentColor : Color.clear)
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
                        .foregroundStyle(.secondary)
                        .frame(minWidth: 62, alignment: .leading)
                    VStack(alignment: .leading, spacing: 3) {
                        Text((event.title?.isEmpty == false ? event.title : nil) ?? "Untitled event")
                            .font(.body)
                        Text(event.calendar.title)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 4)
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
