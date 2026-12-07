import GRDB

/// Database schema. Every change is a new migration; released migrations are never edited.
enum Schema {
    static var migrator: DatabaseMigrator {
        var m = DatabaseMigrator()
        m.registerMigration("v1") { db in
            try db.execute(sql: """
            CREATE TABLE account(
              id INTEGER PRIMARY KEY,
              kind TEXT NOT NULL,
              email TEXT NOT NULL UNIQUE,
              name TEXT NOT NULL,
              color TEXT NOT NULL,
              syncState BLOB,
              createdAt INTEGER NOT NULL
            );

            -- One row per conversation. The list views read only this table,
            -- so it stays narrow and every list has an index that matches its order.
            CREATE TABLE thread(
              id INTEGER PRIMARY KEY,
              accountId INTEGER NOT NULL REFERENCES account(id) ON DELETE CASCADE,
              providerThreadId TEXT NOT NULL,
              subject TEXT NOT NULL DEFAULT '',
              snippet TEXT NOT NULL DEFAULT '',
              participants TEXT NOT NULL DEFAULT '',
              lastDate INTEGER NOT NULL DEFAULT 0,
              messageCount INTEGER NOT NULL DEFAULT 0,
              unreadCount INTEGER NOT NULL DEFAULT 0,
              inInbox INTEGER NOT NULL DEFAULT 1,
              state TEXT,
              topic TEXT,
              UNIQUE(accountId, providerThreadId)
            );
            CREATE INDEX thread_recent ON thread(lastDate DESC, id DESC);
            CREATE INDEX thread_account_recent ON thread(accountId, lastDate DESC, id DESC);
            CREATE INDEX thread_state ON thread(state, lastDate DESC, id DESC) WHERE state IS NOT NULL;
            CREATE INDEX thread_topic ON thread(topic, lastDate DESC, id DESC) WHERE topic IS NOT NULL;

            CREATE TABLE message(
              id INTEGER PRIMARY KEY,
              accountId INTEGER NOT NULL REFERENCES account(id) ON DELETE CASCADE,
              threadId INTEGER NOT NULL REFERENCES thread(id) ON DELETE CASCADE,
              providerId TEXT NOT NULL,
              messageIdHeader TEXT,
              date INTEGER NOT NULL,
              fromName TEXT NOT NULL DEFAULT '',
              fromAddr TEXT NOT NULL DEFAULT '',
              recipients TEXT NOT NULL DEFAULT '',
              subject TEXT NOT NULL DEFAULT '',
              snippet TEXT NOT NULL DEFAULT '',
              flags INTEGER NOT NULL DEFAULT 0,
              size INTEGER NOT NULL DEFAULT 0,
              UNIQUE(accountId, providerId)
            );
            CREATE INDEX message_thread ON message(threadId, date);

            -- Bodies live apart from the header rows so scans of `message` stay fast.
            CREATE TABLE message_body(
              messageId INTEGER PRIMARY KEY REFERENCES message(id) ON DELETE CASCADE,
              text TEXT NOT NULL,
              html BLOB
            );

            -- Full-text index. Contentless: the text is not stored a second time.
            -- remove_diacritics lets "nabidka" find "nabídka".
            CREATE VIRTUAL TABLE message_fts USING fts5(
              subject, sender, body,
              content='', contentless_delete=1,
              tokenize="unicode61 remove_diacritics 2"
            );
            CREATE TRIGGER message_fts_delete AFTER DELETE ON message BEGIN
              DELETE FROM message_fts WHERE rowid = old.id;
            END;

            -- What Claude concluded about a thread. inputHash tells whether the thread
            -- changed since; promptVersion lets a prompt change invalidate old results.
            CREATE TABLE triage(
              threadId INTEGER PRIMARY KEY REFERENCES thread(id) ON DELETE CASCADE,
              state TEXT NOT NULL,
              chip TEXT NOT NULL,
              gist TEXT NOT NULL,
              points TEXT NOT NULL,
              proposal TEXT,
              topic TEXT,
              model TEXT NOT NULL,
              promptVersion INTEGER NOT NULL,
              inputHash TEXT NOT NULL,
              createdAt INTEGER NOT NULL,
              actedAt INTEGER,
              inputTokens INTEGER NOT NULL DEFAULT 0,
              outputTokens INTEGER NOT NULL DEFAULT 0
            );

            -- Durable work queue for Claude calls, so a quit or a rate limit loses nothing.
            CREATE TABLE ai_job(
              id INTEGER PRIMARY KEY,
              kind TEXT NOT NULL,
              threadId INTEGER NOT NULL REFERENCES thread(id) ON DELETE CASCADE,
              priority INTEGER NOT NULL DEFAULT 0,
              status TEXT NOT NULL DEFAULT 'pending',
              attempts INTEGER NOT NULL DEFAULT 0,
              runAfter INTEGER NOT NULL DEFAULT 0,
              error TEXT,
              UNIQUE(kind, threadId)
            );
            CREATE INDEX ai_job_next ON ai_job(status, priority DESC, runAfter);
            """)
        }
        m.registerMigration("v2-calendar") { db in
            try db.execute(sql: """
            -- Calendar events. `dirty` and `deleted` mark what still has to reach the provider.
            CREATE TABLE event(
              id INTEGER PRIMARY KEY,
              accountId INTEGER NOT NULL REFERENCES account(id) ON DELETE CASCADE,
              providerId TEXT,
              title TEXT NOT NULL,
              start INTEGER NOT NULL,
              end INTEGER NOT NULL,
              location TEXT NOT NULL DEFAULT '',
              latitude REAL,
              longitude REAL,
              notes TEXT NOT NULL DEFAULT '',
              video TEXT NOT NULL DEFAULT '',
              videoURL TEXT,
              status TEXT NOT NULL DEFAULT 'confirmed',
              dirty INTEGER NOT NULL DEFAULT 1,
              deleted INTEGER NOT NULL DEFAULT 0
            );
            CREATE INDEX event_time ON event(start, end);
            CREATE TABLE event_attendee(
              eventId INTEGER NOT NULL REFERENCES event(id) ON DELETE CASCADE,
              position INTEGER NOT NULL,
              name TEXT NOT NULL,
              email TEXT NOT NULL DEFAULT '',
              response TEXT NOT NULL DEFAULT 'pending',
              PRIMARY KEY(eventId, position)
            ) WITHOUT ROWID;
            """)
        }
        m.registerMigration("v3-compose") { db in
            try db.execute(sql: """
            -- Messages the user is writing. 'queued' ones wait to be sent by the account's provider.
            CREATE TABLE draft(
              id INTEGER PRIMARY KEY,
              accountId INTEGER NOT NULL REFERENCES account(id) ON DELETE CASCADE,
              recipients TEXT NOT NULL DEFAULT '',
              cc TEXT NOT NULL DEFAULT '',
              subject TEXT NOT NULL DEFAULT '',
              body TEXT NOT NULL DEFAULT '',
              replyToThreadId INTEGER REFERENCES thread(id) ON DELETE SET NULL,
              state TEXT NOT NULL DEFAULT 'draft',
              updatedAt INTEGER NOT NULL
            );
            CREATE TABLE signature(
              accountId INTEGER PRIMARY KEY REFERENCES account(id) ON DELETE CASCADE,
              text TEXT NOT NULL
            );
            """)
        }
        m.registerMigration("v4-folders-feedback") { db in
            try db.execute(sql: """
            -- What kind of mail a thread is, beside where it stands. categoryByUser keeps a choice the
            -- owner made from being overwritten by the next triage.
            ALTER TABLE thread ADD COLUMN category TEXT;
            ALTER TABLE thread ADD COLUMN categoryByUser INTEGER NOT NULL DEFAULT 0;
            ALTER TABLE thread ADD COLUMN trashed INTEGER NOT NULL DEFAULT 0;
            CREATE INDEX thread_category ON thread(category, lastDate DESC, id DESC) WHERE category IS NOT NULL;
            ALTER TABLE triage ADD COLUMN category TEXT;

            -- Every time the owner corrects Claude's sorting. Recent ones go into the triage prompt.
            CREATE TABLE feedback(
              id INTEGER PRIMARY KEY,
              threadId INTEGER REFERENCES thread(id) ON DELETE SET NULL,
              sender TEXT NOT NULL,
              subject TEXT NOT NULL,
              aiState TEXT,
              aiCategory TEXT,
              userState TEXT,
              userCategory TEXT,
              note TEXT NOT NULL DEFAULT '',
              createdAt INTEGER NOT NULL
            );
            -- "All mail from this sender is spam / a newsletter": applied locally, without asking Claude.
            CREATE TABLE sender_rule(
              address TEXT PRIMARY KEY,
              category TEXT NOT NULL
            ) WITHOUT ROWID;
            """)
        }
        m.registerMigration("v5-contacts") { db in
            try db.execute(sql: """
            CREATE INDEX message_from ON message(fromAddr COLLATE NOCASE, date);
            -- What Claude wrote about a person, and from how many of their messages.
            CREATE TABLE contact_note(
              address TEXT PRIMARY KEY,
              summary TEXT NOT NULL,
              facts TEXT NOT NULL,
              messageCount INTEGER NOT NULL,
              model TEXT NOT NULL,
              createdAt INTEGER NOT NULL
            ) WITHOUT ROWID;
            """)
        }
        m.registerMigration("v6-people-tone") { db in
            try db.execute(sql: """
            -- Mood of the latest message from the other side, as Claude read it.
            ALTER TABLE triage ADD COLUMN tone TEXT;
            ALTER TABLE contact_note ADD COLUMN company TEXT NOT NULL DEFAULT '';
            ALTER TABLE contact_note ADD COLUMN role TEXT NOT NULL DEFAULT '';
            ALTER TABLE contact_note ADD COLUMN formality TEXT NOT NULL DEFAULT '';
            ALTER TABLE contact_note ADD COLUMN sentiment TEXT NOT NULL DEFAULT '';
            ALTER TABLE contact_note ADD COLUMN sentimentNote TEXT NOT NULL DEFAULT '';
            -- Lets "other people from the same company" use an index instead of scanning every message.
            ALTER TABLE message ADD COLUMN fromDomain TEXT GENERATED ALWAYS AS (lower(substr(fromAddr, instr(fromAddr, '@') + 1))) VIRTUAL;
            CREATE INDEX message_domain ON message(fromDomain);
            """)
        }
        m.registerMigration("v7-usage") { db in
            try db.execute(sql: """
            -- One row per billed Claude API call. cost is USD at the price when it was made, NULL for an unknown model.
            CREATE TABLE api_usage(
              id INTEGER PRIMARY KEY,
              date INTEGER NOT NULL,
              model TEXT NOT NULL,
              purpose TEXT NOT NULL,
              inputTokens INTEGER NOT NULL,
              outputTokens INTEGER NOT NULL,
              cacheWriteTokens INTEGER NOT NULL,
              cacheReadTokens INTEGER NOT NULL,
              cost REAL
            );
            CREATE INDEX api_usage_date ON api_usage(date);
            """)
        }
        m.registerMigration("v8-event-source") { db in
            try db.execute(sql: """
            -- Which conversation an event was added from, so the mail can show what its confirmation created.
            ALTER TABLE event ADD COLUMN threadId INTEGER REFERENCES thread(id) ON DELETE SET NULL;
            CREATE INDEX event_thread ON event(threadId) WHERE threadId IS NOT NULL;
            """)
        }
        m.registerMigration("v9-event-kind") { db in
            try db.execute(sql: """
            -- Google's event type (focus time, out of office, working location, birthday) and whole-day entries,
            -- which the week shows apart from meetings. Existing rows get theirs on the next calendar sync.
            ALTER TABLE event ADD COLUMN kind TEXT NOT NULL DEFAULT 'event';
            ALTER TABLE event ADD COLUMN allDay INTEGER NOT NULL DEFAULT 0;
            """)
        }
        m.registerMigration("v10-mojibake") { db in
            try Store.repairMojibake(db)
        }
        // v10 fixed only bodies damaged throughout; this pass also fixes latin-2 ones and those mixed with correct letters.
        m.registerMigration("v11-mojibake-letters") { db in
            try Store.repairMojibake(db)
        }
        // Topics with the rest of Claude's answer stuck to them, in single quotes, which the cleanup did not catch before.
        m.registerMigration("v12-topic-leak") { db in
            for (table, key) in [("triage", "threadId"), ("thread", "id")] {
                let rows = try Row.fetchAll(db, sql: "SELECT \(key) AS id, topic FROM \(table) WHERE topic LIKE '%:%' OR topic LIKE '%}%'")
                for row in rows {
                    let topic: String = row["topic"]
                    let clean = ModelText.clean(topic)
                    if clean != topic {
                        try db.execute(sql: "UPDATE \(table) SET topic = ? WHERE \(key) = ?", arguments: [clean.isEmpty ? nil : clean, row["id"] as Int64])
                    }
                }
            }
        }
        m.registerMigration("v13-day-brief") { db in
            try db.execute(sql: """
            -- Claude's brief for the Dnes page, one per day and account selection (accountId 0: all accounts).
            CREATE TABLE day_brief(
              day TEXT NOT NULL,
              accountId INTEGER NOT NULL,
              json TEXT NOT NULL,
              inputHash TEXT NOT NULL,
              model TEXT NOT NULL,
              createdAt INTEGER NOT NULL,
              PRIMARY KEY(day, accountId)
            ) WITHOUT ROWID;
            """)
        }
        m.registerMigration("v14-snooze") { db in
            try db.execute(sql: """
            -- A snoozed conversation is out of its lists until this time. `note` says why a conversation came back
            -- on its own: 'woke' after a snooze, 'noReply' when a reminder found no answer.
            ALTER TABLE thread ADD COLUMN snoozedUntil INTEGER;
            ALTER TABLE thread ADD COLUMN note TEXT;
            CREATE INDEX thread_snoozed ON thread(snoozedUntil) WHERE snoozedUntil IS NOT NULL;
            -- "Remind me if nobody answers": chosen while writing, set once the message is sent.
            ALTER TABLE draft ADD COLUMN remindDays INTEGER;
            CREATE TABLE reply_reminder(
              accountId INTEGER NOT NULL REFERENCES account(id) ON DELETE CASCADE,
              providerThreadId TEXT NOT NULL,
              dueAt INTEGER NOT NULL,
              sentAt INTEGER NOT NULL,
              PRIMARY KEY(accountId, providerThreadId)
            ) WITHOUT ROWID;
            """)
        }
        m.registerMigration("v15-unsubscribe") { db in
            try db.execute(sql: """
            -- How to leave the mailing list a message came from (JSON of `Unsubscribe`), read from its headers.
            -- `scanned` is the version of that reading (`Store.scanVersion`); mail stored before it has 0 and is read
            -- again from the provider when its conversation is opened.
            ALTER TABLE message ADD COLUMN unsubscribe TEXT;
            ALTER TABLE message ADD COLUMN scanned INTEGER NOT NULL DEFAULT 0;
            -- Senders the owner unsubscribed from, and when.
            CREATE TABLE unsubscribed(
              address TEXT PRIMARY KEY,
              at INTEGER NOT NULL
            ) WITHOUT ROWID;
            """)
        }
        m.registerMigration("v16-invitations") { db in
            try db.execute(sql: """
            -- The invitation a message carries (JSON of `Invite`), read from its text/calendar part.
            ALTER TABLE message ADD COLUMN invite TEXT;
            -- The event's id shared by every calendar it is in, which is how an invitation finds its event,
            -- and the owner's answer: '' when not invited, else needsAction, accepted, tentative or declined.
            ALTER TABLE event ADD COLUMN icalUID TEXT;
            ALTER TABLE event ADD COLUMN myResponse TEXT NOT NULL DEFAULT '';
            CREATE INDEX event_ical ON event(icalUID) WHERE icalUID IS NOT NULL;
            """)
        }
        m.registerMigration("v17-no-reply") { db in
            try db.execute(sql: """
            -- Senders the owner does not answer by mail, such as a notification address: a full address,
            -- or a domain ("example.com") for every address under it. Claude proposes no reply to their mail.
            CREATE TABLE no_reply_sender(
              address TEXT PRIMARY KEY,
              at INTEGER NOT NULL
            ) WITHOUT ROWID;
            """)
        }
        return m
    }
}
