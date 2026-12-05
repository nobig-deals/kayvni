import NodCore
import SwiftUI

private typealias CM = CalendarModel

/// Week grid. Claude's suggestions sit in it as dashed blocks; a click or a drag on free space starts a new event.
/// Whole-day entries (working location, birthdays, days off) sit in a strip above the hours.
struct CalendarView: View {
    @Environment(AppModel.self) private var model

    /// Weekend columns are narrower and tinted: they are there to be seen, not planned in.
    static let weekendShare: CGFloat = 0.6

    static func widths(_ total: CGFloat, days: Int) -> [CGFloat] {
        let weights = (0..<days).map { $0 >= 5 ? weekendShare : 1 }
        let unit = total / weights.reduce(0, +)
        return weights.map { $0 * unit }
    }

    var body: some View {
        let cal = model.calendar
        let days = cal.dayCount
        let chips = (0..<days).map { visibleAllDay(cal.allDay($0)).count }.max() ?? 0
        let strip: CGFloat = chips == 0 ? 0 : CGFloat(min(chips, 3)) * 22 + 6
        let hours = CGFloat(cal.gridEnd - cal.gridStart) / 60
        GeometryReader { geo in
            let widths = Self.widths(geo.size.width - 48, days: days)
            let fit = (geo.size.height - 54 - strip - 8) / hours
            let hour = max(34, fit)
            VStack(spacing: 0) {
                HStack(spacing: 0) {
                    Color.clear.frame(width: 48)
                    ForEach(0..<days, id: \.self) { d in
                        HStack(spacing: 7) {
                            Text(CM.dayNames[d]).foregroundStyle(Theme.sec)
                            Text("\(Calendar.current.component(.day, from: cal.date(d)))")
                                .font(.system(size: 19, weight: d == cal.today ? .semibold : .medium))
                                .foregroundStyle(d == cal.today ? Color.white : d >= 5 ? Theme.sec : Theme.text)
                                .frame(width: 30, height: 30)
                                .background(d == cal.today ? Color(hex: 0xFF3B30) : .clear, in: Circle())
                        }
                        .padding(.leading, 10)
                        .frame(width: widths[d], alignment: .leading)
                        .frame(maxHeight: .infinity)
                        .background(d >= 5 ? Theme.weekend : .clear)
                    }
                }
                .frame(height: 54)
                if strip > 0 {
                    HStack(alignment: .top, spacing: 0) {
                        Color.clear.frame(width: 48)
                        ForEach(0..<days, id: \.self) { d in
                            AllDayCell(events: visibleAllDay(cal.allDay(d))).frame(width: widths[d], height: strip, alignment: .topLeading)
                                .background(d >= 5 ? Theme.weekend : .clear)
                        }
                    }
                    .frame(height: strip)
                    .overlay(alignment: .bottom) { Theme.sep.frame(height: 1) }
                }
                ScrollView(.vertical) {
                    HStack(alignment: .top, spacing: 0) {
                        ZStack(alignment: .topTrailing) {
                            ForEach(cal.gridStart / 60 + 1 ..< cal.gridEnd / 60, id: \.self) { h in
                                Text("\(h):00").font(.system(size: 11)).foregroundStyle(Theme.ter)
                                    .offset(y: CGFloat(h * 60 - cal.gridStart) / 60 * hour - 7)
                            }
                        }
                        .frame(width: 40, height: hour * hours, alignment: .topTrailing).padding(.trailing, 8)
                        ForEach(0..<days, id: \.self) { DayColumn(day: $0, hour: hour, width: widths[$0]) }
                    }
                    .padding(.bottom, 8)
                }
                .scrollDisabled(hour <= fit)
                .scrollIndicators(.automatic)
                // When the day is longer than the window, it opens at the working day rather than at midnight.
                .defaultScrollAnchor(UnitPoint(x: 0, y: hour <= fit ? 0 : CGFloat(CM.dayStart - cal.gridStart) / CGFloat(cal.gridEnd - cal.gridStart)))
            }
        }
        .padding(.trailing, 14)
        .overlay(alignment: .topTrailing) { OfferCard().padding(.top, 4).padding(.trailing, 54) }
    }

    private func visibleAllDay(_ events: [CalendarEvent]) -> [CalendarEvent] {
        let cal = model.calendar
        return events.filter { !cal.hiddenAccounts.contains($0.accountId) && (model.accountId == nil || model.accountId == $0.accountId) }
    }
}

