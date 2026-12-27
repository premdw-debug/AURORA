import Foundation
import WebKit

/// Multi-list WebKit blocking engine. Each list compiles independently, so one bad list cannot disable the rest.
@MainActor
final class StreamAdBlocker {
    static let shared = StreamAdBlocker()

    struct Compiled {
        var lists: [WKContentRuleList] = []
        var ruleCount = 0
        var failures: [String] = []
    }

    private var cached: Compiled?

    /// Bumped after an import so live sessions know to fetch the lists again.
    private(set) var revision = 0

    // MARK: Domain lists

    private static func words(_ text: String) -> [String] {
        text.split(whereSeparator: \.isWhitespace).map(String.init)
    }

    private static let adDomains = words("""
    doubleclick.net googlesyndication.com googleadservices.com adservice.google.com googletagservices.com
    imasdk.googleapis.com admob.com 2mdn.net amazon-adsystem.com adsystem.amazon.com an.facebook.com
    taboola.com outbrain.com mgid.com revcontent.com zergnet.com content.ad adblade.com
    adnxs.com adsrvr.org criteo.com criteo.net pubmatic.com rubiconproject.com openx.net casalemedia.com
    indexww.com sharethrough.com triplelift.com 3lift.com sovrn.com lijit.com contextweb.com smartadserver.com
    yieldmo.com gumgum.com teads.tv media.net adform.net bidswitch.net 33across.com sonobi.com
    emxdgt.com rhythmone.com undertone.com conversantmedia.com mathtag.com turn.com rfihub.com
    adroll.com steelhousemedia.com serving-sys.com flashtalking.com innovid.com extremereach.io
    spotxchange.com spotx.tv springserve.com freewheel.tv fwmrm.net stickyadstv.com tremorhub.com
    unrulymedia.com vidoomy.com aniview.com connatix.com primis.tech ex.co adtelligent.com
    inmobi.com applovin.com unityads.unity3d.com vungle.com chartboost.com ironsrc.com mopub.com
    moatads.com adsafeprotected.com doubleverify.com adlightning.com confiant-integrations.net
    popads.net popcash.net popmyads.com propellerads.com propellerclick.com onclickads.net onclickmax.com
    onclicka.com onclkds.com clickadu.com hilltopads.net adsterra.com adsterratools.com monetag.com
    exoclick.com exosrv.com juicyads.com trafficjunky.net trafficfactory.biz trafficstars.com tsyndicate.com
    adcash.com admaven.com ad-maven.com richads.com richpush.co evadav.com zeropark.com bidvertiser.com
    revenuehits.com yllix.com galaksion.com rollerads.com pushground.com adspyglass.com
    highperformanceformat.com highperformancecpm.com effectivecpmnetwork.com profitableratecpm.com
    a-ads.com coinzilla.com cointraffic.io bitmedia.io
    coinhive.com coin-hive.com cryptoloot.pro crypto-loot.com webminepool.com jsecoin.com minero.cc
    """)

    private static let trackerDomains = words("""
    google-analytics.com analytics.google.com googletagmanager.com app-measurement.com
    stats.g.doubleclick.net scorecardresearch.com quantserve.com quantcount.com chartbeat.com chartbeat.net
    hotjar.com hotjar.io fullstory.com logrocket.io lr-ingest.io mouseflow.com crazyegg.com inspectlet.com
    smartlook.com clarity.ms luckyorange.com sessioncam.com contentsquare.net quantummetric.com
    mixpanel.com mxpnl.com amplitude.com segment.com segment.io heapanalytics.com kissmetrics.com
    matomo.cloud statcounter.com histats.com mc.yandex.ru top.mail.ru hm.baidu.com
    newrelic.com nr-data.net sentry.io ingest.sentry.io bugsnag.com rollbar.com datadoghq-browser-agent.com
    browser-intake-datadoghq.com appdynamics.com
    fingerprintjs.com fpjs.io fpnpmcdn.net iovation.com threatmetrix.com
    demdex.net omtrdc.net adobedtm.com everesttech.net bluekai.com krxd.net exelator.com agkn.com
    crwdcntrl.net rlcdn.com tapad.com liveramp.com id5-sync.com adsymptotic.com bounceexchange.com
    connect.facebook.net analytics.twitter.com static.ads-twitter.com ads-api.twitter.com
    analytics.tiktok.com snap.licdn.com px.ads.linkedin.com ct.pinterest.com tr.snapchat.com bat.bing.com
    addthis.com sharethis.com po.st
    appsflyer.com adjust.com branch.io kochava.com optimizely.com vwo.com
    """)

