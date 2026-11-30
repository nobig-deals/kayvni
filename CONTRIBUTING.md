# Contributing

Thanks for wanting to help. Kayvni is small and opinionated, so please read this first.

## What fits

- A native macOS app. SwiftUI, with AppKit where SwiftUI is not enough. No web views for the interface.
- No Kayvni server, no account, no analytics. Data stays on the Mac and goes only to the mail provider and to the Claude API.
- Claude suggests, the owner confirms. Nothing is sent, deleted or changed without an explicit confirmation.
- Spend stays visible. A change that calls Claude more often must say what it costs.
- Plain, native interface. Every setting shown must actually work.

For a larger change, open an issue first so we can agree on the approach before you build it.

## Getting set up

See [Build from source](README.md#build-from-source). Run `swift test` before you send a change. The app starts with demo data, so most of the interface can be tried without a Google account or an API key. Launch flags for checking a state without clicking are listed in [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md#příkazy).

## Sending a change

1. Fork the repository, branch from `main`, and keep the change to one thing.
2. Add or update tests for the behaviour you change. Network code is tested against a faked network (`Tests/NodSyncTests`); never call real Google or Anthropic endpoints from tests.
3. For a visible change, attach a screenshot to the pull request.
4. Write commit messages as [Conventional Commits](https://www.conventionalcommits.org/), for example `fix(sync): keep local edits when Google returns an older event`.
5. Never commit keys, tokens, OAuth client files or real mail. Use `.example` domains in test and demo data.

Releases, signing and notarization are done by the maintainers. Please don't change `App/project.yml` signing and update settings, `tools/install.sh` or `tools/release.sh` in a pull request.

## Licence

By contributing, you agree that your contribution is licensed under the MIT licence.