/// The whole-day entries of one day: where the owner works, birthdays, days off and other all-day events.
private struct AllDayCell: View {
    @Environment(AppModel.self) private var model
    let events: [CalendarEvent]

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(events.prefix(events.count > 3 ? 2 : 3)) { AllDayChip(event: $0) }
            if events.count > 3 {
                Text("a další \(events.count - 2)").font(.system(size: 11)).foregroundStyle(Theme.sec).padding(.leading, 6).frame(height: 20)
                    .help(events.dropFirst(2).map(\.title).joined(separator: "\n"))
            }
        }
        .padding(.horizontal, 4).padding(.top, 3)
    }
}

private struct AllDayChip: View {
    @Environment(AppModel.self) private var model
    let event: CalendarEvent

    var body: some View {
        let cal = model.calendar
        let id = "a\(event.id ?? 0)"
        let color = cal.account(event.accountId).map { Color(css: $0.color) } ?? Theme.accent
        let symbol = CalendarView.symbol(event.kind)
        HStack(spacing: 5) {
            if let symbol { Image(systemName: symbol).font(.system(size: 10.5)).frame(width: 13) }
            else { Circle().fill(color).frame(width: 6, height: 6).padding(.horizontal, 3) }
            Text(event.kind == .outOfOffice ? "Mimo kancelář" : event.title).lineLimit(1)
        }
        .font(.system(size: 11.5, weight: event.kind.isWorkingLocation ? .regular : .medium))
        .foregroundStyle(event.kind.isWorkingLocation || event.kind == .outOfOffice ? Theme.sec : color.mix(with: .black, by: 0.38))
        .padding(.horizontal, 6)
        .frame(maxWidth: .infinity, minHeight: 20, maxHeight: 20, alignment: .leading)
        .background {
            // A working location is a note about the day, not something on it, so it gets no fill.
            if event.kind == .outOfOffice { RoundedRectangle(cornerRadius: 5).fill(Theme.away) }
            else if !event.kind.isWorkingLocation { RoundedRectangle(cornerRadius: 5).fill(color.opacity(0.14)) }
        }
        .contentShape(Rectangle())
        .onTapGesture { cal.draft = nil; cal.selected = cal.selected == id ? nil : id }
        .popover(isPresented: Binding(get: { cal.selected == id }, set: { if !$0, cal.selected == id { cal.selected = nil } }), arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 3) {
                Text(event.title).font(.system(size: 15, weight: .semibold)).fixedSize(horizontal: false, vertical: true)
                Text(CalendarView.label(event.kind) ?? "Celý den").font(.system(size: 12.5)).foregroundStyle(Theme.sec)
                Text(cal.account(event.accountId)?.name ?? "").font(.system(size: 12.5)).foregroundStyle(Theme.ter)
            }
            .padding(14).frame(width: 260, alignment: .leading).foregroundStyle(Theme.text).preferredColorScheme(.light)
        }
    }
}

extension CalendarView {
    /// The SF Symbol that tells the kinds apart; plain events have none.
    static func symbol(_ kind: CalendarEvent.Kind) -> String? {
        switch kind {
        case .focusTime: "headphones"
        case .outOfOffice: "airplane"
        case .workingHome: "house"
        case .workingOffice: "building.2"
        case .workingElsewhere: "mappin.and.ellipse"
        case .birthday: "gift"
        case .fromGmail: "envelope"
        case .event: nil
        }
    }

    static func label(_ kind: CalendarEvent.Kind) -> String? {
        switch kind {
        case .focusTime: "Soustředění"
        case .outOfOffice: "Mimo kancelář"
        case .workingHome: "Pracuješ z domova"
        case .workingOffice: "Pracuješ v kanceláři"
        case .workingElsewhere: "Pracuješ jinde"
        case .birthday: "Narozeniny"
        case .fromGmail: "Z Gmailu"
        case .event: nil
        }
    }
}

private struct DayColumn: View {
    @Environment(AppModel.self) private var model
    let day: Int
    let hour: CGFloat
    let width: CGFloat