    private static let annoyanceDomains = words("""
    cookielaw.org onetrust.com cookiebot.com cookie-script.com cookieyes.com osano.com iubenda.com
    privacy-center.org consentmanager.net quantcast.mgr.consensu.org fundingchoicesmessages.google.com
    onesignal.com pushwoosh.com pushcrew.com webpushr.com subscribers.com pushengage.com
    privy.com optinmonster.com sumo.com wisepops.com justuno.com
    """)

    private static let cookieBlockedDomains = words("""
    facebook.com facebook.net instagram.com twitter.com x.com linkedin.com tiktok.com pinterest.com
    reddit.com disqus.com doubleclick.net google-analytics.com bing.com
    """)

    /// Media hosts whose playback requests must never be blocked.
    private static let playbackHosts = words("""
    googlevideo.com ttvnw.net jtvnw.net live-video.net rmbl.ws akamaized.net akamaihd.net
    fastly.net llnwd.net vimeocdn.com dmcdn.net
    """)

    // MARK: Cosmetic selectors

    private static let adSelectors = [
        ".adsbygoogle", "ins.adsbygoogle", "[id^='google_ads']", "[id^='div-gpt-ad']", "[id^='taboola-']",
        ".trc_related_container", ".OUTBRAIN", "[data-ad-slot]", "[data-ad-client]", "[data-ad-unit]",
        "#ad-banner", "#ad_banner", "#adbanner", "#banner-ad", "#bottom-ad", "#sticky-ad", "#top-ad",
        ".ad-banner", ".ad-container", ".ad-wrapper", ".ad-slot", ".ad-unit", ".ad-placeholder",
        ".banner-ad", ".sticky-ad", ".sticky-ads", ".bottom-ads", ".side-ads", ".video-ad-overlay",
        ".preroll-overlay", ".popunder", "#adblock-modal", ".adblock-modal", ".adblock-overlay",
        ".adblock-notice", "#disable-adblock",
        "ytd-ad-slot-renderer", "ytd-banner-promo-renderer", "ytd-statement-banner-renderer",
        "ytd-in-feed-ad-layout-renderer", "ytd-promoted-sparkles-web-renderer", "ytd-promoted-video-renderer",
        "ytd-display-ad-renderer", "ytd-companion-slot-renderer", "ytd-player-legacy-desktop-watch-ads-renderer",
        "ytd-engagement-panel-section-list-renderer[target-id='engagement-panel-ads']",
        "ytd-mealbar-promo-renderer", "yt-mealbar-promo-renderer", "ytd-merch-shelf-renderer",
        "#player-ads", "#masthead-ad", ".ytp-ad-overlay-container", ".ytp-ad-image-overlay",
        "[data-a-target='video-ad-label']", "[data-test-selector='ad-banner-default-text']",
        ".stream-display-ad__wrapper", ".video-ad-container", ".js-video-ad", ".video-ad--container"
    ]

    private static let annoyanceSelectors = [
        "#onetrust-consent-sdk", "#onetrust-banner-sdk", "#CybotCookiebotDialog",
        "#CybotCookiebotDialogBodyUnderlay", ".qc-cmp2-container", "#qc-cmp2-container",
        "#didomi-host", ".truste_overlay", ".truste_box_overlay", "#truste-consent-track",
        "[id^='sp_message_container']", ".cc-window.cc-banner", "#cookie-banner", "#cookie-notice",
        "#cookie-law-info-bar", ".cookie-banner", ".cookie-consent", ".cookie-notice", ".gdpr-banner",
        ".fc-consent-root", "#usercentrics-root", ".onesignal-slidedown-container",
        "#onesignal-bell-container", ".newsletter-popup", ".newsletter-modal", ".subscribe-popup",
        ".consent-banner"
    ]

