import AppKit
import CryptoKit
import Observation
import Security
import SwiftUI
import UniformTypeIdentifiers
import WebKit

// MARK: - Theme and privacy settings

enum WebConnectTheme: String, CaseIterable, Sendable {
    case dark, light

    static let defaultsKey = "webConnect.theme"
    static let overridesKey = "webConnect.themeOverrides"

    static var stored: WebConnectTheme {
        UserDefaults.standard.string(forKey: defaultsKey).flatMap(WebConnectTheme.init) ?? .dark
    }

    static func override(forHost host: String?) -> WebConnectTheme? {
        let key = URLHygiene.site(host)
        guard !key.isEmpty,
              let dict = UserDefaults.standard.dictionary(forKey: overridesKey) as? [String: String],
              let raw = dict[key] else { return nil }
        return WebConnectTheme(rawValue: raw)
    }

    static func resolved(forHost host: String?) -> WebConnectTheme {
        override(forHost: host) ?? stored
    }

    static func setOverride(_ theme: WebConnectTheme?, forHost host: String?) {
        let key = URLHygiene.site(host)
        guard !key.isEmpty else { return }
        var dict = (UserDefaults.standard.dictionary(forKey: overridesKey) as? [String: String]) ?? [:]
        if let theme {
            dict[key] = theme.rawValue
        } else {
            dict.removeValue(forKey: key)
        }
        UserDefaults.standard.set(dict, forKey: overridesKey)
    }

    var title: String { self == .dark ? "Dark" : "Light" }
    var appearance: NSAppearance? { NSAppearance(named: self == .dark ? .darkAqua : .aqua) }
    var backgroundColor: NSColor { self == .dark ? .black : .white }
    var colorScheme: ColorScheme { self == .dark ? .dark : .light }
}

private enum PrivacyDefaults {
    static let fingerprinting = "webConnect.antiFingerprinting"
    static let webRTC = "webConnect.blockWebRTC"

    static func bool(_ key: String) -> Bool {
        UserDefaults.standard.object(forKey: key) as? Bool ?? true
    }
}

// MARK: - URL hygiene

private enum URLHygiene {
    private static let exact: Set<String> = [
        "fbclid", "gclid", "gclsrc", "dclid", "wbraid", "gbraid", "yclid", "msclkid", "twclid", "ttclid",
        "igshid", "igsh", "si", "ref", "ref_src", "ref_url", "_hsenc", "_hsmi", "vero_id", "oly_enc_id"
    ]

    static func clean(_ url: URL) -> URL {
        guard var parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let items = parts.percentEncodedQueryItems else { return url }
        let kept = items.filter { item in
            let name = item.name.lowercased()
            return !exact.contains(name) && !name.hasPrefix("utm_") && !name.hasPrefix("mc_")
        }
        guard kept.count != items.count else { return url }
        parts.percentEncodedQueryItems = kept.isEmpty ? nil : kept
        return parts.url ?? url
    }

    /// Approximate registrable domain; good enough to tell "same site" from "somewhere else".
    static func site(_ host: String?) -> String {
        let labels = (host ?? "").lowercased().split(separator: ".")
        let count = labels.count > 2 && labels[labels.count - 2].count <= 3 && labels.last?.count == 2 ? 3 : 2
        return labels.suffix(count).joined(separator: ".")
    }
}

// MARK: - Injected scripts

private enum WebScripts {
    static func theme(_ theme: WebConnectTheme) -> String {
        "window.__aurTheme = '\(theme.rawValue)';\n" + themeBody
    }

    private static let themeBody = #"""
    (() => {
      if (window.__aurApply) { window.__aurApply(); return; }
      const top = window === window.top;
      const host = location.hostname;
      const youtube = /(^|\.)youtube(-nocookie)?\.com$/.test(host);
      const twitch = /(^|\.)twitch\.tv$/.test(host);
      let observer = null, timer = null;

      const luminance = color => {
        const m = color && color.match(/[\d.]+/g);
        if (!m || (m.length > 3 && Number(m[3]) < 0.1)) return null;
        return (0.2126 * m[0] + 0.7152 * m[1] + 0.0722 * m[2]) / 255;
      };

      const apply = () => {
        const root = document.documentElement;
        if (!root) return;
        const dark = window.__aurTheme === 'dark';
        observer?.disconnect();

        let style = document.getElementById('aur-theme');
        if (!style) {
          style = document.createElement('style');
          style.id = 'aur-theme';
        }
        style.textContent = '';
        (document.head || root).appendChild(style);

        if (youtube) {
          if (root.hasAttribute('dark') !== dark) root.toggleAttribute('dark', dark);
        }
        if (twitch) {
          root.classList.toggle('tw-root--theme-dark', dark);
          root.classList.toggle('tw-root--theme-light', !dark);
        }

        // Measure the page's own colours while our stylesheet is empty.
        let invert = false;
        if (top && !youtube && !twitch && document.body) {
          let value = luminance(getComputedStyle(document.body).backgroundColor);
          if (value === null) value = luminance(getComputedStyle(root).backgroundColor);
          const pageIsDark = value === null
            ? dark && getComputedStyle(root).colorScheme.includes('dark')
            : value < 0.4;
          invert = dark !== pageIsDark;
        }

        if (invert) {
          const media = 'img, video, picture, canvas, svg, iframe, [style*="background-image"]';
          style.textContent =
            `html { filter: invert(1) hue-rotate(180deg) !important; background-color: ${dark ? '#fff' : '#000'} !important; }` +
            `:is(${media}) { filter: invert(1) hue-rotate(180deg) !important; }` +
            `:is(picture, svg, [style*="background-image"]) :is(${media}) { filter: none !important; }`;
        } else {
          style.textContent = `:root { color-scheme: ${dark ? 'dark' : 'light'} !important; }` +
            (dark || !top ? '' : 'html, body { background-color: #fff; }');
        }

        observer?.observe(root, { attributes: true, attributeFilter: ['class', 'dark', 'data-theme', 'style'] });
        if (document.body) observer?.observe(document.body, { attributes: true, attributeFilter: ['class'] });
      };

      const schedule = () => { clearTimeout(timer); timer = setTimeout(apply, 120); };
      observer = new MutationObserver(schedule);
      window.__aurApply = apply;
      document.addEventListener('DOMContentLoaded', apply);
      addEventListener('load', apply);
      addEventListener('popstate', schedule);
      document.addEventListener('yt-navigate-finish', schedule);
      apply();
    })();
    """#

    static func mute(_ muted: Bool) -> String {
        """
        (() => {
          window.__aurMuted = \(muted ? "true" : "false");
          const apply = () => {
            if (!window.__aurMuted) return;
            document.querySelectorAll('video, audio').forEach(el => {
              el.muted = true;
            });
          };
          if (window.__aurMuted) {
            apply();
            if (!window.__aurMuteObs) {
              window.__aurMuteObs = new MutationObserver(apply);
              window.__aurMuteObs.observe(document.documentElement || document, { childList: true, subtree: true });
            }
          } else {
            if (window.__aurMuteObs) {
              window.__aurMuteObs.disconnect();
              window.__aurMuteObs = null;
            }
            document.querySelectorAll('video, audio').forEach(el => {
              el.muted = false;
            });
          }
        })();
        """
    }

    /// Reports whether the user is typing in the page, so single-key shortcuts stay out of the way.
    static let focusTracker = #"""
    (() => {
      const editable = el => !!el && (el.isContentEditable || /^(INPUT|TEXTAREA|SELECT)$/.test(el.tagName));
      const report = value => window.webkit?.messageHandlers?.aurFocus?.postMessage(value);
      addEventListener('focusin', e => report(editable(e.composedPath()[0])), true);
      addEventListener('focusout', () => report(false), true);
    })();
    """#

    static func privacy(seed: UInt32, fingerprinting: Bool, webRTC: Bool) -> String {
        "const SEED = \(seed), FP = \(fingerprinting), NORTC = \(webRTC);\n" + privacyBody
    }

    private static let privacyBody = #"""
    const getter = (proto, name, value) => {
      try { Object.defineProperty(proto, name, { get: () => value, configurable: true }); } catch (e) {}
    };
    const replace = (obj, name, value) => {
      try { Object.defineProperty(obj, name, { value, configurable: true, writable: true }); } catch (e) {}
    };