    var body: some View {
        let cal = model.calendar
        let start = cal.gridStart, end = cal.gridEnd
        let hours = (end - start) / 60
        let visible: (Int64) -> Bool = { id in !cal.hiddenAccounts.contains(id) && (model.accountId == nil || model.accountId == id) }
        let timed = cal.events.filter { !$0.allDay && cal.day($0.start) == day && visible($0.accountId) }
        // Time out of office is a band under the day, so meetings inside it stay readable on top.
        let away = timed.filter { $0.kind == .outOfOffice }
        let blocks = timed.filter { $0.kind != .outOfOffice }
        let lanes = CM.lanes(blocks.map { e in let s = cal.span(e); return (key: "e\(e.id ?? 0)", start: s.0, end: s.1) })
        ZStack(alignment: .topLeading) {
            Canvas { ctx, size in
                for i in 0...hours {
                    let y = CGFloat(i) * hour + 0.5
                    ctx.stroke(Path { $0.move(to: CGPoint(x: 0, y: y)); $0.addLine(to: CGPoint(x: size.width, y: y)) }, with: .color(Theme.sep), lineWidth: 1)
                }
                ctx.stroke(Path { $0.move(to: CGPoint(x: 0.5, y: 0)); $0.addLine(to: CGPoint(x: 0.5, y: size.height)) }, with: .color(Theme.sep), lineWidth: 1)
            }
            .background(day >= 5 ? Theme.weekend : .clear)
            .contentShape(Rectangle())
            .onTapGesture(coordinateSpace: .local) { point in
                // With details open, or closed by this very click, a click in the grid only closes them.
                guard cal.selected == nil, cal.draft == nil, !cal.justClosed else { cal.selected = nil; cal.draft = nil; return }
                let minutes = start + Int(point.y / hour * 60) / 30 * 30
                let from = min(max(minutes, start), end - 60)
                cal.newDraft(day: day, start: from, end: from + 60, account: model.defaultAccount)
            }
            // Dragging over free space draws the event; letting go opens its details.
            .gesture(DragGesture(minimumDistance: 6, coordinateSpace: .local)
                .onChanged { drag in
                    func snap(_ y: CGFloat) -> Int { min(max(start + Int((y / hour * 60 / 15).rounded()) * 15, start), end) }
                    let a = snap(drag.startLocation.y), b = snap(drag.location.y)
                    let from = min(min(a, b), end - 15)
                    cal.dragging = true
                    cal.newDraft(day: day, start: from, end: max(max(a, b), from + 15), account: cal.draft?.accountId ?? model.defaultAccount)
                }
                .onEnded { _ in cal.dragging = false })

            ForEach(away) { event in
                let s = cal.span(event)
                AwayBand(title: event.title, start: s.0, end: s.1, hour: hour, gridStart: start, gridEnd: end, width: width)
            }
            ForEach(blocks) { event in
                let warn = cal.extras(event).need.map { model.waitingSubjects.contains($0.subject) } ?? false
                let s = cal.span(event)
                let lane = lanes["e\(event.id ?? 0)"] ?? (0, 1)
                Block(id: "e\(event.id ?? 0)", start: s.0, end: s.1, hour: hour, title: event.title,
                      color: color(event.accountId), style: event.status == "tentative" ? .suggestion : .event, kind: event.kind,
                      x: width * CGFloat(lane.lane) / CGFloat(lane.of), width: width / CGFloat(lane.of), warn: warn) {
                    EventEditor(event: event, isNew: false, warn: warn)
                }
            }
            ForEach(cal.suggestions(waiting: model.waitingSubjects).filter { s in s.day == day && (cal.accountId(named: s.account).map(visible) ?? true) }) { s in
                Block(id: s.id, start: s.start, end: s.end, hour: hour, title: s.title, color: Theme.accent, style: .suggestion, width: width) {
                    SuggestionPopover(suggestion: s)
                }
            }
            if let draft = cal.draft, cal.day(draft.start) == day {
                let s = cal.span(draft)
                Block(id: "draft", start: s.0, end: s.1, hour: hour,
                      title: draft.title.isEmpty ? "Nová událost" : draft.title, color: Theme.accent, style: .draft, width: width) {
                    EventEditor(event: draft, isNew: true, warn: false)
                }
            }
            if day == cal.today, (start...end).contains(cal.nowMinutes) {
                Color(hex: 0xFF3B30).frame(height: 2)
                    .overlay(alignment: .leading) { Circle().fill(Color(hex: 0xFF3B30)).frame(width: 8, height: 8).offset(x: -3) }
                    .offset(y: CGFloat(cal.nowMinutes - start) / 60 * hour - 1)
                    .allowsHitTesting(false)
            }
        }
        .frame(width: width, height: hour * CGFloat(hours))
    }

