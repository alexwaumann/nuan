import SwiftUI
import UIKit

/// Share extension entry point (NSExtensionPrincipalClass). Hosts the SwiftUI sheet, hands it the
/// shared attachments and handles the host's lifecycle. The extension never opens the app; "Done"
/// closes the sheet and the message is already in History.
final class ShareViewController: UIViewController {
    private let model = ShareModel()
    private var closed = false

    override func viewDidLoad() {
        super.viewDidLoad()
        let root = ShareRootView(model: model) { [weak self] in self?.close() }
        let host = UIHostingController(rootView: root)
        addChild(host)
        host.view.frame = view.bounds
        host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(host.view)
        host.didMove(toParent: self)

        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(hostWillResignActive), name: .NSExtensionHostWillResignActive, object: nil)
        center.addObserver(self, selector: #selector(hostDidBecomeActive), name: .NSExtensionHostDidBecomeActive, object: nil)

        let items = extensionContext?.inputItems.compactMap { $0 as? NSExtensionItem } ?? []
        model.load(providers: items.flatMap { $0.attachments ?? [] })
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        // Swiped away: clean up like "Done". A sheet presented over this view (the system share
        // sheet for the reply) does not make it disappear; the window stays set even when the host
        // dismisses the extension, so it is not checked.
        if presentedViewController == nil { close() }
    }

    @objc private func hostWillResignActive() {
        model.hostWillResignActive()
    }

    @objc private func hostDidBecomeActive() {
        model.hostDidBecomeActive()
    }

    private func close() {
        guard !closed else { return }
        closed = true
        let context = extensionContext
        Task {
            await model.finish()
            context?.completeRequest(returningItems: nil)
        }
    }
}
