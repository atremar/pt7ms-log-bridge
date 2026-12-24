# Contributing to PT7MS Bridge

Thanks for your interest! PT7MS Bridge is a macOS menu bar app that
bridges fldigi into RUMlogNG and mirrors confirmed QSOs to cloud
logbooks. Before you start, skim the
[design doc](docs/design-doc.md) — it is the single source of truth for
architecture and decisions.

## Prerequisites

- macOS 13+, Xcode 16+ (Swift 6)
- [xcodegen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`)

## Build & test

The Xcode project is **generated** — never edit `PT7MSBridge.xcodeproj`
directly. The source of truth is `PT7MSBridge/project.yml`:

```sh
xcodegen generate --spec PT7MSBridge/project.yml
xcodebuild -project PT7MSBridge/PT7MSBridge.xcodeproj -scheme PT7MSBridge build
xcodebuild -project PT7MSBridge/PT7MSBridge.xcodeproj -scheme PT7MSBridge test
```

After adding or removing Swift files, re-run `xcodegen generate`
(sources are folder-based) and commit the regenerated `project.pbxproj`
together with your change.

## Project layout

- `PT7MSBridge/Sources/Core/` — pipeline: ADIF parsing, dedupe stores,
  import engine, fan-out engine, channels (RX/TX), Keychain access
- `PT7MSBridge/Sources/App/` — SwiftUI app entry and menu bar UI
- `PT7MSBridge/Tests/PT7MSBridgeTests/` — unit tests
- `scripts/` — release and dev tooling (`release.sh`, `reset-state.sh`)

## Code expectations

- Swift 6 strict concurrency: keep `@MainActor` domains clean; async
  callbacks (timers, dispatch sources, network listeners) hop to the
  main actor via `Task { @MainActor in … }`.
- No force unwraps unless provably safe; handle errors explicitly — no
  silent `try?` without a log line.
- Operations that can fail get visible logging via `BridgeLog`.
- Credentials go to the macOS Keychain only — never into files, logs or
  the repository.

## Workflow

Trunk-based: everything lands on `main`, releases are tagged `vX.Y.Z`.
Keep commits small and focused (this repo uses a `PT7MS: …` prefix).
Tests must pass before a merge.

## Reporting issues

Please include the bridge log (`~/Documents/PT7MSbridge/bridge.log` by
default — it never contains credentials), plus your macOS version,
RUMlogNG version, and what you expected vs. what happened.

## License

By contributing you agree that your contributions are licensed under the
[MIT license](LICENSE).