    private func color(_ account: Int64) -> Color {
        model.calendar.account(account).map { Color(css: $0.color) } ?? Color(hex: 0x2F6FED)
    }
}

/// Time out of office: a quiet hatched band across the whole column, under the blocks.
private struct AwayBand: View {
    let title: String
    let start: Int
    let end: Int
    let hour: CGFloat
    let gridStart: Int
    let gridEnd: Int
    let width: CGFloat

    var body: some View {
        let top = max(start, gridStart), bottom = min(max(end, top + 15), gridEnd)
        let height = max(18, CGFloat(bottom - top) / 60 * hour - 1)
        // Google names it in the owner's language ("Nejsem v práci", "Out of office"); a name of their own stays.
        // Compared in composed form and with plain spaces: Google writes "Nejsem v práci" with a no-break space after "v",
        // and may send "á" as "a" plus an accent.
        let plain = title.precomposedStringWithCanonicalMapping.replacingOccurrences(of: "\u{00A0}", with: " ")
        let generic = ["out of office", "nejsem v práci", "mimo kancelář", "ooo"].contains(plain.lowercased().trimmingCharacters(in: .whitespaces))
        VStack(alignment: .leading, spacing: 1) {
            Label("Mimo kancelář", systemImage: "airplane").font(.system(size: 11, weight: .semibold))
            if !generic, height >= 34 { Text(title).font(.system(size: 11)).lineLimit(1) }
            if height >= (generic ? 34 : 48) { Text("\(CM.clock(start))–\(CM.clock(end))").font(.system(size: 11)).opacity(0.85) }
        }
        .foregroundStyle(Theme.sec)
        .padding(.horizontal, 7).padding(.vertical, 3)
        .frame(width: width - 1, height: height, alignment: .topLeading)
        .background {
            Canvas { ctx, size in
                ctx.fill(Path(CGRect(origin: .zero, size: size)), with: .color(Theme.away))
                var x: CGFloat = -size.height
                while x < size.width {
                    ctx.stroke(Path { $0.move(to: CGPoint(x: x, y: size.height)); $0.addLine(to: CGPoint(x: x + size.height, y: 0)) },
                               with: .color(Color.black.opacity(0.045)), lineWidth: 1)
                    x += 7
                }
            }
        }
        .clipped()
        .offset(x: 1, y: CGFloat(top - gridStart) / 60 * hour + 1)
        .allowsHitTesting(false)
    }
}

/// One block in a day column, with the popover that opens on click.
private struct Block<Popover: View>: View {
    enum Style { case event, suggestion, draft }
    @Environment(AppModel.self) private var model
    let id: String
    let start: Int
    let end: Int
    let hour: CGFloat
    let title: String
    let color: Color
    let style: Style
    var kind: CalendarEvent.Kind = .event
    /// Where in the column the block sits when it shares the time with others.
    var x: CGFloat = 0
    var width: CGFloat
    var warn = false
    @ViewBuilder var popover: () -> Popover