    // MARK: Compilation

    private typealias Rule = [String: Any]

    private static func filter(for domain: String) -> String {
        "^[a-z]+://([^/]*\\.)?" + domain.replacingOccurrences(of: ".", with: "\\.") + "[/:]"
    }

    private static func rule(_ trigger: Rule, _ type: String, selector: String? = nil) -> Rule {
        var action = ["type": type]
        action["selector"] = selector
        return ["trigger": trigger, "action": action]
    }

    private static func block(_ domains: [String], thirdPartyOnly: Bool = false) -> [Rule] {
        domains.map { domain in
            var trigger: Rule = ["url-filter": filter(for: domain)]
            if thirdPartyOnly { trigger["load-type"] = ["third-party"] }
            return rule(trigger, "block")
        }
    }

    private static func hide(_ selectors: [String]) -> [Rule] {
        // Small groups limit the damage if WebKit rejects one selector.
        stride(from: 0, to: selectors.count, by: 8).map { start -> Rule in
            let group = selectors[start..<min(start + 8, selectors.count)].joined(separator: ", ")
            return rule(["url-filter": ".*"], "css-display-none", selector: group)
        }
    }

    /// ignore-previous-rules only affects its own list, so every list ends with these.
    private static var playbackExceptions: [Rule] {
        playbackHosts.map { host -> Rule in
            let trigger: Rule = ["url-filter": filter(for: host), "resource-type": ["media", "raw"]]
            return rule(trigger, "ignore-previous-rules")
        }
    }

    private static func builtInLists() -> [(name: String, rules: [Rule])] {
        var ads = block(adDomains)
        ads += ["/vast\\.xml", "/vmap\\.xml", "/pagead/", "/prebid[^/]*\\.js"].map {
            rule(["url-filter": $0], "block")
        }
        ads += hide(adSelectors)

        var trackers = block(trackerDomains)
        let pings: Rule = ["url-filter": ".*", "resource-type": ["ping"]]
        trackers.append(rule(pings, "block"))
        trackers += cookieBlockedDomains.map { domain -> Rule in
            let trigger: Rule = ["url-filter": filter(for: domain), "load-type": ["third-party"]]
            return rule(trigger, "block-cookies")
        }
        let insecure: Rule = ["url-filter": "^http://",
                              "resource-type": ["image", "style-sheet", "script", "font"]]
        trackers.append(rule(insecure, "make-https"))

        let annoyances = block(annoyanceDomains, thirdPartyOnly: true) + hide(annoyanceSelectors)

        return [("ads", ads), ("trackers", trackers), ("annoyances", annoyances)]
    }

    func compiled() async -> Compiled {
        if let cached { return cached }
        var result = Compiled()
        var lists = Self.builtInLists()
        let imported = importedRules()
        if !imported.isEmpty { lists.append(("imported", imported)) }

        var activeIDs = Set<String>()
        for (name, rules) in lists {
            do {
                let (list, identifier) = try await compile(name: name, rules: rules + Self.playbackExceptions)
                activeIDs.insert(identifier)
                result.lists.append(list)
                result.ruleCount += rules.count
            } catch {
                result.failures.append("\(name): \(error.localizedDescription)")
            }
        }
        await pruneStaleRuleLists(keeping: activeIDs)
        if result.failures.isEmpty { cached = result }
        return result
    }

