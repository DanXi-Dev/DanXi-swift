import FudanKit
import Foundation
import SwiftUI
import TipKit
import ViewUtils
#if !os(watchOS)
import UIKit
#endif

struct ReservationPage: View {
    var body: some View {
        AsyncContentView {
            try await SportsReservationAPI.getCampusFilter()
        } content: { filter in
            SportsVenueList(campusFilter: filter)
        }
        .navigationTitle(String(localized: "Playground Reservation", bundle: .module))
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// A network-free reservation screen for app-level visual verification.
public struct ReservationDemoPage: View {
    public init() {}

    public var body: some View {
        NavigationStack {
            SportsVenueContent(
                venue: ReservationDemoData.venue,
                detail: ReservationDemoData.detail,
                testCalendar: ReservationDemoData.calendar,
                reservationInfoVisibilityOverrides: ReservationDemoData.reservationInfoVisibility,
                initialDate: ReservationDemoData.date
            )
            .navigationTitle(ReservationDemoData.venue.name)
            .navigationBarTitleDisplayMode(.inline)
        }
    }
}

private struct SportsVenueList: View {
    let campusFilter: BookingCampusFilter
    @State private var venues: [BookingVenue] = []
    @State private var isLoading = true
    @State private var loadError: String?
    @State private var loadID = UUID()
    @State private var searchText = ""
    @State private var selectedCampus: Int?
    @State private var selectedChoices: [Int: String] = [:]

    private struct Selection: Hashable {
        let campusID: Int?
        let choices: [Int: String]
    }

    private var selection: Selection {
        Selection(campusID: selectedCampus, choices: selectedChoices)
    }

    private var filteredVenues: [BookingVenue] {
        venues.filter { searchText.isEmpty || $0.name.localizedCaseInsensitiveContains(searchText) }
    }

    var body: some View {
        List {
            Section {
                NavigationLink {
                    SportsAppointmentsPage()
                } label: {
                    Label(bookingLocalized("My Reservations"), systemImage: "calendar.badge.clock")
                }
            }

            Section {
                Picker(bookingLocalized("Campus"), selection: $selectedCampus) {
                    Text(verbatim: "全部").tag(Int?.none)
                    ForEach(campusFilter.campuses) { campus in
                        Text(verbatim: campus.name).tag(Optional(campus.id))
                    }
                }
                .keepMenuLabelInRow()
                ForEach(campusFilter.choices) { filter in
                    Picker(filter.name, selection: Binding(
                        get: { selectedChoices[filter.id] ?? "" },
                        set: { value in
                            if value.isEmpty {
                                selectedChoices.removeValue(forKey: filter.id)
                            } else {
                                selectedChoices[filter.id] = value
                            }
                        }
                    )) {
                        Text(verbatim: "全部").tag("")
                        ForEach(filter.options) { option in
                            Text(verbatim: option.name).tag(option.id)
                        }
                    }
                    .keepMenuLabelInRow()
                }
            } header: {
                Text("Filters", bundle: .module)
            }

            Section {
                if isLoading {
                    ProgressView()
                } else if let loadError {
                    Text(loadError)
                        .foregroundStyle(.secondary)
                    Button {
                        Task { await loadVenues(forceRefresh: true) }
                    } label: {
                        Text("Retry", bundle: .module)
                    }
                } else if filteredVenues.isEmpty {
                    Text("No matching sports venues", bundle: .module)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(filteredVenues) { venue in
                        NavigationLink {
                            SportsVenuePage(venue: venue)
                        } label: {
                            SportsVenueRow(venue: venue)
                        }
                    }
                }
            } header: {
                Text("Sports Venues", bundle: .module)
            }
        }
        .searchable(text: $searchText, prompt: Text("Search Venues", bundle: .module))
        .fixSearchDismissal()
        .task(id: selection) {
            await loadVenues()
        }
        .refreshable {
            await loadVenues(forceRefresh: true)
        }
    }

    @MainActor
    private func loadVenues(forceRefresh: Bool = false) async {
        let requestID = UUID()
        let requestedSelection = selection
        loadID = requestID
        isLoading = true
        loadError = nil
        do {
            let result: [BookingVenue]
            if requestedSelection.campusID != nil || !requestedSelection.choices.isEmpty {
                result = try await SportsReservationStore.shared.getVenues(
                    campusID: requestedSelection.campusID, filter: campusFilter,
                    choices: requestedSelection.choices
                )
            } else {
                result = try await SportsReservationStore.shared.getVenues(forceRefresh: forceRefresh)
            }
            try Task.checkCancellation()
            guard loadID == requestID, selection == requestedSelection else { return }
            venues = result
            isLoading = false
        } catch {
            guard loadID == requestID, selection == requestedSelection, !Task.isCancelled else { return }
            loadError = error.localizedDescription
            isLoading = false
        }
    }
}

private struct SportsVenueRow: View {
    let venue: BookingVenue

    var body: some View {
        HStack(spacing: 12) {
            #if !os(watchOS)
            CachedVenueImage(venue: venue)
            .frame(width: 96, height: 64)
            .clipShape(RoundedRectangle(cornerRadius: 8))
            #endif

            VStack(alignment: .leading, spacing: 5) {
                Text(venue.name)
                    .font(.body.weight(.medium))
                    .foregroundStyle(.primary)
                if venue.introduction?.isEnabled == true,
                   let introduction = venue.introduction,
                   !introduction.plainText.isEmpty {
                    Text(introduction.plainText)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }
        }
        .padding(.vertical, 3)
    }
}

private struct SportsVenuePage: View {
    let venue: BookingVenue

    var body: some View {
        AsyncContentView {
            try await SportsReservationStore.shared.getVenueDetail(id: venue.id)
        } content: { detail in
            SportsVenueContent(venue: venue, detail: detail)
        }
        .navigationTitle(venue.name)
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct SportsVenueContent: View {
    let venue: BookingVenue
    let detail: BookingVenueDetail
    let testCalendar: BookingCalendar?
    let reservationInfoVisibilityOverrides: [Int: Bool]
    @State private var date: Date
    @State private var presentedSheet: VenueSheet?
    @State private var reservationSucceeded = false
    @State private var calendarVersion = UUID()

    init(
        venue: BookingVenue,
        detail: BookingVenueDetail,
        testCalendar: BookingCalendar? = nil,
        reservationInfoVisibilityOverrides: [Int: Bool] = [:],
        initialDate: Date = .now
    ) {
        self.venue = venue
        self.detail = detail
        self.testCalendar = testCalendar
        self.reservationInfoVisibilityOverrides = reservationInfoVisibilityOverrides
        _date = State(initialValue: initialDate)
    }

    var body: some View {
        List {
            #if !os(watchOS)
            Section {
                CachedVenueImage(venue: venue)
                    .frame(maxWidth: .infinity)
                    .frame(height: 190)
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
            }
            #endif

            if introduction != nil || bookingDescription != nil {
                Section {
                    if let introduction {
                        Text(introduction.plainText)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    if let bookingDescription {
                        Button {
                            presentedSheet = .rules(bookingDescription)
                        } label: {
                            Label(bookingLocalized("View Reservation Rules"), systemImage: "info.circle")
                        }
                        .foregroundStyle(.primary)
                    }
                } header: {
                    if introduction != nil {
                        Label(bookingLocalized("Venue Introduction"), systemImage: "building.2")
                    }
                }
            }

            Section(bookingLocalized("Reservation Date")) {
                if detail.usable {
                    DatePicker(bookingLocalized("Date"), selection: $date, in: allowedDates, displayedComponents: .date)
                } else {
                    Label {
                        Text(detail.limitInfo.isEmpty ? bookingLocalized("This venue is currently unavailable") : detail.limitInfo)
                    } icon: {
                        Image(systemName: "exclamationmark.circle")
                    }
                    .foregroundStyle(.secondary)
                }
            }

            if detail.usable {
                Section(bookingLocalized("Time Slots")) {
                    if let testCalendar {
                        periodRows(for: testCalendar)
                    } else {
                        AsyncContentView(style: .widget) {
                            let range = calendarRange(containing: date)
                            return try await SportsReservationStore.shared.getCalendar(
                                venueID: venue.id,
                                from: range.start,
                                through: range.end
                            )
                        } content: { calendar in
                            periodRows(for: calendar)
                        }
                        .id(bookingDateString(date) + calendarVersion.uuidString)
                    }
                }
            }
        }
        .sheet(item: $presentedSheet) { sheet in
            switch sheet {
            case let .reserve(period, calendar):
                BookingFormSheet(
                    venue: venue,
                    detail: detail,
                    calendar: calendar,
                    date: date,
                    period: period
                ) {
                    calendarVersion = UUID()
                    reservationSucceeded = true
                }
            case let .reservationInfo(period, calendar):
                ReservationInfoSheet(
                    venue: venue,
                    calendar: calendar,
                    date: date,
                    period: period
                )
            case let .rules(description):
                BookingTextSheet(
                    title: bookingLocalized("Reservation Rules"),
                    text: description.plainText
                )
            }
        }
        .alert(bookingLocalized("Reservation Successful"), isPresented: $reservationSucceeded) {
            Button(bookingLocalized("OK"), role: .cancel) {}
        } message: {
            Text("The venue is reserved. View the assigned court in My Reservations.", bundle: .module)
        }
    }

    private var allowedDates: ClosedRange<Date> {
        let calendar = bookingCalendar
        let today = calendar.startOfDay(for: .now)
        let end = calendar.date(byAdding: .day, value: 3, to: today) ?? today
        return today ... end
    }

    private var introduction: BookingRichText? {
        guard let introduction = detail.introduction,
              introduction.isEnabled,
              !introduction.plainText.isEmpty else {
            return nil
        }
        return introduction
    }

    private var bookingDescription: BookingRichText? {
        guard let bookingDescription = detail.bookingDescription,
              bookingDescription.isEnabled,
              !bookingDescription.plainText.isEmpty else {
            return nil
        }
        return bookingDescription
    }

    @ViewBuilder
    private func periodRows(for calendar: BookingCalendar) -> some View {
        if calendar.periods.isEmpty {
            Text("No time slots are open on this date", bundle: .module)
                .foregroundStyle(.secondary)
        } else {
            ForEach(calendar.periods) { period in
                BookingPeriodRow(
                    period: period,
                    calendar: calendar,
                    date: date,
                    onReserve: {
                        presentedSheet = .reserve(period, calendar)
                    },
                    onShowReservations: {
                        presentedSheet = .reservationInfo(period, calendar)
                    },
                    showsReservationInfo: reservationInfoVisibilityOverrides[period.id]
                )
            }
        }
    }
}

private struct BookingPeriodRow: View {
    let period: BookingPeriod
    let calendar: BookingCalendar
    let date: Date
    let onReserve: () -> Void
    let onShowReservations: () -> Void
    private let showsReservationInfoOverride: Bool?

    init(
        period: BookingPeriod,
        calendar: BookingCalendar,
        date: Date,
        onReserve: @escaping () -> Void,
        onShowReservations: @escaping () -> Void,
        showsReservationInfo: Bool? = nil
    ) {
        self.period = period
        self.calendar = calendar
        self.date = date
        self.onReserve = onReserve
        self.onShowReservations = onShowReservations
        showsReservationInfoOverride = showsReservationInfo
    }

    private var availableCount: Int {
        calendar.availableCourts(on: bookingDateString(date), periodID: period.id).count
    }

    private var showsReservationInfo: Bool {
        showsReservationInfoOverride ?? (availableCount < calendar.courts.count)
    }

    var body: some View {
        HStack(alignment: .center, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(period.displayTime)
                        .font(.title3.monospacedDigit().weight(.semibold))

                    if showsReservationInfo {
                        Button(action: onShowReservations) {
                            Image(systemName: "info.circle")
                                .font(.body)
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(.secondary)
                        .accessibilityLabel(bookingLocalized("Reservation Info"))
                    }
                }

                if availableCount > 0 {
                    Text("Available: \(availableCount)", bundle: .module)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Spacer(minLength: 8)

            Button(availableCount > 0 ? bookingLocalized("Reserve") : bookingLocalized("Full"), action: onReserve)
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(availableCount == 0)
        }
        .padding(.vertical, 8)
    }
}

private enum VenueSheet: Identifiable {
    case reserve(BookingPeriod, BookingCalendar)
    case reservationInfo(BookingPeriod, BookingCalendar)
    case rules(BookingRichText)

    var id: String {
        switch self {
        case let .reserve(period, _): "reserve-\(period.id)"
        case let .reservationInfo(period, _): "info-\(period.id)"
        case .rules: "rules"
        }
    }
}

private struct BookingFormSheet: View {
    @Environment(\.dismiss) private var dismiss
    let venue: BookingVenue
    let detail: BookingVenueDetail
    let calendar: BookingCalendar
    let date: Date
    let period: BookingPeriod
    let onSuccess: () -> Void

    @State private var values: [String: String] = [:]
    @State private var isSubmitting = false
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            Form {
                Section(bookingLocalized("Reservation Details")) {
                    LabeledContent(bookingLocalized("Venue"), value: venue.name)
                    LabeledContent(bookingLocalized("Date"), value: bookingDateString(date))
                    LabeledContent(bookingLocalized("Time Slot"), value: period.displayTime)
                    LabeledContent(bookingLocalized("Court"), value: bookingLocalized("Assigned automatically"))
                }

                if !detail.requiredFields.isEmpty {
                    Section(bookingLocalized("Contact Information")) {
                        ForEach(detail.requiredFields, id: \.self) { field in
                            TextField(field.name, text: valueBinding(for: field))
                                #if os(iOS)
                                .keyboardType(field.type == "mobile" ? .phonePad : .default)
                                #endif
                        }
                    }
                }

                if detail.requiresCaptcha {
                    Section {
                        Label(bookingLocalized("This venue requires CAPTCHA, which is not supported yet."), systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.orange)
                        Link(destination: SportsReservationAPI.webReservationURL(venueID: venue.id)) {
                            Label(bookingLocalized("Open Web Reservation"), systemImage: "safari")
                        }
                    }
                }
            }
            .navigationTitle(bookingLocalized("Confirm Reservation"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(bookingLocalized("Cancel")) { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(bookingLocalized("Submit")) {
                        submit()
                    }
                    .disabled(isSubmitting || detail.requiresCaptcha)
                }
            }
            .task {
                await fillContactInformation()
            }
            .alert(bookingLocalized("Reservation Failed"), isPresented: errorPresented) {
                Button(bookingLocalized("OK"), role: .cancel) {}
            } message: {
                Text(errorMessage ?? bookingLocalized("Unknown Error"))
            }
            .overlay {
                if isSubmitting {
                    ProgressView()
                        .padding()
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
                }
            }
        }
    }

    private var errorPresented: Binding<Bool> {
        Binding(
            get: { errorMessage != nil },
            set: { if !$0 { errorMessage = nil } }
        )
    }

    private func valueBinding(for field: BookingFormField) -> Binding<String> {
        Binding(
            get: { values[field.name, default: ""] },
            set: { values[field.name] = $0 }
        )
    }

    private func fillContactInformation() async {
        guard let contact = try? await SportsReservationStore.shared.getContact() else { return }
        for field in detail.requiredFields where field.type == "mobile" && values[field.name, default: ""].isEmpty {
            values[field.name] = contact.mobile
        }
    }

    private func submit() {
        let missingField = detail.requiredFields.first {
            $0.isRequired && values[$0.name, default: ""].trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        guard missingField == nil else {
            errorMessage = String(
                format: bookingLocalized("Please fill in %@"),
                missingField?.name ?? bookingLocalized("required information")
            )
            return
        }

        isSubmitting = true
        Task {
            do {
                let fields = detail.requiredFields.map {
                    BookingCollectedField(name: $0.name, value: values[$0.name, default: ""], type: $0.type)
                }
                let request = BookingLaunchRequest(
                    groupID: venue.id,
                    resourceIDs: calendar.courts.map(\.id),
                    date: date,
                    periodID: period.id,
                    collectedFields: fields
                )
                _ = try await SportsReservationStore.shared.launch(request)
                isSubmitting = false
                dismiss()
                onSuccess()
            } catch {
                isSubmitting = false
                errorMessage = error.localizedDescription
            }
        }
    }
}

private struct ReservationInfoSheet: View {
    @Environment(\.dismiss) private var dismiss
    let venue: BookingVenue
    let calendar: BookingCalendar
    let date: Date
    let period: BookingPeriod

    var body: some View {
        NavigationStack {
            AsyncContentView {
                try await SportsReservationStore.shared.getReservationInfo(
                    venueID: venue.id,
                    resourceIDs: calendar.courts.map(\.id),
                    date: date,
                    period: period
                )
            } content: { page in
                List {
                    if page.reservations.isEmpty {
                        Text("No public reservation information for this time slot", bundle: .module)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(page.reservations) { reservation in
                            VStack(alignment: .leading, spacing: 5) {
                                Text(reservation.name)
                                    .font(.body.weight(.medium))
                                if let department = reservation.departmentName, !department.isEmpty {
                                    Text(department)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                if let number = reservation.number, !number.isEmpty {
                                    Text(number)
                                        .font(.caption.monospaced())
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle(period.displayTime)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(bookingLocalized("Done")) { dismiss() }
                }
            }
        }
    }
}

private struct SportsAppointmentsPage: View {
    @State private var version = UUID()

    var body: some View {
        AsyncContentView {
            try await SportsReservationStore.shared.getAppointments(pageSize: 50)
        } refreshAction: {
            try await SportsReservationStore.shared.getAppointments(pageSize: 50)
        } content: { page in
            SportsAppointmentList(appointments: page.appointments) {
                version = UUID()
            }
        }
        .id(version)
        .navigationTitle(bookingLocalized("My Reservations"))
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct SportsAppointmentList: View {
    let appointments: [BookingAppointment]
    let onChanged: () -> Void
    @State private var cancelTarget: BookingAppointment?
    @State private var isCancelling = false
    @State private var errorMessage: String?
    #if !os(watchOS)
    @available(iOS 17.0, *)
    private var swipeToCancelTip: SwipeToCancelReservationTip { .init() }
    #endif

    var body: some View {
        List {
            if appointments.isEmpty {
                Text("No sports venue reservations", bundle: .module)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(appointments) { appointment in
                    #if !os(watchOS)
                    if #available(iOS 17.0, *) {
                        if appointment.id == tipAnchorAppointmentID {
                            appointmentRow(appointment)
                                .popoverTip(swipeToCancelTip)
                        } else {
                            appointmentRow(appointment)
                        }
                    } else {
                        appointmentRow(appointment)
                    }
                    #else
                    appointmentRow(appointment)
                    #endif
                }
            }
        }
        .confirmationDialog(
            bookingLocalized("Cancel this reservation?"),
            isPresented: cancelConfirmationPresented,
            titleVisibility: .visible
        ) {
            Button(bookingLocalized("Cancel Reservation"), role: .destructive) {
                cancelAppointment()
            }
            Button(bookingLocalized("Keep Reservation"), role: .cancel) {
                cancelTarget = nil
            }
        }
        .alert(bookingLocalized("Cancellation Failed"), isPresented: errorPresented) {
            Button(bookingLocalized("OK"), role: .cancel) {}
        } message: {
            Text(errorMessage ?? bookingLocalized("Unknown Error"))
        }
    }

    private var tipAnchorAppointmentID: Int? {
        appointments.first(where: canCancel)?.id
    }

    private func canCancel(_ appointment: BookingAppointment) -> Bool {
        appointment.canCancel && appointment.details.contains(where: \.canCancel)
    }

    private func appointmentRow(_ appointment: BookingAppointment) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 8) {
                Text(appointment.resourceName)
                    .font(.headline)

                ForEach(appointment.details) { detail in
                    HStack(spacing: 12) {
                        Text(detail.date)
                        Text(detail.displayTime)
                    }
                    .font(.subheadline.monospacedDigit())
                    .foregroundStyle(.secondary)
                }
            }

            Spacer(minLength: 8)

            Text(appointment.statusName)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
        }
        .padding(.vertical, 4)
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            if canCancel(appointment) {
                Button(role: .destructive) {
                    cancelTarget = appointment
                    #if !os(watchOS)
                    if #available(iOS 17.0, *) {
                        swipeToCancelTip.invalidate(reason: .actionPerformed)
                    }
                    #endif
                } label: {
                    Label(bookingLocalized("Cancel Reservation"), systemImage: "xmark.circle")
                }
                .disabled(isCancelling)
            }
        }
    }

    private var cancelConfirmationPresented: Binding<Bool> {
        Binding(
            get: { cancelTarget != nil },
            set: { if !$0 { cancelTarget = nil } }
        )
    }

    private var errorPresented: Binding<Bool> {
        Binding(
            get: { errorMessage != nil },
            set: { if !$0 { errorMessage = nil } }
        )
    }

    private func cancelAppointment() {
        guard let appointment = cancelTarget else { return }
        cancelTarget = nil
        isCancelling = true
        Task {
            do {
                let detailIDs = appointment.details.filter(\.canCancel).map(\.id)
                try await SportsReservationStore.shared.cancel(
                    appointmentID: appointment.id,
                    detailIDs: detailIDs
                )
                isCancelling = false
                onChanged()
            } catch {
                isCancelling = false
                errorMessage = error.localizedDescription
            }
        }
    }
}

private struct BookingTextSheet: View {
    @Environment(\.dismiss) private var dismiss
    let title: String
    let text: String

    var body: some View {
        NavigationStack {
            ScrollView {
                Text(text)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding()
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(bookingLocalized("Done")) { dismiss() }
                }
            }
        }
    }
}

#if !os(watchOS)
private struct CachedVenueImage: View {
    let venue: BookingVenue
    @State private var imageData: Data?

    var body: some View {
        ZStack {
            Color.secondary.opacity(0.12)

            if let imageData, let image = UIImage(data: imageData) {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                Image(systemName: venueSystemImage(venue.name))
                    .font(.title2)
                    .foregroundStyle(.secondary)
            }
        }
        .clipped()
        .task(id: venue.images) {
            imageData = nil
            imageData = try? await SportsReservationStore.shared.getVenueImage(venue)
        }
    }
}
#endif

private var bookingCalendar: Calendar {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
    return calendar
}

private func bookingDateString(_ date: Date) -> String {
    let components = bookingCalendar.dateComponents([.year, .month, .day], from: date)
    return String(
        format: "%04d-%02d-%02d",
        components.year ?? 0,
        components.month ?? 0,
        components.day ?? 0
    )
}

private func calendarRange(containing date: Date) -> (start: Date, end: Date) {
    let calendar = bookingCalendar
    let day = calendar.startOfDay(for: date)
    let weekday = calendar.component(.weekday, from: day)
    let daysSinceMonday = (weekday + 5) % 7
    let start = calendar.date(byAdding: .day, value: -daysSinceMonday, to: day) ?? day
    let end = calendar.date(byAdding: .day, value: 6, to: start) ?? day
    return (start, end)
}

private func venueSystemImage(_ name: String) -> String {
    let symbols = [
        "篮球": "basketball.fill",
        "排球": "volleyball.fill",
        "羽毛球": "figure.badminton",
        "足球": "soccerball",
        "网球": "tennis.racket",
        "舞蹈": "figure.dance",
        "乒乓球": "figure.table.tennis"
    ]
    return symbols.first(where: { name.contains($0.key) })?.value ?? "sportscourt"
}

private func bookingLocalized(_ key: String.LocalizationValue) -> String {
    String(localized: key, bundle: .module)
}

private enum ReservationDemoData {
    static let date = bookingCalendar.date(from: DateComponents(year: 2026, month: 9, day: 13))!

    static let venue: BookingVenue = decode(
        """
        {
          "id": 1001,
          "name": "北区体育馆-羽毛球",
          "icon": "",
          "images": "",
          "type": 1
        }
        """
    )

    static let detail: BookingVenueDetail = decode(
        """
        {
          "id": 1001,
          "name": "北区体育馆-羽毛球",
          "type": 1,
          "exclusive": false,
          "is_group": true,
          "usable": true,
          "limit_info": "",
          "config": {
            "data_colle": [],
            "introduction": {
              "text": "北区体育馆位于北区学生公寓 73 号楼旁，设有标准与非标准羽毛球场。预约签到地点为一楼服务台。",
              "label": "",
              "enanle": true
            },
            "description": {
              "text": "请在预约时段开始前到场签到；如无法到场，请及时取消预约。",
              "label": "",
              "enanle": true
            },
            "anti_bot": 0
          },
          "rule": []
        }
        """
    )

    /// Four states: full/info, full/no-info, available/info, and available/no-info.
    static let reservationInfoVisibility: [Int: Bool] = [1: true, 2: false, 3: true]

    static let calendar: BookingCalendar = decode(
        """
        {
          "day": ["2026-09-13"],
          "time": [
            { "id": 1, "str_time": "08:00–09:00", "start_time": "08:00", "end_time": "09:00" },
            { "id": 2, "str_time": "09:00–10:00", "start_time": "09:00", "end_time": "10:00" },
            { "id": 3, "str_time": "10:00–11:00", "start_time": "10:00", "end_time": "11:00" },
            { "id": 4, "str_time": "11:00–12:00", "start_time": "11:00", "end_time": "12:00" }
          ],
          "resource": [
            { "id": 1, "name": "1号场地" },
            { "id": 2, "name": "2号场地" }
          ],
          "data": {
            "2026-09-13": {
              "1": {
                "1": { "status": 2, "total": 2, "num": 0 },
                "2": { "status": 2, "total": 2, "num": 0 },
                "3": { "status": 0, "total": 2, "num": 1 },
                "4": { "status": 0, "total": 2, "num": 1 }
              },
              "2": {
                "1": { "status": 2, "total": 2, "num": 0 },
                "2": { "status": 2, "total": 2, "num": 0 },
                "3": { "status": 2, "total": 2, "num": 0 },
                "4": { "status": 0, "total": 2, "num": 1 }
              }
            }
          }
        }
        """
    )

    private static func decode<T: Decodable>(_ json: String) -> T {
        try! JSONDecoder().decode(T.self, from: Data(json.utf8))
    }
}