    var body: some View {
        let cal = model.calendar
        let top = max(start, cal.gridStart), bottom = min(max(end, top + 15), cal.gridEnd)
        let height = max(18, CGFloat(bottom - top) / 60 * hour - 2)
        let selected = cal.selected == id
        let shape = RoundedRectangle(cornerRadius: 6)
        let focus = kind == .focusTime && style == .event
        let foreground: Color = selected ? .white : style == .event ? color.mix(with: .black, by: 0.38) : Theme.accentText
        let narrow = width < 70
        VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: 4) {
                if style == .event, let symbol = CalendarView.symbol(kind), !narrow { Image(systemName: symbol).font(.system(size: 10.5, weight: .semibold)) }
                Text((style == .suggestion ? "✦ " : "") + title).font(.system(size: 12, weight: .semibold))
                    .lineLimit(height >= 38 ? 2 : 1)
            }
            .padding(.trailing, warn ? 11 : 0)
            if height >= 56, !narrow { Text("\(CM.clock(start))–\(CM.clock(end))").font(.system(size: 11)).opacity(0.85) }
        }
        .foregroundStyle(foreground)
        .padding(.horizontal, narrow ? 4 : 7).padding(.vertical, 3)
        .frame(width: max(12, width - 7), height: height, alignment: .topLeading)
        .background {
            if selected { shape.fill(style == .event ? color : Theme.accent) }
            else if focus {
                // Focus time is held for oneself: a lighter fill with fine diagonal lines.
                shape.fill(Color.white).overlay(shape.fill(color.opacity(0.08))).overlay {
                    Canvas { ctx, size in
                        var x: CGFloat = -size.height
                        while x < size.width {
                            ctx.stroke(Path { $0.move(to: CGPoint(x: x, y: size.height)); $0.addLine(to: CGPoint(x: x + size.height, y: 0)) },
                                       with: .color(color.opacity(0.16)), lineWidth: 1)
                            x += 6
                        }
                    }
                }
                .overlay(shape.strokeBorder(color.opacity(0.35), lineWidth: 1))
            }
            else if style == .event { shape.fill(Color.white).overlay(shape.fill(color.opacity(0.17))) }
            else if style == .draft { shape.fill(Color.white).overlay(shape.fill(Theme.accent.opacity(0.2))) }
            else { shape.fill(Color(hex: 0xF4F8FF)).overlay(shape.strokeBorder(Theme.accent.opacity(0.65), style: StrokeStyle(lineWidth: 1.5, dash: [4, 3]))) }
        }
        .overlay(alignment: .topTrailing) {
            if warn, !selected {
                Circle().fill(Theme.warn).frame(width: 7, height: 7).overlay(Circle().stroke(.white, lineWidth: 2)).padding(.top, 7).padding(.trailing, 6)
            }
        }
        .clipShape(shape)
        .contentShape(shape)
        .onTapGesture { if style != .draft { cal.draft = nil; cal.selected = selected ? nil : id } }
        .popover(isPresented: Binding(
            get: { style == .draft ? cal.draft != nil && !cal.dragging : cal.selected == id },
            set: { shown in if !shown { if style == .draft { if !cal.dragging { cal.draft = nil } } else if cal.selected == id { cal.selected = nil } } }
        ), arrowEdge: .trailing) {
            popover().environment(model).font(.system(size: 13)).foregroundStyle(Theme.text).tint(Theme.accent).preferredColorScheme(.light)
        }
        .offset(x: x + 3, y: CGFloat(top - cal.gridStart) / 60 * hour + 1)
        .allowsHitTesting(style != .draft)
    }
}

private struct SuggestionPopover: View {
    @Environment(AppModel.self) private var model
    let suggestion: Suggestion

    var body: some View {
        let cal = model.calendar
        VStack(alignment: .leading, spacing: 0) {
            Text(suggestion.title).font(.system(size: 15, weight: .semibold))
            Text("\(cal.dayLabel(suggestion.day)), \(CM.clock(suggestion.start))–\(CM.clock(suggestion.end))").font(.system(size: 12.5)).foregroundStyle(Theme.sec).padding(.top, 3)
            Text("Claude navrhuje").font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.accentText).padding(.top, 9)
            Text(suggestion.why).lineSpacing(2).fixedSize(horizontal: false, vertical: true).padding(.top, 2)
            HStack(spacing: 8) {
                Button(suggestion.button) {
                    if case .confirmThread(let subject) = suggestion.action { model.confirmThread(subject: subject); cal.selected = nil }
                    else { withAnimation(.snappy) { cal.accept(suggestion) } }
                }.buttonStyle(PillButtonStyle(small: true))
                Button("Zahodit") { cal.settled.insert(suggestion.id); cal.selected = nil }.buttonStyle(PillButtonStyle(prominent: false, small: true))
            }
            .padding(.top, 12)
        }
        .padding(16).frame(width: 300, alignment: .leading)
    }
}

/// Bar content in calendar mode: Nová událost and the add field with dictation on the left, where the mail bar has
/// Nová zpráva and the search, then the week and what Claude suggests.
struct CalendarBar: View {
    @Environment(AppModel.self) private var model
    @FocusState private var focused: Bool
    /// Width of the whole bar; a narrow one drops the words on the button and the line about suggestions.
    let width: CGFloat

