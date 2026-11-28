import SwiftUI
import UIKit

/// Share extension entry point (NSExtensionPrincipalClass). Hosts the SwiftUI sheet, hands it the
/// shared attachments and handles the host's lifecycle. "Done" closes the sheet and the message is
/// already in History; "Reply in Nuan" opens the app on a reply to it.
final class ShareViewController: UIViewController {
    private let model = ShareModel()
    private var closed = false

    override func viewDidLoad() {
        super.viewDidLoad()
        let root = ShareRootView(model: model) { [weak self] in
            self?.close()
        } onReplyInApp: { [weak self] in
            self?.replyInApp()
        }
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

    /// Leaves the note for the app, then asks the host application to open nuan://reply. Extensions
    /// have no supported way to open their app, so this walks up to the host's UIApplication; when
    /// that does not work the sheet stays and says to open Nuan, where the note still applies.
    private func replyInApp() {
        guard model.leaveReplyHandoff(), let url = URL(string: "nuan://reply") else { return }
        var responder: UIResponder? = self
        while let current = responder {
            if let application = current as? UIApplication {
                application.open(url, options: [:]) { [weak self] opened in
                    Task { @MainActor in
                        if opened { self?.close() } else { self?.model.noteAppDidNotOpen() }
                    }
                }
                return
            }
            responder = current.next
        }
        model.noteAppDidNotOpen()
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
