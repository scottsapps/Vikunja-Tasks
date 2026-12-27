# Veyrn

![Veyrn — your tasks, everywhere you work. A native Vikunja client for Mac, iPhone, and Apple Watch.](Veyrn-hero.png)

A Things 3-style task management app for macOS, iOS, and watchOS that connects to any [Vikunja](https://vikunja.io) instance — self-hosted or Vikunja Cloud.

Latest Release Available on the [App Store](https://apps.apple.com/us/app/veyrn/id6764057920).

Beta Builds Available on [TestFlight](https://testflight.apple.com/join/q8GhTkFz) 

<p>
  <img src="icon_source.png" width="128" alt="Veyrn icon">
</p>

## Features

- **Full task management** — create, edit, complete, and reopen tasks
- **Subtasks** — inline checklist with progress badge, add and check them off in the task editor, online or offline
- **Inbox, Scheduled, Logbook, and Projects** sidebar, similar to Things 3
- **Nested projects** — sub-projects render indented under their parent with an expand/collapse chevron, in the sidebar and the iPhone project list; a collapsed parent rolls up its children's task counts. Expansion is remembered per account
- **Project and label colors** — hex color tinting throughout the UI for projects and label chips
- **Region-aware dates** — every displayed date follows the reader's locale (field order, not just translated month names)
- **WidgetKit extension** for macOS and iOS showing upcoming tasks grouped by date, with a reminder bell and priority chip on each row and paging through a busy "today"; includes Lock Screen and StandBy widgets (accessory families: rectangular, circular, inline)
- **Calendar widget** (macOS + iOS, not Watch) — a separate WidgetKit widget showing your device's calendar events grouped by day, paging through a busy day the same way the task widget does; requests Calendar access and lets you choose which calendars to show (Settings)
- **Quick Add** with a natural-language parser: `*tag`, `+project`, `!priority`, dates like `tomorrow`, `next monday`, `in 3 days`, recurrence like `every week`, and reminders like `@3pm` — plus an optional Automatic Reminders setting that gives every new dated task a reminder
- **Uses Vikunja's API v2** on instances reporting 2.4.0 or later, with automatic fallback to API v1 (reads only; v1 stays the permanent fallback until Vikunja removes it)
- **Bulk import** — paste or drag in a plain-text list of tasks (created in one request on instances 2.5.0 or later)
- **Share extension** (macOS + iOS) — turn a web page or selected text into a task from the share sheet, queued if you're offline
- **Start dates** — tasks that start later stay in a folded "Starts Later" section, and out of the widgets, until their day
- **Select several tasks** — reschedule, move, label, complete, or delete them together
- **Undo and Recently Deleted** — take back a delete for a few seconds, or restore from Vikunja's trash on instances 2.8 or later
- **Saved filters** — filters made in Vikunja's web UI appear in the sidebar (read-only)
- **Demo mode** — try the app with sample tasks and a few tips, no server needed
- **Rich text notes** — Vikunja's HTML task descriptions, with bold/italic/links/bullets
- **Offline mode** — an outbox queues changes and drains when you're back online; a tappable "pending" pill opens a Pending Changes sheet to see why a change is stuck, retry it, or discard it
- **Cross-device refresh** — a CloudKit change beacon nudges your other devices to refresh after an edit
- **Multiple accounts** — up to 5 Vikunja accounts (same server or different ones), switched from Settings
- **API tokens in the system Keychain**, shared across app, widgets, and Watch
- **Configurable task order** — sort tasks within a day by name, priority, or project, with undated tasks pinned to the top or bottom (Settings)
- **iPhone opening page** — open the app on Main, Scheduled, a chosen project, or wherever you last were (Settings)
- **macOS global hotkey** — system-wide Quick Add panel
- **iOS Home Screen Quick Actions** — jump straight to New Task or Scheduled
- **Siri (iPhone)** — say "New Veyrn task", then the task in plain words and in any order ("file the pleading tomorrow in project Litigation, tag it court, high priority"); Siri reads it back and waits for a yes before saving. Also available as an **Add Task** action in the Shortcuts app
- **Reminders** — synced to the system notification center
- **Apple Watch app** — Scheduled (7-day window) and Inbox views, tap to complete, dictation/Scribble Quick Add with confirm-chips screen; credentials pushed from the phone over WatchConnectivity
- **Apple Watch Smart Stack widget** — complications and Smart Stack widget showing upcoming tasks
- **Report a Bug** — in-app bug reports with an optional diagnostic log, readable in full before sending; the log never contains hosts, tokens, or task content
- **Opt-out analytics** — TelemetryDeck integration (on by default; user-toggled in Settings)

## Requirements

- A running [Vikunja](https://vikunja.io) instance — self-hosted or Vikunja Cloud
- A Vikunja API token (Settings → API Tokens in your Vikunja web UI)
- An Apple Developer account (paid, for signing), with **CloudKit** and **Push Notifications** enabled on the App ID — the app uses a CloudKit change beacon (see step 3)
- Xcode 26+ (developed against 27.2)
- [xcodegen](https://github.com/yonaskolb/XcodeGen): `brew install xcodegen`

## Getting Started

### 1. Clone the repo

```bash
git clone https://github.com/scottsapps/Vikunja-Tasks.git
cd Vikunja-Tasks
```

### 2. Change the identifiers

See [Forking: identifiers you must change](#forking-identifiers-you-must-change) below. Do this before your first build — several of these are baked into entitlements, and getting them wrong produces an app that builds cleanly and then silently can't read its own data.

### 3. Create your signing config

Create `Signing.xcconfig` at the repo root (it's git-ignored):

```
DEVELOPMENT_TEAM = XXXXXXXXXX
CODE_SIGN_STYLE = Automatic
```

Replace `XXXXXXXXXX` with your 10-character Apple Developer Team ID, found in Xcode → Settings → Accounts → click your team → Team ID column.

The two app targets carry **CloudKit** and **Push Notifications** entitlements (for the cross-device change beacon), plus an iCloud container identifier written by the Makefile. Change that identifier (see the forking table below), then enable both capabilities for your App ID and create the CloudKit container — at [developer.apple.com](https://developer.apple.com/account/resources/identifiers/list), or let Xcode's automatic signing register them on the first signed build. A build with the wrong or unregistered container fails to sign.

The build number lives in `project.yml` (`CURRENT_PROJECT_VERSION`, under `settings.base`), **not** here and not in Xcode's UI — project settings override the xcconfig, and editing it in Xcode only touches the generated `.xcodeproj`, which the next `make gen` overwrites. Bump it there before each TestFlight/App Store upload.

### 4. Replace the TelemetryDeck identifiers

The app uses [TelemetryDeck](https://telemetrydeck.com) for opt-out analytics (on by default, user-toggled in Settings). Two values in `VikunjaWidgetApp/VeyrnTelemetry.swift` are specific to this project:

```swift
private static let appID = "YOUR-APP-ID-HERE"
private static let namespace = "your.namespace"
```

You can create a free TelemetryDeck account and get an App ID and your organization's namespace at [telemetrydeck.com](https://telemetrydeck.com). The namespace is part of the upload address, so a wrong one loses every signal without an error. Alternatively, remove the `TelemetryDeck` package from `project.yml` and delete `VeyrnTelemetry.swift` and its call sites to ship without analytics entirely.

### 5. Generate the Xcode project

```bash
make gen
```

Always use `make gen` rather than running xcodegen directly — the Makefile regenerates the eight entitlements files after each xcodegen run (xcodegen writes them empty). This also means **the entitlements files themselves are generated output: edit the Makefile, never the `.entitlements` files.**

If you change any user-facing text, run `make strings` afterward to sync the string catalog (`VikunjaCore/Localizable.xcstrings`). `xcodebuild` compiles the catalog but never writes new keys back, so a command-line build silently leaves it stale.

### 6. Open and build

```bash
open VikunjaWidget.xcodeproj
```

Select the `VikunjaWidgetApp` scheme for macOS, `VikunjaWidgetAppIOS` for iOS, or `VikunjaWidgetWatch` for the Watch app, then build and run.

### 7. Configure the app

On first launch, the welcome screen asks for:
- A name for the account
- Your server: the address you use to open Vikunja in a browser (e.g. `https://tasks.example.com`), or Vikunja Cloud. Veyrn adds a missing `https://` (or `http://` for a home-network address) and drops endings like `/api/v1`
- Your Vikunja API token

Or choose **Try the Demo** to look around with sample tasks and no server. Add more accounts later in Settings → Accounts.

Plain `http://` works only for home-network addresses (private IPs and `.local` names). The system blocks it for public ones, so a public server needs HTTPS.

## Forking: identifiers you must change

Start here — it finds most of them:

```bash
grep -rn "net\.angstreich" --include="*.swift" --include="*.plist" . project.yml Makefile
```

**Required.** Miss any of these and the app misbehaves, usually without an error:

| What | Where |
|---|---|
| Bundle ID prefix | `project.yml` — `bundleIdPrefix`, plus the eight explicit `PRODUCT_BUNDLE_IDENTIFIER` lines |
| Bundle IDs in plists | `VikunjaWidgetApp/Info.plist`, `VikunjaWidgetApp/InfoIOS.plist` (`CFBundleIdentifier`) |
| **App Group** | `Makefile` (written into all eight entitlements files), `VikunjaCore/VikunjaConfig.swift` (`appGroupSuite`) |
| **Keychain access group** | `Makefile` (all eight entitlements) |
| **Keychain service** | `VikunjaCore/TokenStore.swift` (`service`) |
| iCloud container id | `Makefile` (`com.apple.developer.icloud-container-identifiers`, written into the two app entitlements) — `iCloud.net.angstreich.VikunjaWidgetApp`; must also exist as a CloudKit container on your account |
| Background refresh task id | `VikunjaWidgetApp/BackgroundRefresh.swift` (`taskId`) **and** `InfoIOS.plist` (`BGTaskSchedulerPermittedIdentifiers`) — these two must match |
| iOS Quick Action types | `VikunjaWidgetApp/VikunjaWidgetApp.swift` (two `case` strings) **and** `InfoIOS.plist` (`UIApplicationShortcutItems`) — must match |
| Watch companion app | `VikunjaWidgetWatch/Info.plist` (`WKCompanionAppBundleIdentifier`) — must be your iOS app's bundle ID |
| **Bug report email** | `VikunjaWidgetApp/BugReportMail.swift` (`supportAddress`) — otherwise your users' bug reports come to *me* |
| TelemetryDeck App ID + namespace | `VikunjaWidgetApp/VeyrnTelemetry.swift` |

The bold rows are the ones that bite silently. The App Group, Keychain access group, and iCloud container id are all written by the **Makefile**, not by `project.yml`, so changing the bundle prefix alone leaves them pointing at this project. Get the App Group or Keychain group wrong and the app builds, launches, and then can't share credentials or cached tasks with its own widgets; get the iCloud container wrong and signing fails at build time.

**Cosmetic**, safe to leave: dispatch queue labels (`DiagnosticLog.swift`, `HangWatchdog.swift`), `Notification.Name` strings (`ShortcutRouter.swift`, `HotkeyRecorderView.swift`), the `Logger` subsystem in `CompleteTaskIntent.swift`, and the `vikunja://` / `veyrn://` URL schemes in the plists (only worth changing if you'd otherwise clash with an installed copy of Veyrn). If you rename the app, also update `INAlternativeAppNames` in `InfoIOS.plist` — the alternate names Siri accepts for "Veyrn" (App Store Connect rejects more than 3 per language).

## Project Structure

```
VikunjaCore/                 Shared code — models, API client, config, parser, offline outbox, logging
VikunjaWidgetApp/            App target sources (macOS + iOS, platform-conditional)
VeyrnShare/                  Share extension sources (shared by macOS and iOS share targets)
VikunjaWidgetExtension/      Widget extension sources (shared by macOS and iOS widget targets)
VeyrnCalendar/               Shared calendar code — EventKit source, day grouping/pagination, widget layout views (macOS + iOS only; never Watch)
VeyrnCalendarTests/          Unit tests — the calendar code, plus offline merging, server addresses, and other task features
VikunjaWidgetWatch/          Apple Watch app (standalone; online-only)
VikunjaWidgetWatchExtension/ Watch widget extension (Smart Stack + face complications)
project.yml                  XcodeGen project definition
Makefile                     Wraps xcodegen + regenerates entitlements
```

> **Note on naming:** The project started as a widget-only app, so internal identifiers (`VikunjaWidget.xcodeproj`, scheme names, bundle IDs, folder names) still use the `VikunjaWidget` prefix. The user-facing name is Veyrn.

The Watch targets compile only a **subset** of `VikunjaCore`, listed explicitly in each target's `includes:` array in `project.yml`. If Watch code references a Core file that isn't in that list, the build fails with "cannot find … in scope" — add the file to the array.

### Key files

| File | Purpose |
|---|---|
| `VikunjaCore/VikunjaAPI.swift` | API client. All requests go through one `send(_:)` chokepoint that validates status and logs |
| `VikunjaCore/VikunjaConfig.swift` | Multi-account model; host in the App Group, tokens in the Keychain |
| `VikunjaCore/TokenStore.swift` | Keychain wrapper, keyed by account id |
| `VikunjaCore/QuickAddParser.swift` | Natural-language task parser |
| `VikunjaCore/SpokenTaskParser.swift` | Spoken-sentence front end for the parser — pulls project, tags, and priority out of plain words ("in project X", "tag it Y", "high priority") in any order |
| `VikunjaCore/Outbox.swift` | Persistent offline operation queue (per account) |
| `VikunjaCore/TaskMerger.swift` | Reconciles server state with pending outbox ops |
| `VikunjaCore/DemoServer.swift` | On-device stand-in for a Vikunja server, used by demo mode; the demo never touches the network |
| `VikunjaCore/ShareInbox.swift` | Hands items from the share extension to the app |
| `VikunjaCore/DiagnosticLog.swift` | Rolling on-device log; App Group storage, one file per process kind |
| `VikunjaWidgetApp/TaskStore.swift` | Observable view-model; owns refresh, create, complete, undo, account switching |
| `VikunjaWidgetApp/AppRoot.swift` | Root view; NavigationSplitView (Mac/iPad) or NavigationStack (iPhone) |
| `VikunjaWidgetApp/BugReportMail.swift` | Report-a-Bug mail composition (MessageUI on iOS, NSSharingService on macOS) |
| `VikunjaWidgetApp/HangWatchdog.swift` | Detects an unresponsive main thread; ignores process suspension |
| `VikunjaWidgetApp/AddTaskIntent.swift` | Siri / Shortcuts "Add Task" App Intent, its project and tag entities, and the Siri phrases (iOS only) |
| `VikunjaWidgetApp/ChangeBeacon.swift` | CloudKit change beacon — nudges the user's other devices to refresh after an edit (app targets only; never in `VikunjaCore/`) |
| `VeyrnCalendar/Fill.swift` | Pagination — slices grouped calendar days to fit the widget's vertical budget, and decides what carries to the next page |
| `VikunjaWidgetExtension/Calendar/AgendaProvider.swift` | Calendar widget's `TimelineProvider` — fetches events via EventKit, groups by day, and builds each page |

## Vikunja API Notes

- **v2 is preferred for everything** on servers reporting 2.4.0+ (detected via the `/info` probe). Reads fall back to v1 per-call if a v2 request fails; mutations route by the version flag with **no** automatic v1 retry — a timed-out v2 write may already have landed server-side, and replaying it on v1 could double-create or double-toggle.
- **v1 is the permanent fallback** (until Vikunja removes it) and has no working "all tasks" endpoint (`/tasks/all` is broken), so its undone-task fetch runs per-project and merges — bounded to 4 concurrent requests, one retry per project. v2 does the same fetch in one paged request.
- **On the v1 path, send the full task object on every mutation.** Vikunja's Go server treats any omitted field as zero-valued, so a partial body silently wipes unrelated fields — adding a reminder with no `due_date` in the body erases the due date. Clear a due date with the `0001-01-01T00:00:00Z` sentinel rather than by omitting it. v2 is real merge-patch and doesn't have this problem.
- **Bulk import** uses v2's atomic bulk-create on servers reporting 2.5.0+, falling back to one request per task otherwise. A token minted on a pre-2.5.0 server can't call the bulk route even after the server is upgraded (Vikunja freezes a token's permissions at creation); Veyrn detects the fallback and shows a one-time note.
- Due dates are stored as midnight UTC; this is intentional and renders as the previous evening in western timezones.
- The widgets serve from a local App Group cache when it's under 15 minutes old, and fall back to a stale cache rather than showing nothing.

## Building Without Signing (CI / Sanity Check)

Simulator names drift between Xcode releases — check `xcrun simctl list devices` and substitute whatever you actually have installed.

```bash
# macOS
xcodebuild -project VikunjaWidget.xcodeproj -scheme VikunjaWidgetApp \
  -destination 'platform=macOS' build \
  CODE_SIGN_IDENTITY=- CODE_SIGNING_REQUIRED=NO CODE_SIGNING_ALLOWED=NO

# iOS Simulator
xcodebuild -project VikunjaWidget.xcodeproj -scheme VikunjaWidgetAppIOS \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro' build \
  CODE_SIGN_IDENTITY=- CODE_SIGNING_REQUIRED=NO CODE_SIGNING_ALLOWED=NO

# watchOS Simulator
xcodebuild -project VikunjaWidget.xcodeproj -scheme VikunjaWidgetWatch \
  -destination 'platform=watchOS Simulator,name=Apple Watch Series 11 (46mm)' build \
  CODE_SIGN_IDENTITY=- CODE_SIGNING_REQUIRED=NO CODE_SIGNING_ALLOWED=NO
```

An unsigned build gets **no entitlements**, so it's a compile check only, not a functional one:

- The Keychain and App Group are unavailable.
- It **crashes on launch** — with no iCloud entitlement, the CloudKit change beacon's registration raises an uncaught exception the instant the app starts. To actually run the app, do a signed build ("Sign to Run Locally" is enough on the Simulator).

## Running Tests

`VeyrnCalendarTests` (macOS) is the repo's only test target — unit tests for the calendar code (pagination, day grouping, duplicate events, calendar selection) and for task features such as offline merging and server addresses:

```bash
xcodebuild test -project VikunjaWidget.xcodeproj -scheme VikunjaWidgetApp \
  -destination 'platform=macOS' \
  CODE_SIGN_IDENTITY=- CODE_SIGNING_REQUIRED=NO CODE_SIGNING_ALLOWED=NO
```

## Gotchas

- The macOS widget disappears when run from Xcode; archive and install into `/Applications` to see it. After installing a new build, the widget can render as ghosted placeholder bars — this is stale LaunchServices registrations (an Xcode build outranking the `/Applications` copy), not a code bug. Run `make fix-widget`; it recovers on its own at the next reload (~2 min). Do **not** `killall chronod` — on restart it re-resolves the same stale bundle and deletes the widget's timeline and placeholder archives, turning a redacted widget into a genuinely blank one.
- `List` is broken in widget extensions — use `VStack`.
- Every `SecItem` query must set `kSecUseDataProtectionKeychain`. Without it, macOS writes to the legacy file-based keychain where the access-group entitlement doesn't apply, and the widget silently reads stale data instead of erroring.
- `Form` on macOS promotes each field's placeholder into a leading label column — use a plain `VStack` for cross-platform field layouts.
- macOS has no `swipeActions`; any row action that matters there needs a visible control.
- There is exactly one `TaskStore` (`TaskStore.shared`). The Siri intent can run in a background launch with no UI, and a second store would mean a second outbox over the same storage, each overwriting the other's queued changes.
- Siri phrases must keep the app name right next to "task" ("New Veyrn task"). Generic phrasings like "add a task in Veyrn" or "remind me in Veyrn" collide with Siri's built-in Reminders and Notes, and Siri asks which app you meant or offers Reminders instead.

## Deployment Targets

- macOS 14.0+
- iOS 17.0+
- watchOS 10.0+

## Bugs & Feedback

In the app: **Settings → Report a Bug**, which lets you attach a diagnostic log (readable in full before you send it). Or email scottsapps at kagimail dot com.

## Support

If you find Veyrn useful, you can buy me a [coffee](https://ko-fi.com/scott63157).

## License

See [LICENSE](LICENSE).