    var body: some View {
        @Bindable var cal = model.calendar
        let dictation = model.dictation
        let count = cal.suggestions(waiting: model.waitingSubjects).count + cal.pendingInvitations
        BarPrimaryButton(title: "Nová událost", symbol: "plus", words: width >= 900) {
            let day = cal.isThisWeek ? min(max(cal.today, 0), cal.dayCount - 1) : 0
            let start = cal.firstFree(day: day, duration: 60, from: cal.isThisWeek ? cal.nowMinutes : 9 * 60) ?? 12 * 60
            cal.newDraft(day: day, start: start, end: start + 60, account: model.defaultAccount)
        }
        .help("Nová událost")
        HStack(spacing: 4) {
            TextField(dictation.isListening ? "Poslouchám…" : "Řekni nebo napiš: v pátek ve 2 meeting s Petrem", text: $cal.addText)
                .textFieldStyle(.plain).focused($focused)
                .onSubmit { submit() }
            Button {
                focused = true
                dictation.toggle(onText: { cal.addText = $0 }, onFinish: { cal.interpret(fallback: model.defaultAccount) })
            } label: {
                Image(systemName: dictation.isListening ? "mic.fill" : "mic").font(.system(size: 13))
                    .foregroundStyle(dictation.isListening ? Color.white : Color(hex: 0x48484A))
                    .frame(width: 24, height: 24)
                    .background(dictation.isListening ? Color(hex: 0xFF3B30) : .clear, in: Circle())
            }
            .buttonStyle(.plain).help("Nadiktovat událost")
        }
        .padding(.leading, 11).padding(.trailing, 4).frame(minWidth: 150, idealWidth: 320, maxWidth: 320).frame(height: 32)
        .background(focused ? Color.white : Color.black.opacity(0.055), in: RoundedRectangle(cornerRadius: 8))
        .overlay { if focused { RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.accent, lineWidth: 1) } }
        HStack(spacing: 0) {
            Button { cal.showWeek(-1) } label: { Image(systemName: "chevron.left") }.buttonStyle(IconButtonStyle()).help("Předchozí týden")
            Button("Dnes") { cal.showWeek(0) }.buttonStyle(PillButtonStyle(prominent: false, small: true)).disabled(cal.isThisWeek)
            Button { cal.showWeek(1) } label: { Image(systemName: "chevron.right") }.buttonStyle(IconButtonStyle()).help("Další týden")
        }
        Text(cal.weekTitle).font(.system(size: 15, weight: .semibold)).lineLimit(1).fixedSize()
        if let gone = cal.lastDeleted {
            HStack(spacing: 6) {
                Text("Smazáno: \(gone.title)").lineLimit(1)
                Button("Vrátit") { cal.restoreDeleted() }.buttonStyle(.plain).foregroundStyle(Theme.accent).fontWeight(.semibold)
            }
            .font(.system(size: 12.5)).foregroundStyle(Theme.sec)
        } else if count > 0, width >= 1000 {
            // Shown only when Claude has something; a week that fits needs no line.
            HStack(spacing: 6) {
                RoundedRectangle(cornerRadius: 3).strokeBorder(Theme.accent.opacity(0.65), style: StrokeStyle(lineWidth: 1.5, dash: [3, 2])).frame(width: 15, height: 10)
                Text(plural(count, "návrh", "návrhy", "návrhů") + " od Clauda").lineLimit(1)
            }
            .font(.system(size: 12.5)).foregroundStyle(Theme.sec).layoutPriority(-1)
        }
        Spacer(minLength: 0)
    }

    /// Enter: let Claude read the sentence first when a key is set; the second Enter adds what the card shows.
    private func submit() {
        let cal = model.calendar
        if Keychain.apiKey != nil, cal.claudeOffer == nil, !cal.interpreting { cal.interpret(fallback: model.defaultAccount); return }
        if let offer = cal.offer(fallback: model.defaultAccount) { withAnimation(.snappy) { cal.add(offer) } }
    }
}

