import NodCore
import SwiftUI

/// The invitation a conversation carries, with the event it is about and what it would clash with.
struct InviteCard {
    var invite: Invite
    /// The event in the owner's calendar; nil while the calendar has not brought it, or once it is gone.
    var event: CalendarEvent?
    var clashes: [CalendarEvent] = []

    var start: Int64 { event?.start ?? invite.start }
    var end: Int64 { event?.end ?? invite.end }
    var allDay: Bool { event?.allDay ?? invite.allDay }
}

extension AppModel {
    func inviteCard(forThread id: Int64, accountId: Int64) -> InviteCard? {
        guard let invite = try? store.invite(forThread: id) else { return nil }
        var card = InviteCard(invite: invite, event: (try? store.event(icalUID: invite.uid, accountId: accountId)) ?? nil)
        if !invite.isCancelled, !card.allDay {
            card.clashes = ((try? store.events(from: card.start, to: card.end)) ?? [])
                // An event the owner added from this very conversation is the invitation's own copy, not a clash.
                .filter { $0.id != card.event?.id && $0.threadId != id && $0.kind.takesTime && !$0.allDay }
        }
        return card
    }

    /// Answers the invitation: "accepted", "tentative" or "declined". The calendar shows it at once and Google
    /// tells the organizer; a refusal from Google puts the old answer back and says why.
    func answer(_ card: InviteCard, _ response: String, threadId: Int64) {
        guard let event = card.event, let id = event.id, event.myResponse != response else { return }
        let before = event.myResponse
        try? store.setMyResponse(id, response)
        calendar.reload()
        loadDetail()
        let said = switch response {
        case "accepted": "Pozvánka přijata"
        case "tentative": "Odpovězeno: možná"
        default: "Pozvánka odmítnuta"
        }
        let isGoogle = accounts.first { $0.id == event.accountId }?.kind == "gmail"
        var notice = Undo(message: isGoogle ? "\(said)." : "\(said). Ukázkový účet nic neodesílá.")
        if detail?.row.id == threadId, detail?.row.state != .done {
            notice.follow = (title: "Označit jako vyřízené", action: { [weak self] in self?.move(threadId, to: .done) })
        }
        undo = notice
        guard isGoogle else { return }
        Task {
            do {
                try await google.respond(event, response)
            } catch {
                try? store.setMyResponse(id, before)
                calendar.reload()
                loadDetail()
                undo = Undo(message: "Odpověď na pozvánku se neodeslala: \(error.localizedDescription)", life: 15)
            }
        }
    }
}

/// The invitation above its mail: when and where, who invites, what it clashes with, and the answer.
struct InvitePanel: View {
    @Environment(AppModel.self) private var model
    let threadId: Int64
    let card: InviteCard

    var body: some View {
        let invite = card.invite
        VStack(alignment: .leading, spacing: 0) {
            Label(invite.isCancelled ? "Zrušená událost" : "Pozvánka", systemImage: invite.isCancelled ? "calendar.badge.minus" : "calendar.badge.plus")
                .font(.system(size: 13, weight: .semibold)).foregroundStyle(invite.isCancelled ? Theme.sec : Theme.accentText)
            HStack(spacing: 12) {
                DateTile(timestamp: card.start)
                VStack(alignment: .leading, spacing: 2) {
                    Text(card.event?.title ?? invite.title).font(.system(size: 14, weight: .semibold)).strikethrough(invite.isCancelled)
                    Text(place).font(.system(size: 12.5)).foregroundStyle(Theme.sec)
                    if !people.isEmpty { Text(people).font(.system(size: 12.5)).foregroundStyle(Theme.sec) }
                }
                Spacer()
            }
            .padding(10)
            .background(.white, in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.black.opacity(0.09), lineWidth: 0.5))
            .padding(.top, 10)

            if !card.clashes.isEmpty {
                Label("Kryje se s: " + card.clashes.prefix(3).map { "\($0.title) (\(clock($0.start))–\(clock($0.end)))" }.joined(separator: ", "),
                      systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 12.5)).foregroundStyle(Theme.warnText).fixedSize(horizontal: false, vertical: true).padding(.top, 10)
            }

            if invite.isCancelled {
                Text("Pořadatel událost zrušil.").font(.system(size: 12.5)).foregroundStyle(Theme.sec).padding(.top, 10)
            } else if let event = card.event {
                HStack(spacing: 8) {
                    if card.end > Int64(Date().timeIntervalSince1970) {
                        answer("Přijmout", "accepted", event)
                        answer("Možná", "tentative", event)
                        answer("Odmítnout", "declined", event)
                    } else {
                        Text("Událost už proběhla.").font(.system(size: 12.5)).foregroundStyle(Theme.sec)
                    }
                    Spacer()
                    if let link = event.videoURL.flatMap(URL.init(string:)) {
                        Link("Připojit se", destination: link).font(.system(size: 12.5)).foregroundStyle(Theme.accentText)
                    }
                    if event.myResponse != "declined" {
                        Button("Ukázat v kalendáři") { model.openEvent(event) }.buttonStyle(.plain).font(.system(size: 12.5)).foregroundStyle(Theme.accentText)
                    }
                }
                .padding(.top, 12)
            } else {
                Text("V kalendáři ji zatím nevidím. Odpovědět půjde, až ji kalendář načte.")
                    .font(.system(size: 12.5)).foregroundStyle(Theme.sec).padding(.top, 10)
            }
        }
        .padding(.horizontal, 18).padding(.vertical, 14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.black.opacity(0.04), in: RoundedRectangle(cornerRadius: 14))
    }

    /// One of the three answers; the one given stays marked, and another click changes it.
    private func answer(_ title: String, _ response: String, _ event: CalendarEvent) -> some View {
        let chosen = event.myResponse == response
        return Button { model.answer(card, response, threadId: threadId) } label: {
            HStack(spacing: 5) {
                if chosen { Image(systemName: "checkmark").font(.system(size: 11, weight: .bold)) }
                Text(title)
            }
        }
        .buttonStyle(PillButtonStyle(prominent: chosen))
    }

    private var place: String {
        let when = card.allDay
            ? Date(timeIntervalSince1970: TimeInterval(card.start)).formatted(Date.FormatStyle(locale: Theme.cs).weekday(.wide).day().month(.defaultDigits)) + ", celý den"
            : EventCard.when((card.start, card.end))
        let location = card.event?.location ?? card.invite.location
        return location.isEmpty ? when : "\(when), \(location)"
    }

    /// "Pořádá Jana Malá. 3 pozvaní, 1 přijal."
    private var people: String {
        let invite = card.invite
        var parts: [String] = []
        let organizer = invite.organizerName.isEmpty ? invite.organizerEmail : invite.organizerName
        if !organizer.isEmpty { parts.append("Pořádá \(organizer).") }
        let invited = card.event.map { $0.attendees.count + 1 } ?? invite.attendees
        if invited > 1 {
            var line = plural(invited, "pozvaný", "pozvaní", "pozvaných")
            if let event = card.event {
                let accepted = event.attendees.filter { $0.response == "accepted" }.count + (event.myResponse == "accepted" ? 1 : 0)
                line += ", \(accepted == 1 ? "1 přijal" : "\(accepted) přijali")"
            }
            parts.append(line + ".")
        }
        return parts.joined(separator: " ")
    }

    private func clock(_ timestamp: Int64) -> String {
        Date(timeIntervalSince1970: TimeInterval(timestamp)).formatted(Date.FormatStyle(date: .omitted, time: .shortened, locale: Theme.cs))
    }
}
