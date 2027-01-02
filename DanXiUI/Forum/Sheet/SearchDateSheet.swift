import SwiftUI
import DanXiKit

struct SearchDateSheet: View {
    private typealias Period = SearchDates.Period

    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize
    @Binding private var dates: SearchDates
    @State private var draft: SearchDates
    private let advanced: Bool

    init(dates: Binding<SearchDates>, advanced: Bool) {
        _dates = dates
        _draft = State(initialValue: dates.wrappedValue)
        self.advanced = advanced
    }

    private var detents: Set<PresentationDetent> {
        if typeSize > .xLarge { return [.large] }
        return [.height(draft.period == .custom ? 370 : 250), .large]
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker(selection: $draft.period) {
                        Text("Any", bundle: .module).tag(Period.any)
                        Text("7 days", bundle: .module).tag(Period.last7Days)
                        Text("30 days", bundle: .module).tag(Period.last30Days)
                        Text("Custom", bundle: .module).tag(Period.custom)
                    } label: {
                        Text("Date range", bundle: .module)
                    }
                    .pickerStyle(.segmented)

                    if draft.period != .any || advanced {
                        Picker(selection: $draft.field) {
                            Text("Created", bundle: .module).tag(FloorSearchQuery.TimeField.created)
                            Text("Updated", bundle: .module).tag(FloorSearchQuery.TimeField.updated)
                        } label: {
                            Text("Date field", bundle: .module)
                        }
                        .pickerStyle(.menu)
                    }

                    if draft.period == .custom {
                        DatePicker(selection: $draft.start, in: ...draft.end, displayedComponents: .date) {
                            Text("Start date", bundle: .module)
                        }
                        DatePicker(selection: $draft.end, in: draft.start..., displayedComponents: .date) {
                            Text("End date", bundle: .module)
                        }
                    }
                } footer: {
                    Text("Dates include both endpoints in Beijing time.", bundle: .module)
                }
            }
            .environment(\.timeZone, FloorSearchQuery.timeZone)
            .navigationTitle(Text("Date range", bundle: .module))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button { dismiss() } label: { Text("Cancel", bundle: .module) }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        dates = draft
                        dismiss()
                    } label: {
                        Text("Done", bundle: .module)
                    }
                }
            }
        }
        .presentationDetents(detents)
    }
}
