# Contributing

Use a Mac with macOS 14 or later and Xcode with Swift 6. The app uses Swift Package Manager and Apple frameworks. Keep account handling, CLI integration and estimates testable with temporary fixtures.

## Local checks

```sh
swift test --jobs 2
swift run CodexPeek --self-test
./Scripts/check_auth_watcher.sh
./Scripts/build_app.sh
./Scripts/check_app.sh
```

The unit tests cover remaining quota, renewal dates, storage permissions, identity isolation, CLI discovery, refresh behavior, and sample history. The self-tests cover protocol parsing, log formats, prices, history, and local status-line installation. The auth watcher check uses a temporary file. The final smoke test needs a logged-in macOS desktop and opens only fixture data.

To run just the refresh tests, use `./Scripts/check_refresh_cadence.sh`. To regenerate the documentation images after a build, choose a new, empty folder.

```sh
folder=$(mktemp -d)
open -n -W ".build/QuotaMile.app" --args --demo --capture-demo "$folder"
open "$folder"
```

To preview a specific appearance without changing system settings, add `--demo-appearance light` or `--demo-appearance dark` after `--demo`. Use a fresh folder for each pass. Review the PNGs before copying the `codex`, `overview` and `history` views to `Docs/Images/`. Keep light versions under their original filenames and use the `-dark.png` suffix for dark versions. Capture only demo windows. A real account’s quota, organization label, billing information and model history may identify its owner.

## Changes

Explain what changed and how you verified it. Include the affected provider, macOS version and installation method. Use fictional identifiers from `example.com`. Read the [privacy guide](Docs/PRIVACY.md) and [security reporting instructions](SECURITY.md) before posting logs.

## Local release checklist

- Keep `AppResources/Info.plist` and the CLI client version aligned; README download and checksum links must name the latest actually published artifacts. The executable and app-support names remain legacy-compatible.
- Run the checks above and verify the new UI in both light and dark appearances where possible.
- Run `./Scripts/build_release.sh` to build Apple silicon and Intel slices. The script verifies both slices, tests the executable, checks for local paths and creates a ZIP with a separate SHA-256 file under `dist/`.
- Unpack the ZIP in a fresh folder. Verify the signature, bundled license, executable, demo, and mock CLI again. Do not include debug symbols or logs.
- Publish only the reviewed ZIP and checksum. Describe the lack of notarization. CI runs the unit tests and packaged self-tests on GitHub’s standard Apple silicon and Intel macOS runners. It has read-only permissions and does not publish releases.
