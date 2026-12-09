import AppKit
import NodCore
import NodSync
import SwiftUI

extension AppModel {
    private func listName(_ offer: UnsubscribeOffer) -> String { offer.name.isEmpty ? offer.address : offer.name }

    /// What unsubscribing will do, said before it is done: each list takes the request its own way.
    func unsubscribeExplanation(_ threadId: Int64) -> String {
        guard let offer = try? store.unsubscribeOffer(forThread: threadId), let row = try? store.thread(threadId) else { return "" }
        let host = offer.how.url.flatMap { URL(string: $0)?.host } ?? ""
        if offer.how.oneClick { return "Kayvni pošle žádost o odhlášení přímo na \(host). Nic dalšího není potřeba." }
        if let mail = offer.how.mailto.flatMap({ ListUnsubscribe.mail($0) }), let account = accounts.first(where: { $0.id == row.accountId }), account.kind == "gmail" {
            return "Kayvni pošle z adresy \(account.email) odhlašovací e-mail na \(mail.to). Najdeš ho v odeslané poště."
        }
        if !host.isEmpty { return "Otevře se odhlašovací stránka \(host) v prohlížeči, odhlášení dokončíš tam." }
        return "Ukázkový účet nic neodesílá."
    }

    /// Asks the mailing list of this conversation to stop: by a request the list takes by itself, by an e-mail from
    /// the owner's address, or on the list's page in the browser. Then offers to archive what the sender left in the inbox.
    func unsubscribe(_ threadId: Int64) {
        guard let offer = try? store.unsubscribeOffer(forThread: threadId), let row = try? store.thread(threadId) else { return }
        Task { await leave(offer, accountId: row.accountId) }
    }

    private func leave(_ offer: UnsubscribeOffer, accountId: Int64) async {
        guard let said = await request(offer, accountId: accountId) else { return }
        try? store.markUnsubscribed(offer.address)
        let left = (try? store.inboxThreads(fromSender: offer.address)) ?? []
        var notice = Undo(message: said)
        if !left.isEmpty {
            let title = left.count == 1 ? "Archivovat" : "Archivovat všech \(left.count) od nich"
            notice.follow = (title: title, action: { [weak self] in self?.archive(left) })
        }
        undo = notice
        loadDetail()
    }

    /// Makes the request the list's own way. Returns what to tell the owner, or nil when nothing was asked for
    /// (the notice then already says why).
    private func request(_ offer: UnsubscribeOffer, accountId: Int64) async -> String? {
        let who = listName(offer)
        let page = offer.how.url.flatMap { URL(string: $0) }
        if offer.how.oneClick, let page {
            if await Self.postOneClick(page) { return "Odhlášeno z rozesílky \(who)." }
            NSWorkspace.shared.open(page)
            return "Rozesílka \(who) žádost nepřijala. Otevřel jsem její odhlašovací stránku."
        }
        let isGoogle = accounts.first { $0.id == accountId }?.kind == "gmail"
        if isGoogle, let mail = offer.how.mailto.flatMap({ ListUnsubscribe.mail($0) }) {
            do {
                try await google.send(accountId: accountId, to: [mail.to], cc: [], subject: mail.subject, body: mail.body, replyTo: nil)
                return "Odhlašovací e-mail pro \(who) je odeslaný."
            } catch {
                undo = Undo(message: "Odhlášení se neodeslalo: \(error.localizedDescription)", life: 15)
                return nil
            }
        }
        if let page {
            NSWorkspace.shared.open(page)
            return "Otevřel jsem odhlašovací stránku rozesílky \(who)."
        }
        undo = Undo(message: "Ukázkový účet nic neodesílá.")
        return nil
    }

    /// The request of RFC 8058: a POST the list's server takes as the unsubscribe itself. No cookies, nothing kept.
    nonisolated static func postOneClick(_ url: URL) async -> Bool {
        var request = URLRequest(url: url, timeoutInterval: 20)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data("List-Unsubscribe=One-Click".utf8)
        guard let (_, response) = try? await URLSession(configuration: .ephemeral).data(for: request),
              let http = response as? HTTPURLResponse else { return false }
        return (200..<300).contains(http.statusCode)
    }

    /// Mail stored before the app read mailing-list headers gets them from Gmail when its conversation is opened.
    func scanIfNeeded(_ threadId: Int64) {
        Task {
            if await google.scan(threadId), selection == threadId { loadDetail() }
        }
    }
}

/// Above the messages of a conversation from a mailing list: the way out, or when the owner took it.
struct UnsubscribeLink: View {
    @Environment(AppModel.self) private var model
    let threadId: Int64
    let offer: UnsubscribeOffer

    var body: some View {
        if let at = offer.doneAt {
            Text("O odhlášení požádáno \(Date(timeIntervalSince1970: TimeInterval(at)).formatted(Date.FormatStyle(locale: Theme.cs).day().month(.defaultDigits)))")
                .foregroundStyle(Theme.ter)
        } else {
            Button("Odhlásit z rozesílky") { model.unsubscribeAsking = threadId }.buttonStyle(.plain).foregroundStyle(Theme.accentText)
                .help("Řekne rozesílce, ať už nepíše")
        }
    }
}
