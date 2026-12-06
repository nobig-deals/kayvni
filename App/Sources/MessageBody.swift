import AppKit
import NodCore
import NodSync
import SwiftUI
import WebKit

/// The text of one message. Mail that came as HTML is drawn by WebKit the way its sender laid it out; mail that
/// came as plain text is drawn as text with its addresses made clickable.
struct MessageBody: View {
    @Environment(AppModel.self) private var model
    let message: MessageRow
    /// false keeps an HTML message as plain text: every HTML message runs its own web process, so the older
    /// messages of a long conversation stay light.
    var rich = true
    @State private var height: CGFloat = 44

    var body: some View {
        if rich, message.hasHTML {
            MailWeb(messageId: message.id, height: $height).frame(height: height)
        } else {
            Text(Links.attributed(message.text ?? ""))
                .font(.system(size: 14)).lineSpacing(3.5).foregroundStyle(Color(hex: 0x2C2C2E))
                .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                // An e-mail address in the text starts a new message here, not in another mail app.
                .environment(\.openURL, OpenURLAction { url in
                    guard url.scheme?.lowercased() == "mailto" else { return .systemAction }
                    model.newMessage(toLink: url)
                    return .handled
                })
        }
    }
}

extension AppModel {
    /// A new message to the address of a `mailto:` link.
    func newMessage(toLink url: URL) {
        let address = URLComponents(url: url, resolvingAgainstBaseURL: false)?.path ?? ""
        newMessage(to: address.removingPercentEncoding ?? address)
    }
}

/// One HTML message in a web view as tall as its content, so the conversation scrolls as one page.
/// The mail's own scripts never run, nothing is kept between launches, and a clicked link opens outside the app.
private struct MailWeb: NSViewRepresentable {
    @Environment(AppModel.self) private var model
    let messageId: Int64
    @Binding var height: CGFloat

    func makeCoordinator() -> Coordinator { Coordinator(height: $height) }

    func makeNSView(context: Context) -> MailWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = MailWebView.data
        config.defaultWebpagePreferences.allowsContentJavaScript = false
        let scripts = config.userContentController
        scripts.addUserScript(WKUserScript(source: MailWebView.styleScript, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        scripts.addUserScript(WKUserScript(source: MailWebView.sizeScript, injectionTime: .atDocumentEnd, forMainFrameOnly: true))
        scripts.add(context.coordinator, name: "size")
        let view = MailWebView(frame: .zero, configuration: config)
        view.navigationDelegate = context.coordinator
        MailWebView.live.add(view)
        return view
    }

    func updateNSView(_ view: MailWebView, context: Context) {
        let model = model
        context.coordinator.model = model
        view.onArrow = { model.move($0) }
        guard context.coordinator.shown != messageId else { return }
        context.coordinator.shown = messageId
        let html = (try? model.store.messageHTML(messageId)) ?? nil
        view.loadHTMLString(HTMLText.document(html ?? ""), baseURL: nil)
    }

    static func dismantleNSView(_ view: MailWebView, coordinator: Coordinator) {
        view.configuration.userContentController.removeScriptMessageHandler(forName: "size")
    }

    @MainActor final class Coordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
        var height: Binding<CGFloat>
        var model: AppModel?
        var shown: Int64?

        init(height: Binding<CGFloat>) { self.height = height }

        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            guard let value = message.body as? Double, value > 0 else { return }
            let tall = CGFloat(value.rounded(.up))
            if abs(height.wrappedValue - tall) >= 1 { height.wrappedValue = tall }
        }

        /// Only the message itself loads in the view. A click on a link goes to the browser, or to a new message
        /// for an e-mail address; frames, forms and redirects go nowhere.
        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
            guard let url = action.request.url else { return .cancel }
            if action.navigationType == .linkActivated {
                switch url.scheme?.lowercased() {
                case "http", "https": NSWorkspace.shared.open(url)
                case "mailto": model?.newMessage(toLink: url)
                default: break
                }
                return .cancel
            }
            return url.absoluteString == "about:blank" && action.targetFrame?.isMainFrame == true ? .allow : .cancel
        }
    }
}

final class MailWebView: WKWebView {
    /// One store for all messages, in memory only: pictures are fetched once per launch and no cookie outlives it.
    static let data = WKWebsiteDataStore.nonPersistent()
    /// The web views on screen, for `Snapshot`.
    static let live = NSHashTable<MailWebView>.weakObjects()

    var onArrow: ((Int) -> Void)?

    /// The view is as tall as its page, so the wheel belongs to the conversation around it.
    override func scrollWheel(with event: NSEvent) { nextResponder?.scrollWheel(with: event) }

    /// After a click into a message the arrows still walk the list of conversations.
    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 125: onArrow?(1)
        case 126: onArrow?(-1)
        default: super.keyDown(with: event)
        }
    }

    /// The menu keeps copying and looking up; reloading, downloading and opening inside the view go.
    override func willOpenMenu(_ menu: NSMenu, with event: NSEvent) {
        let gone: Set<String> = ["Reload", "GoBack", "GoForward", "OpenLink", "OpenLinkInNewWindow", "OpenImageInNewWindow",
                                 "OpenFrameInNewWindow", "DownloadLinkedFile", "DownloadImage"]
        menu.items.removeAll { item in
            guard let id = item.identifier?.rawValue, id.hasPrefix("WKMenuItemIdentifier") else { return false }
            return gone.contains(String(id.dropFirst("WKMenuItemIdentifier".count)))
        }
    }

    /// The look of mail that brings no styles of its own, in the app's type. It goes in ahead of the mail's styles,
    /// so those win. Pictures attached inside the message (`cid:`) are not downloaded, so they are left out.
    static let styleScript = """
        const style = document.createElement('style');
        style.textContent = `
          html, body { height: auto !important; min-height: 0 !important; }
          html { overflow: hidden; }
          body { margin: 0; padding: 0; font: 14px/1.5 -apple-system, "Helvetica Neue", sans-serif; color: #2C2C2E;
                 overflow-wrap: break-word; -webkit-text-size-adjust: none; }
          a { color: #0763CF; }
          pre { white-space: pre-wrap; }
          blockquote { margin: 8px 0; padding-left: 12px; border-left: 2px solid #D1D1D6; }
          img:not(table img) { max-width: 100%; height: auto; }
          img[src^="cid:"] { display: none; }
        `;
        document.documentElement.appendChild(style);
        """

    /// Tells the app how tall the page is, again whenever that changes (a picture arrives, the window gets wider).
    /// A page wider than the view, a newsletter laid out for 600 points, is scaled down to fit.
    static let sizeScript = """
        (function () {
          let last = 0;
          const report = () => {
            const body = document.body, root = document.documentElement;
            if (!body) return;
            body.style.zoom = '';
            const full = root.scrollWidth, room = window.innerWidth;
            const zoom = full > room + 1 && room > 0 ? room / full : 1;
            if (zoom < 1) body.style.zoom = zoom;
            const tall = Math.ceil(Math.max(root.getBoundingClientRect().height, body.scrollHeight * zoom));
            if (tall === last) return;
            last = tall;
            window.webkit.messageHandlers.size.postMessage(tall);
          };
          new ResizeObserver(report).observe(document.documentElement);
          window.addEventListener('resize', report);
          window.addEventListener('load', report);
          report();
        })();
        """
}
