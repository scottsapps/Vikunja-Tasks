#if DEBUG
import Foundation

/// App Store screenshots: debug builds only, off unless launched with
/// `-veyrnShotData <file>`. The capture script passes everything as launch
/// arguments, one launch per picture.
///
/// Runs the demo account (`DemoServer`) on sample data read from that file, in
/// a preferences suite of its own. On the Mac that is what keeps the installed
/// Veyrn's accounts, cache and widgets out of it; nothing here ever opens the
/// real App Group or the Keychain.
enum ScreenshotMode {
    private static let arguments = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)

    static func argument(_ name: String) -> String? { arguments["veyrnShot" + name] as? String }

    static let isActive = argument("Data") != nil

    /// Which picture to set up; see `ScreenshotStage` and `WatchRootView`.
    static var route: String { argument("Route") ?? "" }

    /// `DemoServer`'s stored form, plus `events` for the calendar.
    static let data: [String: Any] = argument("Data")
        .flatMap { try? Data(contentsOf: URL(fileURLWithPath: $0)) }
        .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]

    /// Replaces the App Group suite. Wiped and seeded on first use, which is
    /// before anything can read an account from it.
    static let suite: String = {
        let name = "net.angstreich.veyrn.screenshots"
        let id = UUID(uuidString: "5A17C500-0000-4000-8000-0000000000FF")!
        let defaults = UserDefaults(suiteName: name)
        defaults?.removePersistentDomain(forName: name)
        let account = VeyrnAccount(id: id, name: "Demo", host: DemoServer.host)
        defaults?.set(try? JSONEncoder().encode([account]), forKey: "vikunja_accounts_v1")
        defaults?.set(id.uuidString, forKey: "vikunja_active_account_id")
        defaults?.set(DemoServer.host, forKey: "vikunja_host")
        defaults?.set(true, forKey: "vikunja_tokens_migrated_v1")
        defaults?.set(try? JSONSerialization.data(withJSONObject: data), forKey: DemoServer.storeKey)
        return name
    }()

    /// Tells the capture script the screen is set up.
    static func markReady() {
        guard let path = argument("Ready") else { return }
        try? Data().write(to: URL(fileURLWithPath: path))
    }
}
#endif
