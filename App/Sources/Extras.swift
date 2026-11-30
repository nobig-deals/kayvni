import NodCore
import SwiftUI

/// The small window under the menu bar icon: what waits for the user, confirmable in place.
struct MenuBarView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        let waiting = (try? model.store.threads(ThreadFilter(state: .me), limit: 4)) ?? []
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(waiting.isEmpty ? "Nic na tebe nečeká" : "Čeká na tebe").font(.system(size: 13, weight: .semibold))
                Spacer()
                if model.waiting > 0 { Text("\(model.waiting)").font(.system(size: 12)).foregroundStyle(.secondary) }
            }
            .padding(.horizontal, 10).padding(.top, 8).padding(.bottom, 6)
            ForEach(waiting) { row in
                VStack(alignment: .leading, spacing: 0) {
                    Text("\(row.participants), \(shortTime(row.lastDate))").font(.system(size: 12)).foregroundStyle(.secondary)
                    Text(row.gist ?? row.subject).font(.system(size: 13, weight: .semibold))
                        .fixedSize(horizontal: false, vertical: true).padding(.top, 1).padding(.bottom, 7)
                    HStack(spacing: 6) {
                        if let proposal = row.proposal.flatMap({ try? JSONDecoder().decode(Proposal.self, from: Data($0.utf8)) }) {
                            Button(proposal.label) { model.confirm(row.id) }.buttonStyle(PillButtonStyle(small: true))
                        }
                        Button("Otevřít") { model.view = .mail; model.box = .state(.me); model.selection = row.id; show() }
                            .buttonStyle(PillButtonStyle(prominent: false, small: true))
                    }
                }
                .padding(.horizontal, 10).padding(.vertical, 9)
                .frame(maxWidth: .infinity, alignment: .leading)
                Divider()
            }
            Button("Otevřít poštu") { model.view = .mail; show() }.buttonStyle(.plain)
                .foregroundStyle(Theme.accent).padding(.horizontal, 10).padding(.vertical, 8)
        }
        .padding(6)
        .frame(width: 328, alignment: .leading)
        .font(.system(size: 13))
    }

    private func show() { openWindow(id: "main"); NSApp.activate() }
}

/// The small window under the calendar icon: the next meeting with what it still needs, then the rest of today.
struct MenuBarCalendarView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        let cal = model.calendar
        let rest = cal.restOfToday
        VStack(alignment: .leading, spacing: 0) {
            Text(Date().formatted(Date.FormatStyle(locale: Theme.cs).weekday(.wide).day().month(.wide)).capitalized(with: Theme.cs))
                .font(.system(size: 13, weight: .semibold)).padding(.horizontal, 10).padding(.top, 8).padding(.bottom, 6)
            // Where the owner works today, time off and birthdays: a line each, before the meetings.
            let status = cal.todayStatus
            if !status.isEmpty {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(status) { e in
                        Label(e.kind == .outOfOffice
                              ? "Mimo kancelář" + (e.allDay ? "" : " \(CalendarModel.clock(cal.minutes(e.start)))–\(CalendarModel.clock(cal.minutes(e.end)))")
                              : e.title,
                              systemImage: CalendarView.symbol(e.kind) ?? "calendar")
                    }
                }
                .font(.system(size: 12.5)).foregroundStyle(.secondary).padding(.horizontal, 10).padding(.bottom, 6)
            }
            if let next = rest.first {
                let extras = cal.extras(next)
                let warn = extras.need.map { model.waitingSubjects.contains($0.subject) } ?? false
                let notes = (extras.need.map { [warn ? $0.open : $0.done] } ?? []) + extras.context
                let place = next.video == "meet" ? "Google Meet" : next.location
                VStack(alignment: .leading, spacing: 0) {
                    Text("za \(plural(max(1, cal.minutes(next.start) - cal.nowMinutes), "minutu", "minuty", "minut"))").font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.accent)
                    HStack(spacing: 5) {
                        if let symbol = CalendarView.symbol(next.kind) { Image(systemName: symbol).font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary) }
                        Text(next.title).font(.system(size: 15, weight: .semibold)).fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.top, 2)
                    Text("\(CalendarModel.clock(cal.minutes(next.start)))–\(CalendarModel.clock(cal.minutes(next.end)))\(place.isEmpty ? "" : ", " + place)").font(.system(size: 12.5)).foregroundStyle(.secondary)
                    if !notes.isEmpty {
                        Text(warn ? extras.need?.label ?? "" : "Připraveno").font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(warn ? Theme.warnText : Theme.okText).padding(.top, 8)
                    }
                    ForEach(notes.prefix(2), id: \.self) { note in
                        Text(note.text).fixedSize(horizontal: false, vertical: true).padding(.top, 8)
                        Text(note.source).font(.system(size: 11.5)).foregroundStyle(.tertiary)
                    }
                    if warn, let need = extras.need {
                        Button("Vyřídit návrhem z pošty") { model.confirmThread(subject: need.subject) }.buttonStyle(PillButtonStyle(small: true)).padding(.top, 10)
                    }
                }
                .padding(12).frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.white.opacity(0.75), in: RoundedRectangle(cornerRadius: 10))
                .padding(.horizontal, 4).padding(.bottom, 6)
                ForEach(rest.dropFirst()) { event in
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Text(CalendarModel.clock(cal.minutes(event.start))).foregroundStyle(.secondary).monospacedDigit().frame(width: 38, alignment: .leading)
                        if let symbol = CalendarView.symbol(event.kind) { Image(systemName: symbol).font(.system(size: 11)).foregroundStyle(.secondary) }
                        Text(event.title).lineLimit(1)
                    }
                    .padding(.horizontal, 10).padding(.vertical, 5)
                }
            } else {
                Text("Dnes už nic nemáš.").foregroundStyle(.secondary).padding(.horizontal, 10).padding(.vertical, 8)
            }
            Divider().padding(.top, 4)
            Button("Otevřít kalendář") { model.view = .calendar; openWindow(id: "main"); NSApp.activate() }.buttonStyle(.plain)
                .foregroundStyle(Theme.accent).padding(.horizontal, 10).padding(.vertical, 8)
        }
        .padding(6)
        .frame(width: 328, alignment: .leading)
        .font(.system(size: 13))
    }
}
