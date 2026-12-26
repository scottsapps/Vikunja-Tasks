import Foundation

/// Tasks captured by the share extension that couldn't be sent at the time.
///
/// The app's outbox lives in its own defaults, where an extension can't reach
/// it, so an offline share waits here, in the App Group, until the app next
/// runs and moves it into that outbox. One defaults key per task rather than
/// one array: the two processes can then add and remove at the same moment
/// without either overwriting the other's change.
enum ShareInbox {
    struct Item: Codable, Equatable {
        let id: UUID
        /// Project ids mean something only on the server they came from, so a
        /// task waits for the account it was shared to.
        let accountId: UUID
        let projectId: Int
        let title: String
        let description: String?
        let dueDate: Date?
        let createdAt: Date
    }

    private static let prefix = "veyrn.share.item."
    private static let changedKey = "veyrn.share.serverChanged"

    private static var defaults: UserDefaults? { UserDefaults(suiteName: VikunjaConfig.appGroupSuite) }

    static func add(_ item: Item, to store: UserDefaults? = defaults) {
        guard let data = try? JSONEncoder().encode(item) else { return }
        store?.set(data, forKey: prefix + item.id.uuidString)
    }

    /// What is waiting for this account, oldest first.
    static func items(for accountId: UUID, in store: UserDefaults? = defaults) -> [Item] {
        guard let store else { return [] }
        return store.dictionaryRepresentation()
            .filter { $0.key.hasPrefix(prefix) }
            .compactMap { ($0.value as? Data).flatMap { try? JSONDecoder().decode(Item.self, from: $0) } }
            .filter { $0.accountId == accountId }
            .sorted { $0.createdAt < $1.createdAt }
    }

    static func remove(_ item: Item, from store: UserDefaults? = defaults) {
        store?.removeObject(forKey: prefix + item.id.uuidString)
    }

    /// The extension put a task on the server itself; the app's list is behind.
    static func noteServerChanged() { defaults?.set(true, forKey: changedKey) }

    static func takeServerChanged() -> Bool {
        guard defaults?.bool(forKey: changedKey) == true else { return false }
        defaults?.removeObject(forKey: changedKey)
        return true
    }
}

/// What a share becomes before the user edits it: a title, and plain-text notes.
struct SharedDraft: Equatable {
    var title: String
    var notes: String

    /// Vikunja refuses a title longer than this.
    static let maxTitleLength = 250

    /// - A page: its title, with the address (and any selected text) as notes.
    /// - Text: the first line as the title and the rest as notes — or all of it
    ///   as notes when the first line alone is too long to be a title.
    init(pageTitle: String?, text: String?, url: URL?) {
        let text = (text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let pageTitle = (pageTitle ?? "").trimmingCharacters(in: .whitespacesAndNewlines)

        if let url {
            let address = url.absoluteString
            // Some apps put the page's title, or the address again, where
            // selected text would go. Neither is worth repeating in the notes.
            let selection = text == address || text == pageTitle ? "" : text
            if !pageTitle.isEmpty, pageTitle != address {
                title = Self.clipped(pageTitle)
                notes = selection.isEmpty ? address : address + "\n\n" + selection
            } else if !selection.isEmpty, !selection.contains("\n"), selection.count <= 120 {
                title = selection
                notes = address
            } else {
                title = url.host ?? address
                notes = selection.isEmpty ? address : address + "\n\n" + selection
            }
            return
        }

        let source = text.isEmpty ? pageTitle : text
        let parts = source.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: true)
        let first = parts.first.map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
        if first.count > 120 {
            title = Self.clipped(first, to: 120)
            notes = source
        } else {
            title = first
            notes = parts.count > 1 ? parts[1].trimmingCharacters(in: .whitespacesAndNewlines) : ""
        }
    }

    private static func clipped(_ string: String, to limit: Int = maxTitleLength) -> String {
        string.count <= limit ? string : string.prefix(limit - 1).trimmingCharacters(in: .whitespaces) + "…"
    }

    /// Vikunja's notes are HTML: paragraphs, with web addresses made tappable.
    static func html(fromPlainText text: String) -> String? {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        return text.components(separatedBy: "\n\n")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .map { "<p>" + linked($0).replacingOccurrences(of: "\n", with: "<br>") + "</p>" }
            .joined()
    }

    private static func linked(_ text: String) -> String {
        let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)
        let source = text as NSString
        var out = "", position = 0
        for match in detector?.matches(in: text, range: NSRange(location: 0, length: source.length)) ?? [] {
            guard let url = match.url, ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { continue }
            out += escaped(source.substring(with: NSRange(location: position, length: match.range.location - position)))
            out += "<a href=\"\(escaped(url.absoluteString))\">\(escaped(source.substring(with: match.range)))</a>"
            position = match.range.location + match.range.length
        }
        return out + escaped(source.substring(from: position))
    }

    private static func escaped(_ string: String) -> String {
        string.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }
}
