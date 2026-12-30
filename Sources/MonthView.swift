import SwiftUI

struct MonthView<Rows: View>: View {
    @Binding var day: TaskDay
    let today: TaskDay
    let palette: Palette
    let items: [TaskItem]
    let canWrite: Bool
    let schedule: (TaskDrag, TaskDay) -> Bool
    let newTask: () -> Void
    @ViewBuilder let rows: ([TaskItem]) -> Rows

    @State private var displayedMonth = Date()
    private let columns = Array(repeating: GridItem(.flexible(), spacing: 2), count: 7)

    var body: some View {
        let calendar = Calendar.current
        let date = calendar.dateInterval(of: .month, for: displayedMonth)?.start ?? displayedMonth
        let offset = (calendar.component(.weekday, from: date) - calendar.firstWeekday + 7) % 7
        let weekLabels = calendar.veryShortStandaloneWeekdaySymbols
        let taskGroups = Dictionary(grouping: items.filter { $0.task.dueDay != nil }, by: { $0.task.dueDay! })
        let scheduled = taskGroups[day] ?? []
        let monthDays = calendar.range(of: .day, in: .month, for: date)?.count ?? 31
        let slots = ((offset + monthDays + 6) / 7) * 7

        ScrollView {
            VStack(alignment: .leading, spacing: 15) {
                VStack(spacing: 8) {
                    HStack {
                        Text(date.formatted(.dateTime.month(.wide).year()))
                            .font(.system(size: 16, weight: .semibold))
                            .accessibilityAddTraits(.isHeader)
                        Spacer()
                        Button("Today") {
                            displayedMonth = today.date() ?? .now
                            day = today
                        }
                        .buttonStyle(.bordered)
                        GlyphButton(icon: "chevron.left", help: "Previous month", palette: palette) { advance(-1) }
                        GlyphButton(icon: "chevron.right", help: "Next month", palette: palette) { advance(1) }
                    }
                    .padding(.bottom, 5)
                    LazyVGrid(columns: columns, spacing: 3) {
                        ForEach(0..<7) { index in
                            Text(weekLabels[(index + calendar.firstWeekday - 1) % 7])
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(palette.muted)
                                .frame(maxWidth: .infinity, minHeight: 24)
                                .accessibilityHidden(true)
                        }
                        ForEach(0..<slots, id: \.self) { slot in
                            if let cellDate = calendar.date(byAdding: .day, value: slot - offset, to: date) {
                                let key = TaskDay(cellDate)
                                let cellTasks = (taskGroups[key] ?? []).filter { !$0.task.isDone }
                                cell(cellDate, key: key, number: calendar.component(.day, from: cellDate),
                                     inMonth: calendar.isDate(cellDate, equalTo: date, toGranularity: .month), tasks: cellTasks)
                            }
                        }
                    }
                }
                .padding(12)
                .panel(palette)
                HStack {
                    Text(day.date()?.formatted(.dateTime.weekday(.wide).month(.wide).day()) ?? day.key)
                        .font(.system(size: 15, weight: .semibold))
                        .accessibilityAddTraits(.isHeader)
                    Spacer()
                    Button("Add Task", systemImage: "plus", action: newTask)
                        .buttonStyle(.bordered)
                        .disabled(!canWrite)
                }
                if scheduled.isEmpty {
                    Text("No tasks scheduled for this day.")
                        .font(.system(size: 12)).foregroundStyle(palette.muted)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(14).panel(palette)
                } else {
                    rows(scheduled)
                }
            }
            .padding(.bottom, 20)
        }
        .onAppear { displayedMonth = day.date() ?? .now }
    }

    private func advance(_ amount: Int) {
        if let date = Calendar.current.date(byAdding: .month, value: amount, to: displayedMonth) {
            displayedMonth = date
        }
    }

    private func cell(_ date: Date, key: TaskDay, number: Int, inMonth: Bool, tasks: [TaskItem]) -> some View {
        Button {
            day = key
            if !inMonth { displayedMonth = date }
        } label: {
            VStack(spacing: 5) {
                Text(number, format: .number)
                    .font(.system(size: 13, weight: key == day || key == today ? .semibold : .regular, design: .monospaced))
                    .foregroundStyle(key == day || key == today ? palette.accent : inMonth ? palette.ink : palette.muted)
                HStack(spacing: 3) {
                    ForEach(tasks.prefix(3)) { item in
                        Circle().fill(palette.listColor(item.list.id)).frame(width: 4, height: 4)
                    }
                    if tasks.count > 3 {
                        Text("+\(tasks.count - 3)").font(.system(size: 8)).foregroundStyle(palette.muted)
                    }
                }
                .frame(height: 8)
            }
            .frame(maxWidth: .infinity, minHeight: 41)
            .background(key == day ? palette.accentSoft : palette.canvas.opacity(inMonth ? 0.8 : 0.35),
                        in: RoundedRectangle(cornerRadius: 7))
            .overlay {
                if key == today || key == day {
                    RoundedRectangle(cornerRadius: 7).strokeBorder(palette.accent.opacity(0.35), lineWidth: 1)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(date.formatted(date: .complete, time: .omitted))
        .accessibilityValue("\(tasks.count) open tasks")
        .accessibilityAddTraits(key == day ? .isSelected : [])
        .dropDestination(for: TaskDrag.self) { payload, _ in
            guard let task = payload.first, schedule(task, key) else { return false }
            day = key
            if !inMonth { displayedMonth = date }
            return true
        }
    }
}
