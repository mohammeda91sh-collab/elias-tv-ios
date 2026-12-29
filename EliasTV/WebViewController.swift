import UIKit
import WebKit

/// App shell: the ELIAS TV web app (http://etv.rf.gd) in a WKWebView,
/// with the same native bridge contract as the Android app:
///   window.EliasNative.play(url, title, live, startAt, queueJson, queueIndex, engine)
/// and the return event `elias-native-return` with
/// {position, duration, index} so the web app saves progress.
class WebViewController: UIViewController, WKNavigationDelegate, WKScriptMessageHandler {
    private var webView: WKWebView!
    private var errorView: UIView!
    private let startURL = URL(string: "http://etv.rf.gd")!
    private let navy = UIColor(red: 0.027, green: 0.067, blue: 0.149, alpha: 1) // #071126
    private let gold = UIColor(red: 0.85, green: 0.65, blue: 0.25, alpha: 1)

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = navy

        let config = WKWebViewConfiguration()
        config.allowsInlineMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = []
        config.websiteDataStore = .default()

        // Bridge shim injected before the page's own scripts, so the
        // web player sees window.EliasNative exactly like on Android.
        let shim = """
        window.EliasNative = {
          isNative: function() { return true; },
          play: function(url, title, live, startAt, queueJson, queueIndex, engine) {
            window.webkit.messageHandlers.eliasNative.postMessage({
              url: String(url || ''), title: String(title || ''),
              live: !!live, startAt: Number(startAt || 0),
              queueJson: String(queueJson || '[]'),
              queueIndex: Number(queueIndex || 0),
              engine: String(engine || 'auto')
            });
          }
        };
        """
        let script = WKUserScript(source: shim, injectionTime: .atDocumentStart,
                                  forMainFrameOnly: true)
        config.userContentController.addUserScript(script)
        config.userContentController.add(self, name: "eliasNative")

        webView = WKWebView(frame: view.bounds, configuration: config)
        webView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        webView.navigationDelegate = self
        webView.allowsBackForwardNavigationGestures = true
        webView.scrollView.bounces = false
        webView.backgroundColor = navy
        webView.isOpaque = false
        webView.customUserAgent = "ELIAS-TV/1.0 (iPhone; iOS) AppleWebKit/605.1.15"
        view.addSubview(webView)

        buildErrorView()
        webView.load(URLRequest(url: startURL))
    }

    override var preferredStatusBarStyle: UIStatusBarStyle { .lightContent }

    // MARK: - Bridge

    func userContentController(_ userContentController: WKUserContentController,
                               didReceive message: WKScriptMessage) {
        guard message.name == "eliasNative",
              let body = message.body as? [String: Any],
              let url = body["url"] as? String, !url.isEmpty else { return }
        let title = body["title"] as? String ?? ""
        let live = body["live"] as? Bool ?? false
        let startAt = body["startAt"] as? Double ?? 0
        let queueJson = body["queueJson"] as? String ?? "[]"
        let queueIndex = body["queueIndex"] as? Int ?? 0
        let engine = body["engine"] as? String ?? "auto"

        var queue: [(url: String, title: String)] = []
        if let data = queueJson.data(using: .utf8),
           let items = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] {
            queue = items.compactMap { item in
                guard let u = item["url"] as? String, !u.isEmpty else { return nil }
                return (url: u, title: item["title"] as? String ?? "")
            }
        }
        if queue.isEmpty { queue = [(url: url, title: title)] }
        let index = min(max(queueIndex, 0), queue.count - 1)

        let player = PlayerViewController(queue: queue, index: index, live: live,
                                          startAt: startAt, engine: engine)
        player.onReturn = { [weak self] position, duration, idx in
            let js = "window.dispatchEvent(new CustomEvent('elias-native-return',"
                + "{detail:{position:\(position),duration:\(duration),index:\(idx)}}))"
            self?.webView.evaluateJavaScript(js, completionHandler: nil)
        }
        player.modalPresentationStyle = .fullScreen
        present(player, animated: true, completion: nil)
    }

    // MARK: - Error overlay (Arabic, navy/gold, retry)

    private func buildErrorView() {
        errorView = UIView(frame: view.bounds)
        errorView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        errorView.backgroundColor = navy
        errorView.isHidden = true

        let label = UILabel()
        label.text = "تعذّر الاتصال، تأكد من الإنترنت وجرّب مرة ثانية"
        label.textColor = .white
        label.font = .systemFont(ofSize: 18, weight: .semibold)
        label.textAlignment = .center
        label.numberOfLines = 0
        label.translatesAutoresizingMaskIntoConstraints = false

        let retry = UIButton(type: .system)
        retry.setTitle("إعادة المحاولة", for: .normal)
        retry.setTitleColor(navy, for: .normal)
        retry.backgroundColor = gold
        retry.titleLabel?.font = .systemFont(ofSize: 17, weight: .bold)
        retry.layer.cornerRadius = 14
        retry.translatesAutoresizingMaskIntoConstraints = false
        retry.addTarget(self, action: #selector(retryLoad), for: .touchUpInside)

        errorView.addSubview(label)
        errorView.addSubview(retry)
        NSLayoutConstraint.activate([
            label.centerXAnchor.constraint(equalTo: errorView.centerXAnchor),
            label.centerYAnchor.constraint(equalTo: errorView.centerYAnchor, constant: -40),
            label.leadingAnchor.constraint(equalTo: errorView.leadingAnchor, constant: 32),
            label.trailingAnchor.constraint(equalTo: errorView.trailingAnchor, constant: -32),
            retry.centerXAnchor.constraint(equalTo: errorView.centerXAnchor),
            retry.topAnchor.constraint(equalTo: label.bottomAnchor, constant: 24),
            retry.widthAnchor.constraint(equalToConstant: 200),
            retry.heightAnchor.constraint(equalToConstant: 50)
        ])
        view.addSubview(errorView)
    }

    @objc private func retryLoad() {
        errorView.isHidden = true
        webView.load(URLRequest(url: startURL))
    }

    // MARK: - WKNavigationDelegate

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        errorView.isHidden = true
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        errorView.isHidden = false
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!,
                 withError error: Error) {
        errorView.isHidden = false
    }
}
