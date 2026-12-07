import NodCore
import SwiftUI

extension AppModel {
    /// The owner does not answer this conversation's sender by mail, as with a notification address. With
    /// `wholeDomain` the rule covers every address of the sender's domain, unless that is a shared mail domain,
    /// where each address is another person.
    func stopReplies(_ threadId: Int64, wholeDomain: Bool) {
        guard let sender = try? store.lastSender(threadId) else { return }
        let rule = (wholeDomain ? Store.ownDomain(of: sender.address) : nil) ?? sender.address.lowercased()
        guard let taken = try? store.setNoReply(rule, true) else { return }
        reload()
        undo = Undo(message: "Na poštu z \(rule) už Claude odpovědi nenavrhuje", revert: { [store] in
            try? store.setNoReply(rule, false)
            for record in taken { try? store.saveTriage(record) }
        }, threadId: threadId)
    }
}

/// The two rules to choose from: this address, or everything from the sender's domain.
/// With the address known the buttons name it; a shared mail domain offers the address only.
struct NoReplyChoices: View {
    @Environment(AppModel.self) private var model
    let threadId: Int64
    var address: String?

    var body: some View {
        if let address {
            Button("Na poštu z \(address.lowercased())") { model.stopReplies(threadId, wholeDomain: false) }
            if let domain = Store.ownDomain(of: address) {
                Button("Na všechnu poštu z \(domain)") { model.stopReplies(threadId, wholeDomain: true) }
            }
        } else {
            Button("Na poštu od tohoto odesílatele") { model.stopReplies(threadId, wholeDomain: false) }
            Button("Na všechnu poštu z jeho domény") { model.stopReplies(threadId, wholeDomain: true) }
        }
    }
}
