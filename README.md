# Margin

Reading for the margins of the day: the few minutes between other things.

Margin is a native SwiftUI iOS reader for the books in its parent repository. It works fully offline, with all content bundled in the app.

## Adding Books

Books come from the parent repo; the app has no import. To add one, run `/ingest-book <name>` there, which ends by pushing to the phone. To push by hand:

```bash
make margin          # from the repo root: export, build, install on the paired iPhone, open
```

`scripts/push-margin.py` picks the first paired iPhone. Pass `--device <udid-or-name>` (or set `MARGIN_DEVICE`) to choose another, or `--no-export` to skip the export.

## Refresh Content Only

```bash
python3 scripts/export-margin.py          # from the repo root
python3 -m json.tool Margin/Margin/ReaderContent/library.json >/dev/null
```

The exporter writes `Margin/Margin/ReaderContent` (bundled as a folder reference). It exports every book in `materials.json` plus the extra books listed in `EXTRA_BOOKS` inside the script (HPMOR arcs, Anthropic research, antirez, Simon Willison), as long as `books/<id>/chapters/manifest.json` exists. Source epubs/PDFs and OCR output are not copied; SVG diagrams are rasterised to PNG.

`library.json` and each `book.json` also carry `description`, `totalWords`, and per-chapter `wordCount` (latest version), which the app may use for reading-time estimates.

Known upstream gaps (not exporter bugs): `philosophy-of-software-design` has missing images, and `vibe-essays` ch07 references six `dist/ch12-vibe-maintainer-*.png` files that do not exist in the repo.

## Build For Simulator

```bash
xcodebuild -project Margin/Margin.xcodeproj -scheme Margin \
  -sdk iphonesimulator -configuration Debug build CODE_SIGNING_ALLOWED=NO
```

## Install On Your iPhone (paid Apple Developer account)

1. Open `Margin/Margin.xcodeproj` in Xcode and select the Margin target.
2. Signing & Capabilities: tick "Automatically manage signing" and pick your Team. (`DEVELOPMENT_TEAM` is intentionally empty in the project.) The bundle id is `ink.viberead.Margin`; change it if it is taken.
3. The iCloud capability (key-value storage) is already configured through `Margin/Margin.entitlements` (`com.apple.developer.ubiquity-kvstore-identifier`). Xcode will register the entitlement for your team on first signing. Reading progress and highlights sync between your devices via `NSUbiquitousKeyValueStore`; you must be signed into iCloud on the device.
4. Select your iPhone as the run destination and press Run. Enable Developer Mode on the phone if prompted (Settings > Privacy & Security).

Paid-account builds last a year rather than 7 days.

### Archive / TestFlight (optional)

```bash
xcodebuild -project Margin/Margin.xcodeproj -scheme Margin \
  -configuration Release -destination 'generic/platform=iOS' \
  -archivePath build/Margin.xcarchive DEVELOPMENT_TEAM=<TEAMID> archive
xcodebuild -exportArchive -archivePath build/Margin.xcarchive \
  -exportPath build/export -exportOptionsPlist ExportOptions.plist
```

`ExportOptions.plist` needs `method` = `app-store-connect` (TestFlight) or `release-testing`/`debugging` (ad hoc), plus your `teamID`. Upload the result with Xcode Organizer or `xcrun altool`/Transporter. The app declares `ITSAppUsesNonExemptEncryption = false`, so no export-compliance prompt.

## App Metadata

- Display name: Margin. Version 1.1 (build 2); edit `MARKETING_VERSION` / `CURRENT_PROJECT_VERSION` in the project.
- iPhone is portrait-only by design; iPad supports all orientations.
- Icon: a lamp-lit sheet of vellum with paper grain, a curled corner, and an amber mark in a wide margin. It has light, dark and tinted variants. Regenerate it from the parent repo with `python3 scripts/make-margin-icon.py Margin/Margin/Assets.xcassets/AppIcon.appiconset`.
- Accent colour: `#2563eb` light, roughly `#e3a65c` dark. Launch screen uses the `LaunchBackground` colour (`#fafafa` / `#1a1a1a`).

## iPhone 13 mini Layout

The reader is tuned for the 13 mini's 375pt-wide notched screen: compact default type, tighter side padding, hidden status bar, and a full-bleed top background that uses the notch ears without placing tappable controls inside them.
