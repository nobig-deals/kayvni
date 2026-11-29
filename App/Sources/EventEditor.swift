@preconcurrency import MapKit
import NodCore
import SwiftUI

/// Everything about one event: when, where (with a map), who is invited, the video call, notes, delete.
/// An existing event saves as it is edited; a new one is added with the button.
struct EventEditor: View {
    @Environment(AppModel.self) private var model
    @State var event: CalendarEvent
    let isNew: Bool
    let warn: Bool
    @State private var person = ""
    @State private var locating = false
    @State private var confirmDelete = false
    @FocusState private var titleFocused: Bool

    var body: some View {
        // Shown whole when it fits; scrolls only when the event has more in it than the screen allows.
        ViewThatFits(in: .vertical) {
            form
            ScrollView { form }
        }
        .frame(width: 340)
        .frame(maxHeight: 640)
        .onAppear { if isNew { titleFocused = true }; if event.latitude == nil, !event.location.isEmpty, !isNew { locate() } }
        .onChange(of: event) { _, new in
            if isNew { model.calendar.draft = new } else { model.calendar.save(new) }
        }
    }

    @ViewBuilder private var form: some View {
        let cal = model.calendar
        let extras = cal.extras(event)
        let notes = (extras.need.map { [warn ? $0.open : $0.done] } ?? []) + extras.context
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    TextField("Název události", text: $event.title, axis: .vertical)
                        .textFieldStyle(.plain).font(.system(size: 16, weight: .semibold)).focused($titleFocused)
                        .onSubmit { if isNew { add() } }
                    if !isNew {
                        Button { confirmDelete = true } label: { Image(systemName: "trash").font(.system(size: 13)).foregroundStyle(Color(hex: 0xD92D20)) }
                            .buttonStyle(.plain).help("Smazat událost")
                            .confirmationDialog("Smazat událost „\(event.title)“?", isPresented: $confirmDelete, titleVisibility: .visible) {
                                Button("Smazat", role: .destructive) { cal.delete(event) }.keyboardShortcut(.defaultAction)
                                Button("Zrušit", role: .cancel) {}
                            } message: {
                                Text(event.attendees.isEmpty ? "Událost zmizí z kalendáře." : "Událost zmizí z kalendáře. Pozvaným zatím nic neodejde, odesílání pozvánek ještě není hotové.")
                            }
                    }
                }