/// The event a sentence would create, shown for confirmation before anything is added.
private struct OfferCard: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let cal = model.calendar
        let problem = model.dictation.problem.isEmpty ? cal.problem : model.dictation.problem
        if let offer = cal.offer(fallback: model.defaultAccount) {
            let e = offer.event
            VStack(alignment: .leading, spacing: 0) {
                Text(cal.interpreting ? "Claude čte větu…" : offer.byClaude ? "Claude navrhuje" : "Návrh události")
                    .font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.accentText)
                Text(e.title.isEmpty ? "Nová událost" : e.title).font(.system(size: 15, weight: .semibold)).fixedSize(horizontal: false, vertical: true).padding(.top, 2)
                Text("\(cal.when(e)), kalendář \(cal.account(e.accountId)?.name ?? "")\(offer.slotChosen ? ", první volné místo" : "")")
                    .font(.system(size: 12.5)).foregroundStyle(Theme.sec).padding(.top, 3)
                if !e.attendees.isEmpty || e.video == "meet" || !e.location.isEmpty {
                    VStack(alignment: .leading, spacing: 5) {
                        ForEach(e.attendees, id: \.self) { a in
                            HStack(spacing: 6) {
                                Image(systemName: "person").font(.system(size: 11)).foregroundStyle(Theme.sec).frame(width: 14)
                                Text(a.name)
                                if let others = offer.alternatives[a.name] {
                                    Text("nebo \(others.map(\.name).joined(separator: ", "))?").foregroundStyle(Theme.warnText)
                                } else if a.email.isEmpty {
                                    Text("není v kontaktech").foregroundStyle(Theme.warnText)
                                }
                            }
                        }
                        if !e.location.isEmpty { Label(e.location, systemImage: "mappin").labelStyle(RowLabel()) }
                        if e.video == "meet" { Label("Google Meet", systemImage: "video").labelStyle(RowLabel()) }
                    }
                    .font(.system(size: 12.5)).padding(.top, 8)
                }
                if !offer.question.isEmpty { Text(offer.question).font(.system(size: 12.5)).foregroundStyle(Theme.warnText).fixedSize(horizontal: false, vertical: true).padding(.top, 8) }
                if let conflict = offer.conflict {
                    Text("Kryje se s: \(conflict)." + (offer.freeAt.map { " Volno je v \(CM.clock($0))." } ?? ""))
                        .font(.system(size: 12.5)).foregroundStyle(Theme.warnText).fixedSize(horizontal: false, vertical: true).padding(.top, 6)
                }
                if !problem.isEmpty { Text(problem).font(.system(size: 12)).foregroundStyle(Theme.warnText).fixedSize(horizontal: false, vertical: true).padding(.top, 6) }
                HStack(spacing: 8) {
                    Button { withAnimation(.snappy) { cal.add(offer) } } label: {
                        HStack(spacing: 6) { Text("Přidat"); Image(systemName: "return").font(.system(size: 9, weight: .semibold)).opacity(0.75) }
                    }.buttonStyle(PillButtonStyle(small: true))
                    if offer.conflict != nil, let free = offer.freeAt {
                        Button("Dát na \(CM.clock(free))") { withAnimation(.snappy) { cal.add(offer, at: free) } }.buttonStyle(PillButtonStyle(prominent: false, small: true))
                    }
                    Button("Upravit") { cal.addText = ""; cal.selected = nil; cal.draft = e }.buttonStyle(PillButtonStyle(prominent: false, small: true))
                }
                .padding(.top, 11)
            }
            .padding(.horizontal, 14).padding(.vertical, 12)
            .frame(width: 360, alignment: .leading)
            .background(.white, in: RoundedRectangle(cornerRadius: 12))
            .shadow(color: .black.opacity(0.2), radius: 18, y: 8)
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.black.opacity(0.12), lineWidth: 0.5))
        } else if !problem.isEmpty {
            Text(problem).font(.system(size: 12.5)).foregroundStyle(Theme.warnText).padding(12).frame(width: 360, alignment: .leading)
                .background(.white, in: RoundedRectangle(cornerRadius: 12)).shadow(color: .black.opacity(0.2), radius: 18, y: 8)
        }
    }
}

struct RowLabel: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 6) {
            configuration.icon.font(.system(size: 11)).foregroundStyle(Theme.sec).frame(width: 14)
            configuration.title
        }
    }
}