    getter(Navigator.prototype, 'doNotTrack', '1');
    getter(Navigator.prototype, 'globalPrivacyControl', true);
    getter(Navigator.prototype, 'webdriver', false);
    replace(Navigator.prototype, 'sendBeacon', () => true);
    for (const name of ['getBattery', 'bluetooth', 'usb', 'serial', 'hid', 'requestMIDIAccess', 'geolocation']) {
      if (name in navigator) getter(Navigator.prototype, name, undefined);
    }
    const denied = () => Promise.reject(new DOMException('Blocked', 'NotAllowedError'));
    if (window.Clipboard) { replace(Clipboard.prototype, 'readText', denied); replace(Clipboard.prototype, 'read', denied); }
    if (window.MediaDevices) replace(MediaDevices.prototype, 'getUserMedia', denied);

    const addMeta = () => {
      const head = document.head;
      if (!head || document.getElementById('aur-referrer')) return;
      const meta = document.createElement('meta');
      meta.id = 'aur-referrer';
      meta.name = 'referrer';
      meta.content = 'strict-origin';
      head.appendChild(meta);
    };
    addMeta();
    document.addEventListener('DOMContentLoaded', addMeta);

    if (NORTC) {
      for (const name of ['RTCPeerConnection', 'webkitRTCPeerConnection', 'RTCDataChannel']) {
        replace(window, name, undefined);
      }
    }

