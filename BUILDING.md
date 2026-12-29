# Building Spiral for iOS from source

Spiral is a fork of [Element X iOS](https://github.com/element-hq/element-x-ios).
The app is built from this repository alone. Clone
`https://github.com/spiral-group/ios` and check out the tag `SOURCES.md`
names for the release you are building.

Spiral's other components are Swift packages that Xcode fetches by URL at
the exact versions `project.yml` and `compound-ios/Package.swift` pin (a
tag's version, without a leading `v`), all from `https://github.com/spiral-group`:

| Package | Tag | What it is |
|---|---|---|
| `matrix-rust-components-swift` | `26.12.17-spiral.19` | the Matrix SDK's Swift bindings; the release carries `MatrixSDKFFI.xcframework.zip`, built from `matrix-rust-sdk` at the commit its `PROVENANCE.json` names |
| `compound-design-tokens` | `v11.3.1-spiral.5` | design tokens and icons, read by `compound-ios` |
| `spiral-app-shell` | `1.2.0` | the Interactive Posts runtime |

Git LFS holds the media files the tests use (`DevelopmentAssets/Media`):
run `git lfs install` before cloning this repository, or `git lfs pull`
after. In Spiral's own repository LFS also holds the tests' reference
images: the `__Snapshots__` folders of `PreviewTests`, `UITests` and
`compound-ios/Tests/CompoundTests`, about 20,000 images for 1.0.5. The
published source leaves all of those images out, Element's included; the
test code that uses them stays.

## Requirements

- macOS with Xcode 27.3 (27C47), the version Spiral 1.0.5 is built with.
- Homebrew. `swift run tools setup-project` uses it: the command points
  git at the repository's hooks (`.githooks`), installs `xcodegen`,
  `swiftgen`, `swiftformat`, `git-lfs`, `sourcery`, `mint`, `pkl`,
  `swift-outdated`, `localazy` and `periphery` with Homebrew, installs
  `locheck` with mint, and runs `xcodegen`.
- Optionally `swiftlint` (`brew install swiftlint`), which `setup-project`
  does not install. The build runs it when it is there, and only warns
  when it is not.
- Of those tools, the build itself needs only `xcodegen`, 2.49 or later: the
  project file is `ElementX.xcodeproj/project.xcproj`, which older versions
  don't write. The build runs SwiftGen,
  Sourcery, SwiftLint and SwiftFormat when they are installed and warns
  when they are not, since their output is committed. The rest are
  Element's tools for working on the project, and `setup-project`
  installs `swift-outdated` and `localazy` from third-party taps. To build
  without them, run `git config core.hooksPath .githooks` and `xcodegen`
  in place of `swift run tools setup-project`.

## Build

```sh
cd ios
swift run tools setup-project
xcodebuild -project ElementX.xcodeproj -scheme ElementX \
  -destination "generic/platform=iOS Simulator" ARCHS=arm64 \
  -skipPackagePluginValidation -skipMacroValidation build
```

The two `-skip…` options are there because the build runs the
`OpenAPIGenerator` plugin and the macros of `BuildExtensions`, which Xcode
otherwise asks you to trust first.

The SDK framework has no Intel simulator slice, and a generic simulator
build would also build the packages for x86_64; `ARCHS=arm64` keeps the
whole build on Apple silicon, as `project.yml` does for the app's own
targets.

The first build resolves the packages, which downloads the SDK framework
from the `matrix-rust-components-swift` release; SwiftPM checks it against
the checksum in that tag's `Package.swift`.

A device build needs your own signing team and bundle identifier in
`app.yml`; the published source carries Spiral's.

## Building the components from source too

Each pinned package keeps its local path as a comment (`# path: ../…` in
`project.yml`, `// .package(path: …)` in `compound-ios/Package.swift`).
To build one from source, clone it next to this repository at the tag
above, swap the comment for the `url:` lines, and run `xcodegen`. The SDK's
path names the version you build, as below.

- **The SDK framework.** Clone `matrix-rust-sdk` (at the commit the
  components tag's `PROVENANCE.json` names) and
  `matrix-rust-components-swift` side by side. You need Rust at least the
  `rust-version` in `matrix-rust-sdk/Cargo.toml` (1.96 for 1.0.5) with
  `rustup target add aarch64-apple-ios aarch64-apple-ios-sim`.
  Then:

  ```sh
  cd matrix-rust-components-swift/Tools/Release
  swift run release --custom-version <version from ../../Package.swift> --local-only
  ```

  The `matrix-rust-sdk` checkout must have no local changes. The tool
  builds it for the device and the Apple-silicon simulator and leaves a
  whole package in
  `matrix-rust-components-swift/build/dist/<version>/matrix-rust-components-swift`:
  the manifest, the framework, `Sources/MatrixRustSDK` and a
  `PROVENANCE.json` with your checkout's commit and the checksums of both.
  Versions lie side by side; the checkout itself doesn't change. In
  `project.yml` the path is
  `../matrix-rust-components-swift/build/dist/<version>/matrix-rust-components-swift`,
  and the line under it is `frameworkSHA256:` with the value of that `PROVENANCE.json`.
  The app's build (`Tools/Scripts/check-pinned-sdk.sh`) stops when the framework is
  another than the one pinned, or it or the bindings aren't the ones recorded.
  The build remaps the paths it embeds, so the framework names
  no directory of yours. On a recent Mac it takes about five minutes and
  leaves about 6 GB in `matrix-rust-sdk/target`.
- **The Interactive Posts runtime.** With Node.js and pnpm at the versions
  in `spiral-app-shell/package.json`:

  ```sh
  cd spiral-app-shell
  pnpm install --frozen-lockfile
  pnpm build:ios
  ```

  This rebuilds `ios/Sources/dist`, which is committed, so `git status`
  stays clean when the build matches the release.

## Tests

Run the tests through the scripts, not plain `xcodebuild test`:

```sh
Tools/Scripts/run-unit-tests.sh
Tools/Scripts/run-preview-tests.sh
Tools/Scripts/run-ui-tests.sh
```

Every suite assumes an English simulator, and a new simulator takes the
Mac's language, so the scripts create their own, set to English
(`Tools/Scripts/test-simulator.sh`).

All three scripts create their simulators on the **iOS 27.2** simulator
runtime, and the preview and UI tests stop with a crash on any other iOS
version. Install the runtime from Xcode > Settings > Components, or with
`xcodebuild -downloadPlatform iOS -buildVersion 27.2`.

The preview tests compare each screen with a recorded snapshot, and the
UI tests and Compound's tests compare with recorded images too. The unit
tests need none. Those images are not part of the published source, so in this tree
such a test has nothing to compare against: a run records a new image and
reports the test as failed. The preview tests also need an iPhone SE
(3rd generation) and stop with a crash on any other device.