    private func compile(name: String, rules: [Rule]) async throws -> (WKContentRuleList, String) {
        let data = try JSONSerialization.data(withJSONObject: rules, options: [.sortedKeys])
        // FNV-1a: a stable identifier, so unchanged lists are reused from WebKit's cache.
        let hash = data.reduce(UInt64(14_695_981_039_346_656_037)) { ($0 ^ UInt64($1)) &* 1_099_511_628_211 }
        let identifier = "AuroraBlock-\(name)-\(String(hash, radix: 16))"
        guard let store = WKContentRuleListStore.default() else { throw CocoaError(.featureUnsupported) }
        if let existing = try? await store.contentRuleList(forIdentifier: identifier) { return (existing, identifier) }
        guard let list = try await store.compileContentRuleList(
            forIdentifier: identifier,
            encodedContentRuleList: String(decoding: data, as: UTF8.self)
        ) else { throw CocoaError(.coderInvalidValue) }
        return (list, identifier)
    }

    private func pruneStaleRuleLists(keeping activeIDs: Set<String>) async {
        guard let store = WKContentRuleListStore.default() else { return }
        let available: [String]? = await withCheckedContinuation { continuation in
            store.getAvailableContentRuleListIdentifiers { identifiers in
                continuation.resume(returning: identifiers)
            }
        }
        guard let available else { return }
        for id in available where id.hasPrefix("AuroraBlock-") && !activeIDs.contains(id) {
            try? await store.removeContentRuleList(forIdentifier: id)
        }
    }

    // MARK: Filter import (EasyList / uBlock subset)

    private var auroraSupportDirectory: URL {
        URL.applicationSupportDirectory.appending(path: "AURORA", directoryHint: .isDirectory)
    }

    private var legacyImportedFileURL: URL {
        URL.applicationSupportDirectory.appending(path: "AuroraFilters.txt")
    }

    private var importedFileURL: URL {
        auroraSupportDirectory.appending(path: "AuroraFilters.txt")
    }

    private func migrateLegacyFiltersIfNeeded() {
        let fm = FileManager.default
        guard !fm.fileExists(atPath: importedFileURL.path),
              fm.fileExists(atPath: legacyImportedFileURL.path) else { return }
        try? fm.createDirectory(at: auroraSupportDirectory, withIntermediateDirectories: true)
        try? fm.moveItem(at: legacyImportedFileURL, to: importedFileURL)
    }

    var hasImportedFilters: Bool {
        migrateLegacyFiltersIfNeeded()
        return FileManager.default.fileExists(atPath: importedFileURL.path)
    }

    /// Call with the text of a filter list the user picked. Replaces any earlier import.
    func importFilterList(_ text: String) throws {
        try FileManager.default.createDirectory(at: auroraSupportDirectory, withIntermediateDirectories: true)
        try text.write(to: importedFileURL, atomically: true, encoding: .utf8)
        cached = nil
        revision += 1
    }

    func clearImportedFilters() throws {
        migrateLegacyFiltersIfNeeded()
        if FileManager.default.fileExists(atPath: importedFileURL.path) {
            try FileManager.default.removeItem(at: importedFileURL)
        }
        cached = nil
        revision += 1
    }

    /// Supports `||domain^`, `||domain^$third-party`, `##selector` and `@@||domain^`. Other syntax is skipped.
    private func importedRules(limit: Int = 50_000) -> [Rule] {
        migrateLegacyFiltersIfNeeded()
        guard let text = try? String(contentsOf: importedFileURL, encoding: .utf8) else { return [] }
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyz0123456789.-")
        func domain(_ value: Substring) -> String? {
            let name = value.lowercased()
            guard name.contains("."), name.unicodeScalars.allSatisfy(allowed.contains) else { return nil }
            return name
        }

        var blocks: [Rule] = [], selectors: [String] = [], exceptions: [Rule] = []
        for line in text.split(whereSeparator: \.isNewline) {
            if blocks.count + selectors.count + exceptions.count >= limit { break }
            if line.hasPrefix("##") {
                let selector = line.dropFirst(2)
                // Skip procedural (uBlock-only) selectors and scriptlets.
                if selector.allSatisfy(\.isASCII), !selector.hasPrefix("+js"), !selector.contains(":has"),
                   !selector.contains(":style"), !selector.contains(":-abp"), !selector.contains(":xpath") {
                    selectors.append(String(selector))
                }
                continue
            }
            let isException = line.hasPrefix("@@")
            let body = isException ? line.dropFirst(2) : line
            guard body.hasPrefix("||"), let caret = body.firstIndex(of: "^"),
                  let name = domain(body[body.index(body.startIndex, offsetBy: 2)..<caret]) else { continue }
            let options = body[body.index(after: caret)...]
            guard options.isEmpty || options == "$third-party" else { continue }
            var trigger: Rule = ["url-filter": Self.filter(for: name)]
            if options == "$third-party" { trigger["load-type"] = ["third-party"] }
            if isException {
                exceptions.append(Self.rule(trigger, "ignore-previous-rules"))
            } else {
                blocks.append(Self.rule(trigger, "block"))
            }
        }
        return blocks + Self.hide(selectors) + exceptions
    }