                if event.status == "tentative" {
                    section("Claude navrhuje přijmout", color: Theme.accentText)
                    Text("Pozvánka čeká na odpověď. V tu dobu máš volno.").fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 8) {
                        Button("Přijmout pozvánku") { event.status = "confirmed" }.buttonStyle(PillButtonStyle(small: true))
                        Button("Odmítnout") { cal.delete(event) }.buttonStyle(PillButtonStyle(prominent: false, small: true))
                    }.padding(.top, 8)
                } else if !notes.isEmpty {
                    section(warn ? extras.need?.label ?? "" : "Připraveno", color: warn ? Theme.warnText : Theme.okText)
                    ForEach(notes, id: \.self) { note in
                        Text(note.text).lineSpacing(2).fixedSize(horizontal: false, vertical: true).padding(.top, 2)
                        Text(note.source).font(.system(size: 11.5)).foregroundStyle(Theme.ter).padding(.bottom, 5)
                    }
                    if warn, let need = extras.need {
                        Button("Vyřešit v poště") {
                            cal.selected = nil; model.view = .mail; model.accountId = nil; model.box = .state(.me)
                            model.selection = model.rows.first { $0.subject == need.subject }?.id ?? model.selection
                        }.buttonStyle(PillButtonStyle(small: true)).padding(.top, 3)
                    }
                }

                section("Kdy")
                HStack(spacing: 6) {
                    DatePicker("", selection: date(\.start), displayedComponents: [.date, .hourAndMinute]).labelsHidden()
                    Text("až")
                    DatePicker("", selection: date(\.end), displayedComponents: [.hourAndMinute]).labelsHidden()
                }
                .datePickerStyle(.compact).environment(\.locale, Theme.cs)
                Choice(options: model.accounts.map { ($0.id ?? 0, String($0.name.split(separator: " ")[0])) }, selection: event.accountId) { event.accountId = $0 }.padding(.top, 8)

                section("Lidé")
                ForEach(event.attendees, id: \.self) { a in
                    HStack(spacing: 8) {
                        Text(initials(a.name)).font(.system(size: 10, weight: .semibold)).foregroundStyle(Theme.sec)
                            .frame(width: 22, height: 22).background(Color.black.opacity(0.07), in: Circle())
                        VStack(alignment: .leading, spacing: 0) {
                            Text(a.name)
                            if !a.email.isEmpty, a.email != a.name { Text(a.email).font(.system(size: 11.5)).foregroundStyle(Theme.sec) }
                        }
                        Spacer()
                        Button { event.attendees.removeAll { $0 == a } } label: { Image(systemName: "xmark").font(.system(size: 9, weight: .semibold)).foregroundStyle(Theme.ter) }
                            .buttonStyle(.plain).help("Odebrat")
                    }
                    .padding(.vertical, 3)
                }
                TextField("Pozvat: jméno nebo e-mail", text: $person).textFieldStyle(.plain)
                    .padding(.horizontal, 9).frame(height: 28).background(Color.black.opacity(0.055), in: RoundedRectangle(cornerRadius: 8))
                    .onSubmit { invite(suggestions.first.map { Attendee(name: $0.name, email: $0.email) }) }
                    .padding(.top, event.attendees.isEmpty ? 0 : 4)
                ForEach(suggestions, id: \.self) { c in
                    Button { invite(Attendee(name: c.name, email: c.email)) } label: {
                        HStack { Text(c.name); Text(c.email).foregroundStyle(Theme.sec).font(.system(size: 11.5)); Spacer() }
                            .padding(.horizontal, 9).padding(.vertical, 4).contentShape(Rectangle())
                    }.buttonStyle(.plain)
                }
                if !event.attendees.isEmpty {
                    Text("Pozvánky se rozešlou, až bude napojený účet.").font(.system(size: 11.5)).foregroundStyle(Theme.ter).padding(.top, 5)
                }

                section("Hovor")
                Toggle(isOn: Binding(get: { event.video == "meet" }, set: { event.video = $0 ? "meet" : "" })) {
                    Label("Google Meet", systemImage: "video").labelStyle(RowLabel())
                }
                .toggleStyle(.switch).controlSize(.small)
                if event.video == "meet" {
                    if let url = event.videoURL, let link = URL(string: url) {
                        Link("Připojit se", destination: link).font(.system(size: 12.5, weight: .semibold)).padding(.top, 4)
                    } else {
                        Text("Odkaz vznikne, až bude napojený Google účet.").font(.system(size: 11.5)).foregroundStyle(Theme.ter).padding(.top, 4)
                    }
                }

                section("Místo")
                TextField("Přidat místo nebo adresu", text: $event.location).textFieldStyle(.plain)
                    .padding(.horizontal, 9).frame(height: 28).background(Color.black.opacity(0.055), in: RoundedRectangle(cornerRadius: 8))
                    .onSubmit { locate() }
                    .onChange(of: event.location) { _, _ in event.latitude = nil; event.longitude = nil }
                if let lat = event.latitude, let lon = event.longitude {
                    let place = CLLocationCoordinate2D(latitude: lat, longitude: lon)
                    Map(initialPosition: .region(MKCoordinateRegion(center: place, latitudinalMeters: 700, longitudinalMeters: 700))) {
                        Marker(event.location, coordinate: place)
                    }
                    .id("\(lat),\(lon)")
                    .frame(height: 130).clipShape(RoundedRectangle(cornerRadius: 10)).padding(.top, 8)
                    Button("Otevřít v Mapách") {
                        let item = MKMapItem(location: CLLocation(latitude: lat, longitude: lon), address: nil)
                        item.name = event.location
                        item.openInMaps()
                    }.buttonStyle(.plain).foregroundStyle(Theme.accent).font(.system(size: 12.5)).padding(.top, 6)
                } else if !event.location.isEmpty {
                    Button(locating ? "Hledám…" : "Ukázat na mapě") { locate() }.buttonStyle(.plain)
                        .foregroundStyle(Theme.accent).font(.system(size: 12.5)).padding(.top, 6).disabled(locating)
                }

                section("Poznámka")
                TextField("Přidat poznámku", text: $event.notes, axis: .vertical).textFieldStyle(.plain).lineLimit(1...5)

                HStack(spacing: 8) {
                    if isNew {
                        Button { add() } label: {
                            HStack(spacing: 6) { Text("Přidat"); Image(systemName: "return").font(.system(size: 9, weight: .semibold)).opacity(0.75) }
                        }.buttonStyle(PillButtonStyle(small: true))
                        Button("Zrušit") { cal.draft = nil }.buttonStyle(PillButtonStyle(prominent: false, small: true))
                    }
                }
                .padding(.top, isNew ? 16 : 0)
            }
            .padding(16)
    }

    private var suggestions: [Contact] {
        let text = person.trimmingCharacters(in: .whitespaces)
        guard text.count >= 2 else { return [] }
        let taken = Set(event.attendees.map(\.email))
        return ((try? model.store.contacts(matching: text, limit: 5)) ?? []).filter { !taken.contains($0.email) }
    }

    private func invite(_ picked: Attendee?) {
        let text = person.trimmingCharacters(in: .whitespaces)
        if let picked { event.attendees.append(picked) }
        else if text.contains("@") { event.attendees.append(Attendee(name: text, email: text.lowercased())) }
        else if !text.isEmpty { event.attendees.append(Attendee(name: text)) }
        person = ""
    }

    private func add() {
        var offer = EventOffer(event: event)
        offer.event.title = event.title.trimmingCharacters(in: .whitespacesAndNewlines)
        withAnimation(.snappy) { model.calendar.add(offer) }
    }

    /// Looks the typed place up and remembers where it is, so the map can show it.
    private func locate() {
        let query = event.location.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty, !locating else { return }
        locating = true
        Task {
            let request = MKLocalSearch.Request()
            request.naturalLanguageQuery = query
            let found = try? await MKLocalSearch(request: request).start().mapItems.first?.location.coordinate
            locating = false
            guard let found, event.location.trimmingCharacters(in: .whitespaces) == query else { return }
            event.latitude = found.latitude
            event.longitude = found.longitude
        }
    }

    private func date(_ path: WritableKeyPath<CalendarEvent, Int64>) -> Binding<Date> {
        Binding(get: { Date(timeIntervalSince1970: TimeInterval(event[keyPath: path])) }, set: { new in
            let length = event.end - event.start
            if path == \CalendarEvent.start {
                event.start = Int64(new.timeIntervalSince1970); event.end = event.start + length
            } else {
                // The end picker only carries a time of day: keep it on the start's day, after the start.
                let cal = Calendar.current
                let t = cal.dateComponents([.hour, .minute], from: new)
                let day = cal.startOfDay(for: Date(timeIntervalSince1970: TimeInterval(event.start)))
                let end = Int64(day.timeIntervalSince1970) + Int64((t.hour ?? 0) * 3_600 + (t.minute ?? 0) * 60)
                event.end = max(end, event.start + 15 * 60)
            }
        })
    }

    private func initials(_ name: String) -> String { name.split(separator: " ").prefix(2).compactMap(\.first).map(String.init).joined().uppercased() }

    private func section(_ title: String, color: Color = Theme.sec) -> some View {
        Text(title).font(.system(size: 12, weight: .semibold)).foregroundStyle(color).padding(.top, 14).padding(.bottom, 5)
    }
}

/// A small segmented choice.
struct Choice<Value: Hashable>: View {
    let options: [(Value, String)]
    let selection: Value
    let pick: (Value) -> Void

    var body: some View {
        HStack(spacing: 0) {
            ForEach(options, id: \.0) { value, label in
                Button { pick(value) } label: {
                    Text(label).font(.system(size: 12, weight: value == selection ? .semibold : .regular))
                        .foregroundStyle(value == selection ? Theme.text : Theme.sec)
                        .padding(.horizontal, 10).frame(height: 22)
                        .background { if value == selection { RoundedRectangle(cornerRadius: 6).fill(.white).shadow(color: .black.opacity(0.14), radius: 1, y: 1) } }
                        .contentShape(Rectangle())
                }.buttonStyle(.plain)
            }
        }
        .padding(2)
        .background(Color.black.opacity(0.07), in: RoundedRectangle(cornerRadius: 8))
    }
}
