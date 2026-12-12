# Novelette

A native iOS reader (SwiftUI + TextKit) for a self-hosted web-novel aggregator API.

- **Library** of novels with server-managed categories, sorting, unread badges, and a Books shelf for imported EPUBs.
- **Reader** with paged (TextKit pagination, slide or curl) and scroll modes, themes, bundled Literata and Atkinson Hyperlegible fonts, tap zones, and seamless page turns across chapter boundaries. Positions are saved per chapter and survive font changes.
- **Offline**: last-known library and chapter lists, per-chapter downloads, and a durable outbox for read marks made offline.
- **Updates, History, Browse** (global search and per-source listings), Face ID app lock, and push alerts.

The server address and API key are entered on the device and stored in the Keychain. Nothing about any server or account lives in this repository.

## Build

The project file is generated with [XcodeGen](https://github.com/yonaskolb/XcodeGen): `xcodegen generate`.

Logic that needs only Foundation (chapter parsing, models, the read outbox, reader settings, tap zones, word forms) lives in `Novelette/Core` and a few API/Support files. `swift test` builds just those, with `Package.swift`, and runs `NoveletteTests/Portable` on Linux or macOS in seconds. The app itself never uses the package.

CI (`.github/workflows/build.yml`) runs the unit tests and a UI test tour against an in-app sample server (`-uiTesting`). The tour asserts each interaction (page turns, chapter crossings, search, connection) and attaches a screenshot of every screen. Every push to `main` publishes an **unsigned** IPA as a release; signing happens outside this repo.

See [docs/REVIEW.md](docs/REVIEW.md) for why this replaced an earlier React Native version.