    if (FP) {
      if ('hardwareConcurrency' in navigator) getter(Navigator.prototype, 'hardwareConcurrency', 8);
      if ('deviceMemory' in navigator) getter(Navigator.prototype, 'deviceMemory', 8);
      getter(Screen.prototype, 'colorDepth', 24);
      getter(Screen.prototype, 'pixelDepth', 24);

      const bit = i => (Math.imul(i ^ SEED, 2654435761) >>> 31);
      const noise = data => { for (let i = 0; i < data.length; i += 4 * 97) data[i] ^= bit(i); };
      const small = c => c.width > 0 && c.height > 0 && c.width * c.height <= 262144;

      const C2D = window.CanvasRenderingContext2D;
      const rawRead = C2D && C2D.prototype.getImageData;
      if (rawRead) {
        replace(C2D.prototype, 'getImageData', function (...args) {
          const image = rawRead.apply(this, args);
          if (image.width * image.height <= 262144) noise(image.data);
          return image;
        });
        const noisyCopy = source => {
          if (!small(source)) return source;
          const copy = document.createElement('canvas');
          copy.width = source.width;
          copy.height = source.height;
          const context = copy.getContext('2d');
          context.drawImage(source, 0, 0);
          const image = rawRead.call(context, 0, 0, copy.width, copy.height);
          noise(image.data);
          context.putImageData(image, 0, 0);
          return copy;
        };
        for (const name of ['toDataURL', 'toBlob']) {
          const raw = HTMLCanvasElement.prototype[name];
          replace(HTMLCanvasElement.prototype, name, function (...args) {
            return raw.apply(noisyCopy(this), args);
          });
        }
      }

      for (const type of [window.WebGLRenderingContext, window.WebGL2RenderingContext]) {
        if (!type) continue;
        const raw = type.prototype.getParameter;
        replace(type.prototype, 'getParameter', function (p) {
          if (p === 0x9245) return 'Apple Inc.';
          if (p === 0x9246) return 'Apple GPU';
          return raw.call(this, p);
        });
      }

      if (window.AudioBuffer) {
        const raw = AudioBuffer.prototype.getChannelData;
        const done = new WeakSet();
        replace(AudioBuffer.prototype, 'getChannelData', function (channel) {
          const data = raw.call(this, channel);
          if (!done.has(data)) {
            done.add(data);
            for (let i = 0; i < data.length; i += 101) data[i] += bit(i) * 1e-7;
          }
          return data;
        });
      }
      if (window.AnalyserNode) {
        const raw = AnalyserNode.prototype.getFloatFrequencyData;
        replace(AnalyserNode.prototype, 'getFloatFrequencyData', function (array) {
          raw.call(this, array);
          for (let i = 0; i < array.length; i += 13) array[i] += bit(i) * 1e-3;
        });
      }
    }
    """#
}

/// WKUserContentController retains its handlers, so forward weakly.
private final class FocusRelay: NSObject, WKScriptMessageHandler {
    weak var session: WebStreamSession?

    init(session: WebStreamSession) { self.session = session }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        session?.isEditingText = message.body as? Bool ?? false
    }
}


// MARK: - Vault-Locked Stream Bookmarks

struct SavedStreamItem: Codable, Identifiable, Equatable, Sendable {
    let id: UUID
    let title: String
    let urlString: String
    let addedAt: Date

    var url: URL? { URL(string: urlString) }
}

@MainActor
@Observable
final class SavedStreamStore {
    static let shared = SavedStreamStore()

    private(set) var items: [SavedStreamItem] = []

    private var fileURL: URL {
        URL.applicationSupportDirectory
            .appending(path: "AURORA", directoryHint: .isDirectory)
            .appending(path: "saved-streams.json")
    }

    init() {
        load()
    }

    func contains(url: URL) -> Bool {
        let cleaned = URLHygiene.clean(url).absoluteString
        return items.contains { $0.urlString == cleaned }
    }

    func toggle(url: URL, title: String? = nil) {
        let cleaned = URLHygiene.clean(url)
        let key = cleaned.absoluteString
        if let idx = items.firstIndex(where: { $0.urlString == key }) {
            items.remove(at: idx)
        } else {
            let displayTitle = title?.trimmingCharacters(in: .whitespacesAndNewlines)
            let finalTitle = (displayTitle?.isEmpty == false ? displayTitle : nil) ?? cleaned.host ?? key
            items.insert(SavedStreamItem(id: UUID(), title: finalTitle, urlString: key, addedAt: Date()), at: 0)
        }
        save()
    }

    func remove(id: UUID) {
        items.removeAll { $0.id == id }
        save()
    }

    func rename(id: UUID, title: String) {
        let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, let index = items.firstIndex(where: { $0.id == id }) else { return }
        let old = items[index]
        items[index] = SavedStreamItem(id: old.id, title: name, urlString: old.urlString, addedAt: old.addedAt)
        save()
    }

    private static let keychainService = "com.aurora.saved-streams"
    private static let keychainAccount = "aes256-key"

    private func load() {
        guard let data = try? Data(contentsOf: fileURL) else { return }

        if let key = loadOrCreateKey(createIfMissing: false),
           let sealed = try? AES.GCM.SealedBox(combined: data),
           let decrypted = try? AES.GCM.open(sealed, using: key),
           let decoded = try? JSONDecoder().decode([SavedStreamItem].self, from: decrypted) {
            items = decoded
            return
        }

        // Transparently migrate legacy plaintext saved-streams.json to AES-GCM at rest.
        if let decoded = try? JSONDecoder().decode([SavedStreamItem].self, from: data) {
            items = decoded
            save()
        }
    }

    private func save() {
        let dir = fileURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        guard let plaintext = try? JSONEncoder().encode(items) else { return }
        guard let key = loadOrCreateKey(createIfMissing: true),
              let sealed = try? AES.GCM.seal(plaintext, using: key),
              let combined = sealed.combined else { return }
        try? combined.write(to: fileURL, options: [.atomic, .completeFileProtection])
    }

    private func loadOrCreateKey(createIfMissing: Bool) -> SymmetricKey? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.keychainService,
            kSecAttrAccount as String: Self.keychainAccount,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: AnyObject?
        if SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
           let keyData = result as? Data, keyData.count == 32 {
            return SymmetricKey(data: keyData)
        }
        guard createIfMissing else { return nil }

        let newKey = SymmetricKey(size: .bits256)
        let keyData = newKey.withUnsafeBytes { Data($0) }
        let addQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.keychainService,
            kSecAttrAccount as String: Self.keychainAccount,
            kSecValueData as String: keyData,
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        ]
        let status = SecItemAdd(addQuery as CFDictionary, nil)
        return status == errSecSuccess ? newKey : nil
    }
}

// MARK: - WebConnect Floating Mini Player

@MainActor
final class WebStreamMiniPlayerController: NSObject, NSWindowDelegate {
    private var panel: NSPanel?
    private var onCloseCallback: (() -> Void)?
    private weak var hostedSession: WebStreamSession?

    var isPresented: Bool { panel?.isVisible == true }

    func show(session: WebStreamSession, onClose: @escaping () -> Void) {
        onCloseCallback = onClose
        hostedSession = session
        if let existing = panel {
            existing.title = session.url.host ?? "WebConnect"
            existing.makeKeyAndOrderFront(nil)
            return
        }

        let newPanel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 480, height: 290),
            styleMask: [.titled, .closable, .resizable, .utilityWindow, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        newPanel.title = session.url.host ?? "WebConnect"
        newPanel.isFloatingPanel = true
        newPanel.level = .floating
        newPanel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        newPanel.isReleasedWhenClosed = false
        newPanel.minSize = NSSize(width: 280, height: 180)
        newPanel.delegate = self

        let hosting = NSHostingView(rootView: WebStreamMiniContent(session: session) { [weak self] in
            self?.close(notify: true)
        })
        newPanel.contentView = hosting
        newPanel.center()
        newPanel.makeKeyAndOrderFront(nil)
        panel = newPanel
    }

    func close(notify: Bool = false) {
        guard let panel else { return }
        let cb = notify ? onCloseCallback : nil
        onCloseCallback = nil
        panel.delegate = nil
        panel.contentView = nil
        panel.orderOut(nil)
        self.panel = nil
        self.hostedSession = nil
        cb?()
    }

    func windowWillClose(_ notification: Notification) {
        let cb = onCloseCallback
        onCloseCallback = nil
        panel?.delegate = nil
        panel?.contentView = nil
        panel = nil
        hostedSession = nil
        cb?()
    }
}

private struct WebStreamMiniContent: View {
    let session: WebStreamSession
    let onReturn: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Text(session.url.host ?? "WebConnect")
                    .font(.system(size: 11, weight: .medium))
                    .lineLimit(1)
                Spacer()
                Button {
                    session.toggleMute()
                } label: {
                    Image(systemName: session.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                        .font(.system(size: 11))
                }
                .buttonStyle(.plain)
                .help(session.isMuted ? "Unmute" : "Mute")

                Button {
                    onReturn()
                } label: {
                    Image(systemName: "pip.exit")
                        .font(.system(size: 11))
                }
                .buttonStyle(.plain)
                .help("Return to window")
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(Color(nsColor: session.theme.backgroundColor).opacity(0.95))
            .foregroundStyle(Color.primary)

            WebViewHost(webView: session.webView)
                .id(session.generation)
        }
        .environment(\.colorScheme, session.theme.colorScheme)
    }
}

// MARK: - Session

@MainActor
@Observable
final class WebStreamSession: NSObject, WKNavigationDelegate, WKUIDelegate {
    let url: URL
    private(set) var isAdBlockEnabled = true
    private(set) var theme: WebConnectTheme
    private(set) var isMuted = false
    private(set) var isAntiFingerprintingEnabled = PrivacyDefaults.bool(PrivacyDefaults.fingerprinting)
    private(set) var isWebRTCBlocked = PrivacyDefaults.bool(PrivacyDefaults.webRTC)
    private(set) var blockedCount = 0
    var hasSiteThemeOverride: Bool { WebConnectTheme.override(forHost: url.host) != nil }
    private(set) var ruleCount = 0
    /// Changes when the web view is replaced.
    private(set) var generation = 0
    var errorMessage: String?
    private(set) var currentURL: URL?
    private(set) var canGoBack = false
    private(set) var canGoForward = false
    @ObservationIgnored private var navigationObservations: [NSKeyValueObservation] = []

    @ObservationIgnored private(set) var webView: WKWebView
    @ObservationIgnored var isEditingText = false
    @ObservationIgnored private var seed = UInt32.random(in: .min ... .max)
    @ObservationIgnored private var lists: [WKContentRuleList] = []
    @ObservationIgnored private var listRevision = -1
    @ObservationIgnored private var startedGeneration = -1
    @ObservationIgnored private var didFinishFirstLoad = false
    @ObservationIgnored private var lastCleaned: URL?
    @ObservationIgnored private var isClosed = false

    private static let themeWorld = WKContentWorld.world(name: "AuroraTheme")

    init(url: URL) {
        let cleaned = URLHygiene.clean(url)
        self.url = cleaned
        self.theme = WebConnectTheme.resolved(forHost: cleaned.host)
        webView = Self.makeWebView()
        super.init()
        configure(webView)
    }

    private static func makeWebView() -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.mediaTypesRequiringUserActionForPlayback = []
        configuration.preferences.isElementFullscreenEnabled = false
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        configuration.allowsAirPlayForMediaPlayback = false
        configuration.applicationNameForUserAgent = "Version/18.0 Safari/605.1.15"
        return WKWebView(frame: .zero, configuration: configuration)
    }

    private func configure(_ view: WKWebView) {
        view.navigationDelegate = self
        view.uiDelegate = self
        view.allowsBackForwardNavigationGestures = false
        view.allowsLinkPreview = false
        view.configuration.userContentController.add(FocusRelay(session: self),
                                                     contentWorld: Self.themeWorld, name: "aurFocus")
        applyAppearance(to: view)
        observeNavigation(of: view)
    }

    /// KVO also catches in-page (pushState) navigation, which delegate callbacks miss.
    private func observeNavigation(of view: WKWebView) {
        let changed: @Sendable () -> Void = { [weak self] in
            // WebKit posts these changes on the main thread.
            MainActor.assumeIsolated { self?.syncNavigationState() }
        }
        // Replacing the array invalidates the previous web view's observations.
        navigationObservations = [
            view.observe(\.url) { _, _ in changed() },
            view.observe(\.canGoBack) { _, _ in changed() },
            view.observe(\.canGoForward) { _, _ in changed() }
        ]
        syncNavigationState()
    }

    private func syncNavigationState() {
        currentURL = webView.url
        canGoBack = webView.canGoBack
        canGoForward = webView.canGoForward
    }

    // Back and Forward still pass through the lockdown policy below.
    func goBack() { webView.goBack() }
    func goForward() { webView.goForward() }

    func reloadPage() {
        guard !isClosed else { return }
        errorMessage = nil
        if webView.url == nil { load() } else { webView.reload() }
    }

    private func applyAppearance(to view: WKWebView) {
        view.appearance = theme.appearance
        view.underPageBackgroundColor = theme.backgroundColor
    }

    /// The only place scripts and rule lists are installed, so one toggle never wipes another.
    private func installContent() async {
        let blocker = StreamAdBlocker.shared
        if isAdBlockEnabled, listRevision != blocker.revision {
            let compiled = await blocker.compiled()
            lists = compiled.lists
            ruleCount = compiled.ruleCount
            listRevision = compiled.failures.isEmpty ? blocker.revision : -1
            if !compiled.failures.isEmpty {
                errorMessage = "Some block lists failed: " + compiled.failures.joined(separator: "; ")
            }
        }
        let controller = webView.configuration.userContentController
        controller.removeAllContentRuleLists()
        if isAdBlockEnabled { lists.forEach { controller.add($0) } }
        installScripts()
    }

    private func installScripts() {
        let controller = webView.configuration.userContentController
        controller.removeAllUserScripts()
        func add(_ source: String, world: WKContentWorld) {
            controller.addUserScript(WKUserScript(source: source, injectionTime: .atDocumentStart,
                                                  forMainFrameOnly: false, in: world))
        }
        // Wrapped in a function so its constants stay private to the script.
        let privacy = WebScripts.privacy(seed: seed, fingerprinting: isAntiFingerprintingEnabled,
                                         webRTC: isWebRTCBlocked)
        add("(() => {\n\(privacy)\n})();", world: .page)
        if isAdBlockEnabled { add(StreamAdBlocker.scriptlets, world: .page) }
        add(WebScripts.theme(theme), world: Self.themeWorld)
        if isMuted { add(WebScripts.mute(true), world: .page) }
        add(WebScripts.focusTracker, world: Self.themeWorld)
    }

    func start() async {
        guard !isClosed, startedGeneration != generation else { return }
        startedGeneration = generation
        let current = generation
        await installContent()
        guard !isClosed, current == generation else { return }
        load()
    }

    private func load() {
        didFinishFirstLoad = false
        errorMessage = nil
        isEditingText = false
        webView.load(URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData))
    }

    private func reload() async {
        await installContent()
        guard !isClosed else { return }
        load()
    }

    func toggleAdBlock() async {
        isAdBlockEnabled.toggle()
        await reload()
    }

    func setTheme(_ newTheme: WebConnectTheme) {
        guard newTheme != theme else { return }
        theme = newTheme
        WebConnectTheme.setOverride(newTheme, forHost: url.host)
        applyAppearance(to: webView)
        installScripts()
        // Restyle the current page without reloading, so playback continues.
        webView.evaluateJavaScript(WebScripts.theme(newTheme), in: nil, in: Self.themeWorld,
                                   completionHandler: nil)
    }

    func clearSiteThemeOverride() {
        WebConnectTheme.setOverride(nil, forHost: url.host)
        let global = WebConnectTheme.stored
        theme = global
        applyAppearance(to: webView)
        installScripts()
        webView.evaluateJavaScript(WebScripts.theme(global), in: nil, in: Self.themeWorld,
                                   completionHandler: nil)
    }

    func toggleMute() {
        isMuted.toggle()
        installScripts()
        webView.evaluateJavaScript(WebScripts.mute(isMuted), completionHandler: nil)
    }

    func reloadRules() async {
        listRevision = -1
        await reload()
    }

    var cleanedCurrentURL: URL {
        URLHygiene.clean(currentURL ?? url)
    }

    func setAntiFingerprinting(_ enabled: Bool) async {
        isAntiFingerprintingEnabled = enabled
        UserDefaults.standard.set(enabled, forKey: PrivacyDefaults.fingerprinting)
        await reload()
    }

    func setWebRTCBlocked(_ blocked: Bool) async {
        isWebRTCBlocked = blocked
        UserDefaults.standard.set(blocked, forKey: PrivacyDefaults.webRTC)
        await reload()
    }

    /// Fresh web view, data store and noise seed. Your IP address does not change.
    func reset() async {
        guard !isClosed else { return }
        let old = webView
        webView = Self.makeWebView()
        configure(webView)
        seed = .random(in: .min ... .max)
        blockedCount = 0
        lastCleaned = nil
        generation += 1
        destroy(old)
        await start()
    }

    func close() {
        guard !isClosed else { return }
        isClosed = true
        navigationObservations = []
        destroy(webView)
    }

    private func destroy(_ view: WKWebView) {
        view.stopLoading()
        view.navigationDelegate = nil
        view.uiDelegate = nil
        let controller = view.configuration.userContentController
        controller.removeAllScriptMessageHandlers()
        controller.removeAllUserScripts()
        view.loadHTMLString("", baseURL: nil)
        view.removeFromSuperview()
        let store = view.configuration.websiteDataStore
        Task {
            await store.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(),
                                   modifiedSince: .distantPast)
        }
    }

    // MARK: Lockdown: a player, not a browser

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard let target = action.request.url, let scheme = target.scheme?.lowercased(),
              ["http", "https", "about", "blob", "data"].contains(scheme),
              !action.shouldPerformDownload else { return refuse() }
        // A nil target frame means a new window.
        guard let frame = action.targetFrame else { return refuse() }
        guard scheme == "http" || scheme == "https" else { return .allow }
        if isAdBlockEnabled, StreamAdBlocker.shared.isBlockedHost(target.host ?? "") { return refuse() }
        guard frame.isMainFrame else { return .allow }

        let leavesSite = URLHygiene.site(target.host) != URLHygiene.site(webView.url?.host ?? url.host)
        if leavesSite, action.navigationType == .linkActivated || didFinishFirstLoad { return refuse() }

        let cleaned = URLHygiene.clean(target)
        if cleaned != target, cleaned != lastCleaned, action.request.httpMethod == "GET" {
            lastCleaned = cleaned
            webView.load(URLRequest(url: cleaned))
            return .cancel
        }
        return .allow
    }

    func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse) async -> WKNavigationResponsePolicy {
        response.canShowMIMEType ? .allow : .cancel
    }

    private func refuse() -> WKNavigationActionPolicy {
        blockedCount += 1
        return .cancel
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        didFinishFirstLoad = true
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) {
        let code = (error as NSError).code
        // 102 is "frame load interrupted", which our own cancellations produce.
        if code != NSURLErrorCancelled && code != 102 { errorMessage = error.localizedDescription }
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        errorMessage = "The page stopped responding. Use Reset Session."
    }

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        blockedCount += 1
        return nil
    }

    func webView(_ webView: WKWebView, runOpenPanelWith parameters: WKOpenPanelParameters,
                 initiatedByFrame frame: WKFrameInfo) async -> [URL]? {
        nil
    }
}

// MARK: - Views

private struct WebViewHost: NSViewRepresentable {
    let webView: WKWebView
    func makeNSView(context: Context) -> WKWebView { webView }
    func updateNSView(_ nsView: WKWebView, context: Context) {}
}

/// Local button so icons stay legible on both the dark and light bar.
private struct BarButton: View {
    let symbol: String
    let help: String
    var isActive = false
    var isDisabled = false
    var tint: Color?
    var size: CGFloat = 30
    let action: () -> Void

    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size * 0.43, weight: .semibold))
                .foregroundStyle(tint ?? Color.primary)
                .frame(width: size, height: size)
                .background(Circle().fill(Color.primary.opacity(isActive ? 0.16 : (isHovering && !isDisabled ? 0.09 : 0))))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
        .opacity(isDisabled ? 0.35 : 1)
        .onHover { isHovering = $0 }
        .help(help)
        .accessibilityLabel(help)
    }
}

/// The bar sits above the web view, never on top of it, so it is not recorded.
struct WebStreamView: View {
    let session: WebStreamSession
    let recorder: StreamRecorder
    let isViewerExpanded: Bool
    var isMiniPlayerPresented: Bool = false
    var onToggleMiniPlayer: (() -> Void)? = nil
    let onToggleExpanded: () -> Void
    let onClose: () -> Void

    @State private var keyMonitor = WindowKeyMonitor()
    // Key handlers outlive the body that created them, so mirror the changing input into state.
    @State private var isExpanded = false

    var body: some View {
        VStack(spacing: 0) {
            bar
                .padding(.leading, 84) // clear of traffic lights and the sidebar reveal edge
                .padding(.trailing, 12)
                .padding(.vertical, 8)

            WebViewHost(webView: session.webView)
                .id(session.generation)
        }
        .background(Color(nsColor: session.theme.backgroundColor))
        .environment(\.colorScheme, session.theme.colorScheme)
        .task(id: ObjectIdentifier(session)) { await session.start() }
        .onChange(of: isViewerExpanded, initial: true) { _, value in isExpanded = value }
        .onAppear { startKeys() }
        .onDisappear {
            keyMonitor.stop()
            if !isMiniPlayerPresented {
                Task { await recorder.stop() }
                session.close()
            }
        }
    }

    private var bar: some View {
        HStack(spacing: 10) {
            HStack(spacing: 2) {
                BarButton(symbol: "xmark", help: "Close stream (Esc)") { close() }
                BarButton(symbol: "chevron.left", help: "Back",
                          isDisabled: !session.canGoBack) { session.goBack() }
                BarButton(symbol: "chevron.right", help: "Forward",
                          isDisabled: !session.canGoForward) { session.goForward() }
                BarButton(symbol: "arrow.clockwise", help: "Reload page",
                          isDisabled: recorder.isRecording) { session.reloadPage() }
            }

            addressField

            recordingStatus

            if let message = recorder.errorMessage ?? session.errorMessage {
                Label(message, systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 11))
                    .foregroundStyle(.orange)
                    .lineLimit(2)
                    .frame(maxWidth: 180, alignment: .leading)
                    .help(message)
            }

            HStack(spacing: 2) {
                privacyMenu
                BarButton(symbol: session.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill",
                          help: session.isMuted ? "Unmute (M)" : "Mute (M)",
                          isActive: session.isMuted) { session.toggleMute() }
                BarButton(symbol: session.theme == .dark ? "moon.fill" : "sun.max.fill",
                          help: "Dark or light theme (T)") { toggleTheme() }
                if let onToggleMiniPlayer {
                    BarButton(symbol: isMiniPlayerPresented ? "pip.exit" : "pip.enter",
                              help: "Mini Player",
                              isActive: isMiniPlayerPresented,
                              isDisabled: recorder.isRecording) { onToggleMiniPlayer() }
                }
                BarButton(symbol: isViewerExpanded ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right",
                          help: "Theater mode (F)") { onToggleExpanded() }
                BarButton(symbol: recorder.isRecording ? "stop.circle.fill" : "record.circle",
                          help: recorder.isRecording ? "Stop recording (R)" : "Record (R)",
                          isActive: recorder.isRecording,
                          isDisabled: recorder.isBusy,
                          tint: recorder.isRecording ? .red : nil) { toggleRecording() }
            }
        }
        .foregroundStyle(Color.primary)
        .padding(6)
        .background {
            if session.theme == .dark {
                AppleTVGlassBackground()
            } else {
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(Color(white: 0.96))
                    .strokeBorder(Color.black.opacity(0.10))
                    .shadow(color: .black.opacity(0.10), radius: 10, y: 4)
            }
        }
    }

    /// Read-only on purpose: the session is locked to one site.
    private var addressField: some View {
        let url = session.cleanedCurrentURL
        let isSecure = url.scheme?.lowercased() == "https"
        let isBookmarked = SavedStreamStore.shared.contains(url: url)
        return HStack(spacing: 6) {
            BarButton(symbol: session.isAdBlockEnabled ? "shield.lefthalf.filled" : "shield.slash",
                      help: session.isAdBlockEnabled
                          ? "Ad blocker on, \(session.ruleCount) rules (B)"
                          : "Ad blocker off (B)",
                      isDisabled: recorder.isRecording,
                      tint: session.isAdBlockEnabled ? .green : .secondary,
                      size: 24) { toggleAdBlock() }
            Image(systemName: isSecure ? "lock.fill" : "exclamationmark.triangle.fill")
                .font(.system(size: 10))
                .foregroundStyle(isSecure ? Color.secondary : Color.orange)
                .help(isSecure ? "This page address uses HTTPS" : "This page address is not using HTTPS")
                .accessibilityLabel(isSecure ? "HTTPS" : "Not secure")
            (Text(url.host ?? url.absoluteString).foregroundStyle(.primary)
             + Text(url.host == nil ? "" : url.path).foregroundStyle(.secondary))
                .font(.system(size: 12, weight: .medium))
                .lineLimit(1)
                .truncationMode(.tail)
                .textSelection(.enabled)
                .help(url.absoluteString)
                .frame(maxWidth: .infinity, alignment: .leading)
            BarButton(symbol: isBookmarked ? "bookmark.fill" : "bookmark",
                      help: isBookmarked ? "Remove from Vault Bookmarks" : "Save to Vault Bookmarks",
                      size: 24) { toggleBookmark() }
        }
        .padding(.horizontal, 4)
        .frame(minWidth: 140, maxWidth: .infinity)
        .frame(height: 30)
        .background(Capsule().fill(Color.primary.opacity(0.07)))
        .overlay(Capsule().strokeBorder(Color.primary.opacity(0.10)))
    }

    @ViewBuilder
    private var recordingStatus: some View {
        if recorder.isRecording {
            HStack(spacing: 6) {
                Image(systemName: "circle.fill")
                    .font(.system(size: 7))
                    .foregroundStyle(.red)
                    .symbolEffect(.pulse, options: .repeating)
                Text(recorder.formattedDuration)
                    .font(.system(size: 11, weight: .semibold).monospacedDigit())
                if let size = recorder.formattedFileSize {
                    Text(size)
                        .font(.system(size: 11).monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
            .fixedSize()
            .padding(.horizontal, 10)
            .frame(height: 26)
            .background(Capsule().fill(Color.red.opacity(0.14)))
            .overlay(Capsule().strokeBorder(Color.red.opacity(0.30)))
            .accessibilityElement(children: .combine)
        } else if recorder.lastSavedURL != nil {
            HStack(spacing: 8) {
                Button {
                    recorder.revealLastRecording()
                } label: {
                    Label("Show in Finder", systemImage: "folder")
                        .font(.system(size: 11, weight: .medium))
                }
                .buttonStyle(.plain)
                Button {
                    recorder.dismissLastSaved()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(.secondary)
                        .frame(width: 16, height: 16)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .help("Dismiss")
                .accessibilityLabel("Dismiss")
            }
            .fixedSize()
            .padding(.leading, 10)
            .padding(.trailing, 6)
            .frame(height: 26)
            .background(Capsule().fill(Color.primary.opacity(0.08)))
            .overlay(Capsule().strokeBorder(Color.primary.opacity(0.10)))
        }
    }

    private var privacyMenu: some View {
        Menu {
            Text("Temporary session: nothing is saved")
            Text("\(session.blockedCount) popups or redirects refused")
            Text(session.isAdBlockEnabled ? "\(session.ruleCount) block rules active" : "Ad blocker off")
            Divider()
            Toggle("Anti-fingerprinting", isOn: Binding(
                get: { session.isAntiFingerprintingEnabled },
                set: { value in Task { await session.setAntiFingerprinting(value) } }))
                .disabled(recorder.isRecording)
            Toggle("Block WebRTC", isOn: Binding(
                get: { session.isWebRTCBlocked },
                set: { value in Task { await session.setWebRTCBlocked(value) } }))
                .disabled(recorder.isRecording)
            if session.hasSiteThemeOverride {
                Button("Reset Site Theme to Global") {
                    session.clearSiteThemeOverride()
                }
            }
            Divider()
            Button("Copy Cleaned URL") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(session.cleanedCurrentURL.absoluteString, forType: .string)
            }
            Button("Clear Session and Reload") {
                Task { await session.reset() }
            }
            .disabled(recorder.isRecording)
            Divider()
            Button("Import Filter List…") {
                importFilterList()
            }
            .disabled(recorder.isRecording)
            if StreamAdBlocker.shared.hasImportedFilters {
                Button("Clear Imported Filters", role: .destructive) {
                    try? StreamAdBlocker.shared.clearImportedFilters()
                    Task { await session.reloadRules() }
                }
                .disabled(recorder.isRecording)
            }
        } label: {
            Image(systemName: "eye.slash")
                .font(.system(size: 13, weight: .semibold))
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .frame(width: 30, height: 30)
        .help("Privacy mode active. Your IP address is still visible to sites.")
        .accessibilityLabel("Privacy options")
    }

    private func toggleBookmark() {
        SavedStreamStore.shared.toggle(url: session.cleanedCurrentURL, title: session.webView.title)
    }

    private func startKeys() {
        keyMonitor.start { event in
            guard event.modifierFlags.intersection([.command, .control, .option]).isEmpty else { return false }
            guard !session.isEditingText else { return false }
            if event.keyCode == 53 {
                if isExpanded { onToggleExpanded() } else { close() }
                return true
            }
            switch event.charactersIgnoringModifiers?.lowercased() {
            case "r": toggleRecording()
            case "b": if !recorder.isRecording { toggleAdBlock() }
            case "t": toggleTheme()
            case "m": session.toggleMute()
            case "f": onToggleExpanded()
            default: return false
            }
            return true
        }
    }

    private func toggleRecording() {
        Task { await recorder.toggleWeb(view: session.webView) }
    }

    private func toggleAdBlock() {
        Task { await session.toggleAdBlock() }
    }

    private func toggleTheme() {
        session.setTheme(session.theme == .dark ? .light : .dark)
    }

    private func importFilterList() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.plainText, .data]
        panel.allowsMultipleSelection = false
        panel.message = "Choose an EasyList or uBlock-style .txt filter list to import."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let text = try String(contentsOf: url, encoding: .utf8)
            try StreamAdBlocker.shared.importFilterList(text)
            Task { await session.reloadRules() }
        } catch {
            session.errorMessage = "Filter import failed: \(error.localizedDescription)"
        }
    }

    private func close() {
        Task {
            await recorder.stop()
            onClose()
        }
    }
}

/// Drop into the existing LibMPV player bar.
struct NativeRecordButton: View {
    let recorder: StreamRecorder
    let engine: any StreamRecordingEngine

    var body: some View {
        AppleTVIconButton(systemImage: recorder.isRecording ? "stop.circle.fill" : "record.circle",
                          isActive: recorder.isRecording,
                          isDisabled: recorder.isBusy,
                          helpText: "Record stream") {
            Task { await recorder.toggleNative(engine: engine) }
        }
    }
}

struct WebConnectSheetView: View {
    @Bindable var container: AppContainer
    @Environment(\.dismiss) private var dismiss
    @AppStorage(WebConnectTheme.defaultsKey) private var theme: WebConnectTheme = .dark
    @FocusState private var isFieldFocused: Bool
    @State private var didSubmit = false
    @State private var showVaultBookmarks = false
    @State private var isVaultUnlocked = false
    @State private var vaultPassword = ""
    @State private var vaultError: String?
    @State private var renamingID: UUID?
    @State private var renameText = ""

    private var trimmedURL: String {
        container.webConnectURLInput.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var isValidURL: Bool {
        StreamURLRouter.route(trimmedURL) != nil
    }

    private var showsError: Bool {
        !trimmedURL.isEmpty && !isValidURL
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Label("WebConnect", systemImage: "globe")
                    .font(.title3.weight(.semibold))
                    .accessibilityAddTraits(.isHeader)
                Text("Private session with ad blocking, anti-fingerprinting, and recording.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    HStack(spacing: 7) {
                        Image(systemName: "link")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                        TextField(
                            "Live stream URL",
                            text: $container.webConnectURLInput,
                            prompt: Text(verbatim: "https://youtube.com/live/… or twitch.tv/channel")
                        )
                        .labelsHidden()
                        .textFieldStyle(.plain)
                        .autocorrectionDisabled()
                        .focused($isFieldFocused)
                        .onSubmit(submit)
                        .accessibilityLabel("WebConnect URL")
                    }
                    .padding(.horizontal, 12)
                    .frame(height: 30)
                    .background(Capsule().fill(Color.primary.opacity(0.05)))
                    .overlay(Capsule().strokeBorder(
                        isFieldFocused ? Color.accentColor.opacity(0.7) : Color.primary.opacity(0.10),
                        lineWidth: isFieldFocused ? 2 : 1))

                    Button("Paste", action: paste)
                }

                Label("Enter a valid stream or website URL.", systemImage: "exclamationmark.circle")
                    .font(.caption)
                    .foregroundStyle(Color(nsColor: .systemRed))
                    .fixedSize(horizontal: false, vertical: true)
                    .opacity(showsError ? 1 : 0)
                    .accessibilityHidden(!showsError)
            }

            HStack {
                Text("Theme")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Picker("Theme", selection: $theme) {
                    ForEach(WebConnectTheme.allCases, id: \.self) { item in
                        Text(item.title).tag(item)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                Spacer()
                Text("IP remains visible without a VPN.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Divider()

            savedStreams

            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                // No default shortcut while renaming, so Return saves the name instead of connecting.
                Button("Connect", action: submit)
                    .keyboardShortcut(renamingID == nil ? .defaultAction : nil)
                    .buttonStyle(.borderedProminent)
                    .disabled(!isValidURL)
            }
        }
        .padding(24)
        .frame(width: 460)
        .onAppear { isFieldFocused = true }
    }

    @ViewBuilder
    private var savedStreams: some View {
        let items = SavedStreamStore.shared.items
        if items.isEmpty {
            VStack(spacing: 6) {
                Image(systemName: "bookmark")
                    .font(.system(size: 20, weight: .light))
                    .foregroundStyle(.tertiary)
                Text("No saved streams yet. Use the bookmark in the address bar to keep one here.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
        } else {
            DisclosureGroup("Saved Streams (Vault)", isExpanded: $showVaultBookmarks) {
                if isVaultUnlocked {
                    ScrollView {
                        VStack(spacing: 4) {
                            ForEach(items) { item in
                                SavedStreamRow(
                                    item: item,
                                    isRenaming: renamingID == item.id,
                                    renameText: $renameText,
                                    onOpen: {
                                        container.webConnectURLInput = item.urlString
                                        renamingID = nil
                                        submit()
                                    },
                                    onRename: {
                                        renameText = item.title
                                        renamingID = item.id
                                    },
                                    onCommit: commitRename,
                                    onDelete: {
                                        if renamingID == item.id { renamingID = nil }
                                        SavedStreamStore.shared.remove(id: item.id)
                                    }
                                )
                            }
                        }
                    }
                    .frame(height: min(CGFloat(items.count) * 48, 216))
                    .padding(.top, 6)
                } else {
                    unlockControls
                        .padding(.top, 6)
                }
            }
            .font(.callout)
        }
    }

    private var unlockControls: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                SecureField("Vault password", text: $vaultPassword)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(unlockWithPassword)
                Button("Unlock", action: unlockWithPassword)
                Button {
                    Task {
                        if await container.vaultAuth.authenticateWithBiometrics(reason: "Unlock saved WebConnect streams") {
                            didUnlock()
                        } else {
                            vaultError = "Touch ID authentication failed or was canceled."
                        }
                    }
                } label: {
                    Image(systemName: "touchid")
                }
                .help("Unlock with Touch ID")
                .accessibilityLabel("Unlock with Touch ID")
            }
            if let vaultError {
                Text(vaultError)
                    .font(.caption2)
                    .foregroundStyle(.red)
            }
        }
    }

    private func unlockWithPassword() {
        if container.vaultAuth.verifyPassword(vaultPassword) {
            didUnlock()
        } else {
            vaultError = "Incorrect Vault password."
        }
    }

    private func didUnlock() {
        isVaultUnlocked = true
        vaultPassword = ""
        vaultError = nil
    }

    private func commitRename() {
        if let renamingID {
            SavedStreamStore.shared.rename(id: renamingID, title: renameText)
        }
        renamingID = nil
    }

    private func paste() {
        guard let text = NSPasteboard.general.string(forType: .string) else { return }
        container.webConnectURLInput = text.trimmingCharacters(in: .whitespacesAndNewlines)
        isFieldFocused = true
    }

    /// Return can reach both `onSubmit` and the default button, so open only once.
    private func submit() {
        guard isValidURL, !didSubmit else { return }
        didSubmit = true
        container.openWebConnectURL(trimmedURL)
        dismiss()
    }
}

private struct SavedStreamRow: View {
    let item: SavedStreamItem
    let isRenaming: Bool
    @Binding var renameText: String
    let onOpen: () -> Void
    let onRename: () -> Void
    let onCommit: () -> Void
    let onDelete: () -> Void

    @State private var isHovering = false
    @FocusState private var isNameFocused: Bool

    var body: some View {
        HStack(spacing: 8) {
            if isRenaming {
                TextField("Name", text: $renameText)
                    .textFieldStyle(.roundedBorder)
                    .focused($isNameFocused)
                    .onSubmit(onCommit)
                    .onAppear { isNameFocused = true }
                BarButton(symbol: "checkmark", help: "Save name", size: 24, action: onCommit)
            } else {
                Button(action: onOpen) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.title)
                            .font(.callout.weight(.medium))
                            .lineLimit(1)
                        Text(item.urlString)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(item.urlString)
                Group {
                    BarButton(symbol: "pencil", help: "Rename", size: 24, action: onRename)
                    BarButton(symbol: "trash", help: "Delete", size: 24, action: onDelete)
                }
                .opacity(isHovering ? 1 : 0.45)
            }
        }
        .padding(.horizontal, 10)
        .frame(height: 44)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous)
            .fill(Color.primary.opacity(isHovering ? 0.08 : 0.04)))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
            .strokeBorder(Color.primary.opacity(0.08)))
        .onHover { isHovering = $0 }
    }
}