    /// Used by the navigation delegate to refuse redirects to known ad and tracker hosts.
    func isBlockedHost(_ host: String) -> Bool {
        let host = host.lowercased()
        return (Self.adDomains + Self.trackerDomains).contains { host == $0 || host.hasSuffix("." + $0) }
    }

    // MARK: Page-world scriptlets

    static let scriptlets = #"""
    (() => {
      if (window.__aurBlock) return;
      Object.defineProperty(window, '__aurBlock', { value: true });
      const noop = () => {};
      const stub = (name, value) => { try { if (!(name in window)) window[name] = value; } catch (e) {} };
      stub('adsbygoogle', { loaded: true, push: noop });
      stub('ga', noop);
      stub('gtag', noop);
      stub('fbq', noop);
      stub('_paq', { push: noop });
      stub('dataLayer', []);
      try { window.open = () => null; } catch (e) {}

      const site = h => {
        const labels = (h || '').toLowerCase().split('.').filter(Boolean);
        if (labels.length > 2 && labels[labels.length - 2].length <= 3 && labels[labels.length - 1].length === 2) {
          return labels.slice(-3).join('.');
        }
        return labels.slice(-2).join('.');
      };
      addEventListener('click', e => {
        const a = e.target && e.target.closest && e.target.closest('a[href]');
        if (!a || !/^https?:$/.test(a.protocol)) return;
        if (a.target === '_blank' || site(a.hostname) !== site(location.hostname)) e.preventDefault();
      }, true);

      const unlockScroll = () => {
        if (!document.querySelector('#onetrust-consent-sdk, #CybotCookiebotDialog, .qc-cmp2-container, #didomi-host, [id^="sp_message_container"], .fc-consent-root')) return;
        for (const el of [document.documentElement, document.body]) {
          if (el) el.style.setProperty('overflow', 'auto', 'important');
        }
      };
      setInterval(unlockScroll, 1500);

      if (!/(^|\.)youtube(-nocookie)?\.com$/.test(location.hostname)) return;
      let saved = null;
      setInterval(() => {
        const player = document.querySelector('.html5-video-player');
        const video = player && player.querySelector('video');
        const inAd = !!player && player.classList.contains('ad-showing');
        if (video && inAd) {
          if (!saved) saved = { muted: video.muted, rate: video.playbackRate };
          video.muted = true;
          video.playbackRate = 16;
          if (Number.isFinite(video.duration) && video.duration > 0) {
            video.currentTime = Math.max(video.currentTime, video.duration - 0.1);
          }
          document.querySelector('.ytp-skip-ad-button, .ytp-ad-skip-button-modern, .ytp-ad-skip-button')?.click();
        } else if (video && saved) {
          video.muted = saved.muted;
          video.playbackRate = saved.rate;
          saved = null;
        }
        const warning = document.querySelector('ytd-enforcement-message-view-model');
        if (warning) {
          (warning.closest('tp-yt-paper-dialog') || warning).remove();
          document.querySelector('tp-yt-iron-overlay-backdrop')?.remove();
          video?.play().catch(noop);
        }
      }, 300);
    })();
    """#
}
