import SwiftUI
import ViewUtils
import FudanKit

struct ClassroomPage: View {
    @AppStorage("campus-building-selection") private var building: Building = .empty
    @State private var searchText = ""
    @State private var selectedDate = ClassroomDates.calendar.startOfDay(for: .now)

    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        List {
            HStack(spacing: 12) {
                buildingPicker
                    #if os(watchOS)
                    .labelsHidden()
                    #else
                    .pickerStyle(.menu)
                    #endif
                ScheduleDatePicker(selectedDate: $selectedDate)
            }
            #if targetEnvironment(macCatalyst)
            .listRowBackground(Color.clear)
            #endif
            
            if building == .empty {
                HStack {
                    Spacer()
                    Text("Building not selected", bundle: .module)
                        .foregroundColor(.secondary)
                    Spacer()
                }
                .padding(50)
                #if !os(watchOS)
                .listRowSeparator(.hidden, edges: .bottom)
                #endif
                #if targetEnvironment(macCatalyst)
                .listRowBackground(Color.clear)
                #endif
            } else {
                let query = ClassroomQuery(building: building, date: selectedDate)
                AsyncContentView(style: .widget) {
                    try await ClassroomStore.shared.getClassrooms(for: query)
                } refreshAction: {
                    try await ClassroomStore.shared.getClassrooms(for: query, refresh: true)
                } content: { classrooms in
                    let filteredClassrooms = searchText.isEmpty ? classrooms : classrooms.filter({
                        $0.name.localizedCaseInsensitiveContains(searchText) || $0.schedules.contains(where: {
                            $0.courseId.localizedCaseInsensitiveContains(searchText) || $0.name.localizedCaseInsensitiveContains(searchText)
                        })
                    })
                    
                    if filteredClassrooms.count > 0 {
                        HStack(alignment: .top) {
                            TimeslotsSidebar()
                            ScrollView(.horizontal, showsIndicators: false) {
                                VStack(alignment: .leading, spacing: 0) {
                                    ClassroomHeader(classrooms: filteredClassrooms)
                                    CalendarEvents(classrooms: filteredClassrooms)
                                }
                            }
                        }
                        .environment(\.calDimension, CalDimension(y: 80, dx: 80))
                    } else {
                        Text("No Data", bundle: .module)
                    }
                }
                .id(query)
                #if !os(watchOS)
                .listRowSeparator(.hidden, edges: .bottom)
                #endif
                #if targetEnvironment(macCatalyst)
                .listRowBackground(Color.clear)
                #endif
            }
        }
        .task(id: scenePhase) {
            if scenePhase == .active {
                selectedDate = ClassroomDates.validSelection(selectedDate)
            }
        }
        .searchable(text: $searchText)
        .fixSearchDismissal()
        #if !os(watchOS)
        .listStyle(.inset)
        .toolbar {
            if !ClassroomDates.calendar.isDateInToday(selectedDate) {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        selectedDate = ClassroomDates.calendar.startOfDay(for: .now)
                    } label: {
                        Text("Today", bundle: .module)
                    }
                }
            }
        }
        #endif
        .navigationTitle(String(localized: "Classroom Schedule", bundle: .module))
        .navigationBarTitleDisplayMode(.inline)
    }

    private var buildingPicker: some View {
        Picker(String(localized: "Building", bundle: .module), selection: $building) {
            if building == .empty {
                Text("Not Selected", bundle: .module).tag(Building.empty)
            }
            Text(verbatim: "第二教学楼").tag(Building.h2)
            Text(verbatim: "第三教学楼").tag(Building.h3)
            Text(verbatim: "第四教学楼").tag(Building.h4)
            Text(verbatim: "第五教学楼").tag(Building.h5)
            Text(verbatim: "第六教学楼").tag(Building.h6)
            Text(verbatim: "光华楼西辅楼").tag(Building.hgx)
            Text(verbatim: "光华楼东辅楼").tag(Building.hgd)
            Text(verbatim: "新闻学院").tag(Building.hq)
            Text(verbatim: "江湾校区").tag(Building.j)
            Text(verbatim: "张江校区").tag(Building.z)
            Text(verbatim: "枫林校区").tag(Building.f)
        }
    }
}

