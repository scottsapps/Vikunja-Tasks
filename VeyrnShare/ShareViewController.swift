import SwiftUI
import UniformTypeIdentifiers
#if os(iOS)
import UIKit
typealias PlatformViewController = UIViewController
#else
import AppKit
typealias PlatformViewController = NSViewController
#endif

/// Entry point of the share extension (`NSExtensionPrincipalClass`). Only
/// hosts `ShareView`; what was shared is read by `SharedContent`.
@objc(ShareViewController)
final class ShareViewController: PlatformViewController {
    private lazy var root = ShareView(
        items: (extensionContext?.inputItems as? [NSExtensionItem]) ?? [],
        onFinish: { [weak self] in
            self?.extensionContext?.completeRequest(returningItems: nil)
        },
        onCancel: { [weak self] in
            self?.extensionContext?.cancelRequest(withError: CocoaError(.userCancelled))
        }
    )

    #if os(iOS)
    override func viewDidLoad() {
        super.viewDidLoad()
        let host = UIHostingController(rootView: root)
        addChild(host)
        host.view.frame = view.bounds
        host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(host.view)
        host.didMove(toParent: self)
    }
    #else
    override func loadView() {
        view = NSHostingView(rootView: root.frame(width: 420, height: 440))
    }
    #endif
}

enum SharedContent {
    /// Reads the title, text and web address out of whatever was shared.
    static func draft(from items: [NSExtensionItem]) async -> SharedDraft {
        var pageTitle: String?
        var text: String?
        var url: URL?
        for item in items {
            pageTitle = pageTitle ?? item.attributedTitle?.string
            text = text ?? item.attributedContentText?.string
            for provider in item.attachments ?? [] {
                if url == nil, provider.hasItemConformingToTypeIdentifier(UTType.url.identifier) {
                    let found = await load(provider, as: .url).flatMap(webURL)
                    url = found
                }
                if (text ?? "").isEmpty, provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier) {
                    text = await load(provider, as: .plainText).flatMap(string)
                }
            }
        }
        // Text that is nothing but an address is a link, however it arrived.
        if url == nil, let only = text?.trimmingCharacters(in: .whitespacesAndNewlines),
           !only.contains(where: \.isWhitespace) {
            url = webURL(only as NSString)
        }
        return SharedDraft(pageTitle: pageTitle, text: text, url: url)
    }

    private static func load(_ provider: NSItemProvider, as type: UTType) async -> NSSecureCoding? {
        await withCheckedContinuation { continuation in
            provider.loadItem(forTypeIdentifier: type.identifier) { item, _ in
                continuation.resume(returning: item)
            }
        }
    }

    /// Web addresses only: a file's URL would be useless on any other device.
    private static func webURL(_ item: NSSecureCoding) -> URL? {
        let url: URL?
        switch item {
        case let value as URL: url = value
        case let value as Data: url = URL(dataRepresentation: value, relativeTo: nil)
        case let value as String: url = URL(string: value)
        default: url = nil
        }
        guard let url, ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { return nil }
        return url
    }

    private static func string(_ item: NSSecureCoding) -> String? {
        switch item {
        case let value as String: return value
        case let value as NSAttributedString: return value.string
        case let value as Data: return String(data: value, encoding: .utf8)
        default: return nil
        }
    }
}
