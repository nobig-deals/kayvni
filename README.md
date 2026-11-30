<p align="center">
  <img src="docs/screenshots/icon.png" alt="Kayvni icon" width="128" height="128">
</p>

<h1 align="center">Kayvni</h1>

<p align="center">
  Mail and calendar for macOS that shows what is waiting on you.<br>
  Claude reads new mail and suggests the next step. You nod.
</p>

<p align="center">
  <a href="https://kayvni.com">kayvni.com</a> ·
  <a href="docs/ARCHITECTURE.md">Architecture</a> ·
  <a href="SECURITY.md">Security</a>
</p>

<p align="center">
  <img src="https://img.shields.io/badge/macOS-26%2B-lightgrey" alt="macOS 26 or later">
  <img src="https://img.shields.io/github/license/nobig-deals/kayvni" alt="MIT licence">
</p>

<p align="center">
  <img src="docs/screenshots/mail.jpg" alt="Kayvni: a conversation waiting on you, with the reply Claude suggests" width="760">
</p>

Kayvni is a native mail and calendar app for macOS. Instead of folders, it sorts conversations by whose turn it is: what is waiting on you, what you are waiting for, and what is only for your information. For each conversation Claude suggests one next step, such as a reply with a ready draft, a reminder, or events for your calendar. You confirm it with one key. Nothing is sent or changed until you do.

The name is the Czech *kejvni*, "just nod", spelled the way an English reader would say it. The interface is in Czech for now.

## Status

Early. It works with Gmail and Google Calendar; Microsoft 365 and IMAP are planned. There is no downloadable release yet, because the app is not notarized; build it from source (below). On first launch it opens with demo mail and a demo calendar, so you can try it before connecting anything.

## What it does

- **Sorted by whose turn it is:** Waiting on you, Waiting for a reply, For your information, Done. Newsletters, notifications and spam go to their own folders.
- **One suggested step per conversation:** Claude writes the reply draft and says why. Enter sends it, and for five seconds you can still take it back.
- **Mail to calendar:** when a message mentions a meeting, Kayvni shows the events it would add as cards, with the date, place, and whether you are free then. Untick what you don't want, then add the rest.
- **Who is writing:** a panel next to each conversation shows the company and role, whether you use formal or informal address, how fast each side replies, open conversations and upcoming meetings.
- **Week calendar beside your mail:** type or dictate an event in a sentence ("Friday at 2, meeting with Peter").
- **Gmail:** the first sync reads the last 60 days, then only changes every minute. Archive, trash, spam and read state go back to Gmail.
- **Google Calendar:** the calendars you choose. Events you create go to Google with invitations and a Meet link.
- **Spend you can see:** Settings shows Claude tokens and cost for today and this month, by purpose and by model.
- **Menu bar:** small mail and calendar windows in the menu bar.

<p align="center">
  <img src="docs/screenshots/calendar.jpg" alt="Kayvni calendar: the week with events Claude suggests from mail" width="760">
</p>

## Privacy

- No Kayvni server, no account and no analytics. Mail and calendar live in a SQLite database on your Mac, in `~/Library/Application Support/Kayvni`.
- Claude runs on your own Anthropic API key, kept in the Keychain. Only conversations with a new incoming message from the last 14 days are sent to the Claude API. Your archive is indexed locally and never sent. Anthropic's API terms apply to what is sent.
- Mail text goes to Claude marked as data, and Claude can only suggest. Every action is yours to confirm.
- Google sign-in uses your own OAuth client (see below), so your mail stays between you and Google. Sign-in tokens are kept in the Keychain. Scopes: `gmail.modify`, `calendar`, `openid email profile`.
- Dictation uses Apple's speech recognition, which may process audio on Apple's servers.
- Release builds check GitHub once a day for a new version and update themselves ([Sparkle](https://sparkle-project.org), signed updates). You can turn off automatic installs in Settings. Builds from source don't check.

## Set up

1. Build and open the app (see [Build from source](#build-from-source)). It starts with demo data.
2. Create a Google OAuth client. Gmail's scopes are restricted, so a shared client would need Google's paid security review; your own client is free.
   1. In [Google Cloud Console](https://console.cloud.google.com/projectcreate), create a project and enable the **Gmail API** and the **Google Calendar API**.
   2. Under **Google Auth Platform**, fill in **Branding** (an app name is enough). Under **Audience**, choose **Internal** if you have Google Workspace. Otherwise choose **External** and add yourself as a test user; Google then asks you to sign in again every 7 days.
   3. Under **Clients**, create a client of type **Desktop app** and download its JSON.
3. In Kayvni's onboarding, choose **Načíst soubor klienta…** (load client file), then **Přihlásit se Googlem** (sign in with Google). You can add more accounts later in Settings → Účty.
4. Add an Anthropic API key from [console.anthropic.com](https://console.anthropic.com/settings/keys) in the onboarding or in Settings → Claude, and pick a model. Without a key, the demo mail is sorted with prepared answers.

When more than 30 conversations are waiting to be sorted, for example after the first sync, Kayvni waits for you to press **Roztřídit** (sort) before it spends tokens on them.

## Build from source

You need macOS 26, Xcode 26 and [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`).

    git clone https://github.com/nobig-deals/kayvni.git
    cd kayvni
    swift test
    cd App && xcodegen generate
    xcodebuild -project Kayvni.xcodeproj -scheme Kayvni -derivedDataPath ../.build/xcode \
      CODE_SIGN_IDENTITY=- DEVELOPMENT_TEAM= build
    open ../.build/xcode/Build/Products/Debug/Kayvni.app

Without a Developer ID certificate the app is signed ad hoc, and macOS may ask again for Keychain access after each rebuild. Maintainers build the signed release with `tools/install.sh`, which installs it to `/Applications`.

The code is split into Swift packages and the app:

| Folder | What is in it |
|---|---|
| `Sources/NodCore` | Database, mail storage, lists, search, sorting results, usage and calendar |
| `Sources/NodAI` | Claude API client and the prompts: sorting, summaries of people, events from a sentence |
| `Sources/NodSync` | Google sign-in, Gmail and Google Calendar sync |
| `App` | The SwiftUI app; `App/project.yml` generates the Xcode project |
| `Tests` | Unit tests, including sync against a faked network |

[docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) explains the decisions and what is still missing (in Czech for now).

## Contributing

Bug reports and pull requests are welcome. Read [CONTRIBUTING.md](CONTRIBUTING.md) first. Report security issues privately, as described in [SECURITY.md](SECURITY.md).

## Licence

MIT, see [LICENSE](LICENSE). Made by [no big deals s.r.o.](https://nobig.deals)

Gmail and Google Calendar are trademarks of Google LLC, and Claude is a trademark of Anthropic, PBC. Kayvni is not affiliated with or endorsed by either.