fileprivate struct ScheduleDatePicker: View {
    @Binding var selectedDate: Date
    private let calendar = ClassroomDates.calendar

    @Environment(\.locale) private var locale
    @State private var showingCalendar = false

    var body: some View {
        #if os(watchOS)
        calendarButton
            .fixedSize()
            .accessibilityLabel(Text("Select Date", bundle: .module))
            .accessibilityValue(Text(selectedDate, style: .date))
            .sheet(isPresented: $showingCalendar) {
                NavigationStack {
                    VStack(spacing: 8) {
                        datePicker(selection: $selectedDate).frame(maxHeight: .infinity)
                        if !calendar.isDateInToday(selectedDate) {
                            todayButton
                        }
                    }
                    .navigationTitle(String(localized: "Select Date", bundle: .module))
                }
                .environment(\.calendar, calendar)
                .environment(\.timeZone, calendar.timeZone)
            }
            .environment(\.calendar, calendar)
            .environment(\.timeZone, calendar.timeZone)
        #else
        calendarButton
            .fixedSize()
            .accessibilityLabel(Text("Select Date", bundle: .module))
            .accessibilityValue(Text(selectedDate, style: .date))
            .popover(isPresented: $showingCalendar) {
                calendarPopover
            }
            .environment(\.calendar, calendar)
            .environment(\.timeZone, calendar.timeZone)
        #endif
    }

    #if !os(watchOS)
    @ViewBuilder
    private var calendarPopover: some View {
        let content = datePicker(selection: popoverDateSelection)
            .datePickerStyle(.graphical)
            .labelsHidden()
            .frame(width: 320)
            .fixedSize(horizontal: false, vertical: true)
            .padding(8)
            .environment(\.calendar, calendar)
            .environment(\.timeZone, calendar.timeZone)

        if #available(iOS 16.4, *) {
            content.presentationCompactAdaptation(.popover)
        } else {
            content.presentationDetents([.medium])
        }
    }

    private var popoverDateSelection: Binding<Date> {
        Binding(
            get: { selectedDate },
            set: { newDate in
                let normalized = calendar.startOfDay(for: newDate)
                let changed = !calendar.isDate(normalized, inSameDayAs: selectedDate)
                selectedDate = normalized
                if changed {
                    showingCalendar = false
                }
            }
        )
    }

    private var dateLabelFormat: Date.FormatStyle {
        Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone)
            .month(.abbreviated)
            .day()
    }
    #endif

    @ViewBuilder
    private var calendarButton: some View {
        let button = Button {
            showingCalendar = true
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "calendar")
                #if !os(watchOS)
                Text(selectedDate, format: dateLabelFormat)
                    .lineLimit(1)
                #endif
            }
        }

        if #available(iOS 26, watchOS 26, macOS 26, *) {
            button.buttonStyle(.glass)
        } else {
            button.buttonStyle(.bordered)
        }
    }

    private func datePicker(selection: Binding<Date>) -> some View {
        DatePicker(String(localized: "Date", bundle: .module), selection: selection,
                   in: ClassroomDates.selectableDates(), displayedComponents: .date)
    }

    #if os(watchOS)
    private var todayButton: some View {
        Button {
            selectedDate = calendar.startOfDay(for: .now)
            showingCalendar = false
        } label: {
            Text("Today", bundle: .module)
        }
    }
    #endif
}

fileprivate struct ClassroomHeader: View {
    let classrooms: [Classroom]
    private let h = ClassTimeSlot.list.count
    @ScaledMetric private var classroomFont = 15
    
    var body: some View {
        CalDimensionReader { dim in
            ZStack {
                ForEach(Array(classrooms.enumerated()), id: \.offset) { i, classroom in
                    let point = CGPoint(x: dim.dx / 2 + CGFloat(i) * dim.dx,
                                        y: dim.y / 2)
                    VStack(alignment: .center) {
                        Spacer()
                        Text(classroom.name)
                            .font(.system(size: classroomFont))
                            .frame(width: dim.dx)
                        Text("\(classroom.capacity) seats", bundle: .module)
                            .font(.caption)
                            .foregroundColor(.secondary)
                            .padding(.bottom, 8)
                    }
                    .frame(height: dim.y)
                    .position(point)
                }
            }
            .frame(width: CGFloat(classrooms.count) * dim.dx, height: dim.y)
        }
    }
}

fileprivate struct CalendarEvents: View {
    let classrooms: [Classroom]
    private let h = ClassTimeSlot.list.count
    @State private var scheduleSelected: CourseSchedule? = nil
    
    var body: some View {
        CalDimensionReader { dim in
            ZStack {
                GridBackground(width: classrooms.count)
                ForEach(Array(classrooms.enumerated()), id: \.offset) { i, classroom in
                    ForEach(classroom.schedules) { schedule in
                        CourseView(title: schedule.name, subtitle: schedule.teacher ?? "",
                                   span: schedule.end + 1 - schedule.start)
                        .position(x: (CGFloat(i) * dim.dx) + (dim.dx / 2),
                                  y: CGFloat(schedule.start + schedule.end) * dim.dy / 2 + dim.dy / 2)
                        .onTapGesture {
                            scheduleSelected = schedule
                        }
                    }
                }
            }
            .frame(width: CGFloat(classrooms.count) * dim.dx, height: CGFloat(h) * dim.dy)
            .sheet(item: $scheduleSelected) { schedule in
                ScheduleDetailSheet(schedule: schedule)
                    .presentationDetents([.medium])
            }
        }
    }
}

fileprivate struct ScheduleDetailSheet: View {
    @Environment(\.dismiss) private var dismiss
    
    let schedule: CourseSchedule
    
    var body: some View {
        NavigationStack {
            List {
                LabeledContent {
                    Text(schedule.name)
                } label: {
                    Label(String(localized: "Course Name", bundle: .module), systemImage: "magazine")
                }

                if let teacher = schedule.teacher {
                    LabeledContent {
                        Text(teacher)
                    } label: {
                        Label(String(localized: "Instructor", bundle: .module), systemImage: "person")
                    }
                }

                LabeledContent {
                    Text(schedule.courseId)
                } label: {
                    Label(String(localized: "Course ID", bundle: .module), systemImage: "number")
                }

                if let category = schedule.category {
                    LabeledContent {
                        Text(category)
                    } label: {
                        Label(String(localized: "Course Category", bundle: .module), systemImage: "square.grid.3x3.middle.filled")
                    }
                }

                if let count = schedule.capacity {
                    LabeledContent {
                        Text(count)
                    } label: {
                        Label(String(localized: "Course Capacity", bundle: .module), systemImage: "person.3.fill")
                    }
                }
            }
            #if !os(watchOS)
            .listStyle(.insetGrouped)
            #endif
            .labelStyle(.titleOnly)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        dismiss()
                    } label: {
                        Text("Done", bundle: .module)
                    }
                }
            }
        }
        .navigationTitle(String(localized: "Course Detail", bundle: .module))
        .navigationBarTitleDisplayMode(.inline)
    }
}

#Preview {
    ClassroomPage()
        .previewPrepared()
}