/// Sidebar in calendar mode: a month to jump around in, what deserves attention this week, and which calendars are shown.
struct CalendarSidebar: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let cal = model.calendar
        let calendar = Calendar(identifier: .iso8601)
        // The month follows the week on screen (its Thursday decides which month a split week belongs to).
        let anchor = cal.date(3)
        let first = calendar.date(from: calendar.dateComponents([.year, .month], from: anchor)) ?? anchor
        let offset = (calendar.component(.weekday, from: first) + 5) % 7
        let days = calendar.range(of: .day, in: .month, for: first)?.count ?? 30
        let todayStart = calendar.startOfDay(for: Date())
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 2) {
                Text(first.formatted(Date.FormatStyle(locale: Theme.cs).month(.wide).year()).capitalized(with: Theme.cs)).font(.system(size: 13, weight: .semibold))
                Spacer()
                Button { if let d = calendar.date(byAdding: .month, value: -1, to: first) { cal.show(d) } } label: { Image(systemName: "chevron.left").font(.system(size: 10, weight: .semibold)).frame(width: 20, height: 20).contentShape(Rectangle()) }
                    .buttonStyle(.plain).foregroundStyle(Theme.sec).help("Předchozí měsíc")
                Button { if let d = calendar.date(byAdding: .month, value: 1, to: first) { cal.show(d) } } label: { Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold)).frame(width: 20, height: 20).contentShape(Rectangle()) }
                    .buttonStyle(.plain).foregroundStyle(Theme.sec).help("Další měsíc")
            }
            .padding(.horizontal, 8).padding(.bottom, 6)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 0), count: 7), spacing: 2) {
                ForEach(["Po", "Út", "St", "Čt", "Pá", "So", "Ne"], id: \.self) { Text($0).font(.system(size: 11)).foregroundStyle(Theme.ter).frame(height: 18) }
                ForEach(0..<(offset + days), id: \.self) { i in
                    if i < offset { Color.clear.frame(height: 22) } else {
                        let date = calendar.date(byAdding: .day, value: i - offset, to: first) ?? first
                        let isToday = date == todayStart
                        let inWeek = date >= cal.monday && date < cal.date(7)
                        Button { cal.show(date) } label: {
                            Text("\(i - offset + 1)").font(.system(size: 11, weight: isToday ? .semibold : .regular))
                                .foregroundStyle(isToday ? Color.white : Theme.text)
                                .frame(maxWidth: .infinity, minHeight: 22)
                                .background { if isToday { Circle().fill(Color(hex: 0xFF3B30)) } else if inWeek { Color.black.opacity(0.06) } }
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .padding(.horizontal, 6)

            let insights = cal.insights(waiting: model.waitingSubjects)
            if !insights.isEmpty {
                Text("Stojí za pozornost").font(.system(size: 11.5, weight: .semibold)).foregroundStyle(Theme.sec).padding(.horizontal, 8).padding(.top, 18).padding(.bottom, 4)
                ForEach(insights) { insight in
                    Button { if let t = insight.target { cal.draft = nil; cal.selected = t } } label: {
                        HStack(alignment: .firstTextBaseline, spacing: 7) {
                            Circle().fill(insight.kind == .note ? Theme.ter : insight.kind == .invitation ? Theme.accent : Theme.warn).frame(width: 6, height: 6).offset(y: -1.5)
                            Text(insight.text).font(.system(size: 12.5)).lineSpacing(1.5).multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 8).padding(.vertical, 4).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).disabled(insight.target == nil)
                }
            }

            Text("Kalendáře").font(.system(size: 11.5, weight: .semibold)).foregroundStyle(Theme.sec).padding(.horizontal, 8).padding(.top, 18).padding(.bottom, 6)
            ForEach(model.accounts.filter { model.accountId == nil || $0.id == model.accountId }) { account in
                let id = account.id ?? 0
                let on = !cal.hiddenAccounts.contains(id)
                Button { if on { cal.hiddenAccounts.insert(id) } else { cal.hiddenAccounts.remove(id) } } label: {
                    HStack(spacing: 8) {
                        Image(systemName: on ? "checkmark.circle.fill" : "circle").font(.system(size: 14)).foregroundStyle(Color(css: account.color))
                        Text(account.name).lineLimit(1)
                        Spacer()
                    }
                    .padding(.horizontal, 8).frame(height: 28).contentShape(Rectangle())
                }.buttonStyle(.plain)
            }
            Button { withAnimation(.snappy) { cal.showWeekend.toggle() } } label: {
                HStack(spacing: 8) {
                    Image(systemName: cal.showWeekend ? "checkmark.circle.fill" : "circle").font(.system(size: 14)).foregroundStyle(Theme.sec)
                    Text("Ukazovat víkend").lineLimit(1)
                    Spacer()
                }
                .padding(.horizontal, 8).frame(height: 28).contentShape(Rectangle())
            }.buttonStyle(.plain).padding(.top, 6)
        }
    }
}
