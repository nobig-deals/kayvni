import Foundation
import NodCore

/// Brings a Gmail mailbox into the store: first the recent months, then only what changed since.
public struct GmailSync: Sendable {
    /// Saved in `account.syncState`.
    public struct State: Codable, Sendable, Equatable {
        public var historyId: String?
        public init(historyId: String? = nil) { self.historyId = historyId }
    }

    public struct Progress: Sendable, Equatable {
        public var done: Int
        public var total: Int
        public init(done: Int, total: Int) { self.done = done; self.total = total }
    }

    public let api: GmailAPI
    public let store: Store
    public let accountId: Int64
    public let ownAddress: String
    /// How far back the first sync reads.
    public var days = 60
    /// Only mail this recent goes to Claude; older mail is stored and searchable.
    public var triageDays = 14
    public var parallel = 8

    public init(api: GmailAPI, store: Store, accountId: Int64, ownAddress: String) {
        self.api = api; self.store = store; self.accountId = accountId; self.ownAddress = ownAddress
    }

    /// Syncs and returns how many messages were new.
    @discardableResult
    public func run(progress: @escaping @Sendable (Progress) -> Void = { _ in }) async throws -> Int {
        let saved = try store.account(accountId)?.syncState.flatMap { try? JSONDecoder().decode(State.self, from: $0) } ?? State()
        if let historyId = saved.historyId {
            do { return try await incremental(since: historyId) }
            catch GoogleError.historyExpired {}
        }
        return try await initial(progress: progress)
    }

    func initial(progress: @escaping @Sendable (Progress) -> Void) async throws -> Int {
        // The history id is taken first, so anything that arrives during the long first read is caught next time.
        let profile = try await api.profile()
        var ids: [String] = []
        var token: String?
        repeat {
            let page = try await api.messageIds(query: "newer_than:\(days)d", pageToken: token)
            ids += page.ids
            token = page.next
        } while token != nil
        // Gmail lists newest first, so the inbox fills from the top. Messages kept by an earlier, interrupted
        // read are skipped: Gmail allows about 90 full messages a minute, and starting over would waste them.
        let known = try store.providerIds(accountId: accountId)
        let missing = ids.filter { !known.contains($0) }
        var inserted = 0, done = ids.count - missing.count
        progress(Progress(done: done, total: ids.count))
        for chunk in missing.chunked(30) {
            inserted += try await fetchAndApply(Array(chunk))
            done += chunk.count
            progress(Progress(done: done, total: ids.count))
        }
        try save(State(historyId: profile.historyId))
        return inserted
    }

    func incremental(since historyId: String) async throws -> Int {
        var ids: [String] = [], seen = Set<String>()
        var latest = historyId
        var token: String?
        repeat {
            let page = try await api.history(since: historyId, pageToken: token)
            for record in page.history ?? [] {
                for item in (record.messagesAdded ?? []) + (record.labelsAdded ?? []) + (record.labelsRemoved ?? []) where seen.insert(item.message.id).inserted {
                    ids.append(item.message.id)
                }
            }
            latest = page.historyId ?? latest
            token = page.nextPageToken
        } while token != nil
        var inserted = 0
        for chunk in ids.chunked(100) { inserted += try await fetchAndApply(Array(chunk)) }
        try save(State(historyId: latest))
        return inserted
    }

    /// Stores messages and mirrors Trash and Spam onto their threads.
    func apply(_ messages: [GmailMessage]) throws -> Int {
        let since = Int64(Date().timeIntervalSince1970) - Int64(triageDays) * 86_400
        let batch = messages.compactMap { GmailMapper.incoming($0, accountId: accountId, ownAddress: ownAddress) }
        let result = try store.ingest(batch, triageSince: since)
        for m in messages {
            guard let threadId = try store.thread(accountId: accountId, providerThreadId: m.threadId) else { continue }
            if m.labels.contains("TRASH") {
                try store.setTrashed(threadId, true)
            } else if m.labels.contains("SPAM") {
                try store.setCategory(threadId, .spam, byUser: false)
            } else if try store.thread(threadId)?.trashed == true {
                try store.setTrashed(threadId, false)
            }
        }
        return result.inserted
    }

    /// Fetches and stores the messages. What arrived is stored even when one of them fails, so the next round
    /// doesn't fetch it again; the failure is thrown afterwards.
    func fetchAndApply(_ ids: [String]) async throws -> Int {
        let (messages, failure) = await fetch(ids)
        let inserted = try apply(messages)
        if let failure { throw failure }
        return inserted
    }

    func fetch(_ ids: [String]) async -> (messages: [GmailMessage], failure: Error?) {
        await withTaskGroup(of: Result<GmailMessage?, Error>.self) { group in
            var pending = ids.makeIterator()
            var failure: Error?
            func next() {
                // After a failure the remaining ids wait for the next round.
                guard failure == nil, let id = pending.next() else { return }
                group.addTask { do { return .success(try await api.message(id)) } catch { return .failure(error) } }
            }
            for _ in 0..<parallel { next() }
            var out: [GmailMessage] = []
            while let result = await group.next() {
                switch result {
                case .success(let message): if let message { out.append(message) }
                case .failure(let error): failure = failure ?? error
                }
                next()
            }
            return (out, failure)
        }
    }

    func save(_ state: State) throws {
        try store.setSyncState(try JSONEncoder().encode(state), accountId: accountId)
    }
}
