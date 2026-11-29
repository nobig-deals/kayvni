# Security

Kayvni reads your mail and holds sign-in tokens for your Google accounts and your Anthropic API key, so security reports matter a lot to us.

## Reporting

Report a vulnerability privately through GitHub: [Report a vulnerability](https://github.com/nobig-deals/kayvni/security/advisories/new). Please don't open a public issue for it.

Say what you found, how to reproduce it, and what an attacker could do with it. We read reports within a few days. A small team makes Kayvni, so there is no guaranteed turnaround. With your permission, we credit reporters in the release notes.

## Supported versions

Only the latest commit on `main` and the latest release are supported.

## In scope

- Mail content that makes Kayvni send, delete, or change anything the owner did not confirm, including text written to steer Claude.
- Leaks of the Anthropic API key, Google tokens or the OAuth client secret out of the Keychain, into logs, or to a third party.
- The sign-in flow: the loopback server on `127.0.0.1`, PKCE, and the handling of the redirect.
- Mail or calendar data sent anywhere other than Google and Anthropic.

## Out of scope

- Vulnerabilities in Gmail, Google Calendar, the Claude API or macOS itself. Report those to their makers.
- Attacks that need an attacker who already controls your user account on the Mac.
