import OhMyTweetDeckCore

// Kept as a Swift string because scripts/build-app.sh copies no SwiftPM resource bundle.

enum AdBlockScript {
    /// Isolated world for the ad remover; the feed filter has its own ("omt").
    static let worldName = "omt-ads"

    static func source(enabled: Bool) -> String {
        template
            .replacingOccurrences(of: "__LABELS__", with: AdBlock.labelsJSON)
            .replacingOccurrences(of: "__ENABLED__", with: enabled ? "true" : "false")
    }

    /// Content script for every column. Hides feed posts that carry an ad label.
    ///
    /// Posts are found by label text, not by class names, because classes are generated and rot;
    /// the containers (X `[data-testid="cellInnerDiv"]`, Threads `[data-pressable-container]`,
    /// Instagram `article`) and YouTube's feed-ad renderers are the parts measured on live sites.
    /// When nothing matches nothing is hidden. Player ads are not touched.
    private static let template = #"""
(() => {
  if (window.__omtAds) return;
  const h = location.hostname;
  const site = /(^|\.)(x|twitter)\.com$/.test(h) ? 'x'
    : /(^|\.)threads\.(com|net)$/.test(h) ? 'threads'
    : /(^|\.)instagram\.com$/.test(h) ? 'instagram'
    : /(^|\.)youtube\.com$/.test(h) ? 'youtube' : null;
  if (!site) return;

  const LABELS = new Set(__LABELS__);
  let enabled = __ENABLED__;

  // Marked posts are hidden by CSS; setEnabled(false) removes every mark. YouTube's feed-ad
  // renderers are hidden by tag, only while <html data-omt-ads="on">.
  const root = document.documentElement;
  const setFlag = () => root.setAttribute('data-omt-ads', enabled ? 'on' : 'off');
  setFlag();
  const style = document.createElement('style');
  // Instagram's feed is virtualised and measures its posts: display:none on an ad shrinks the
  // list and the feed goes blank while scrolling (measured 2026-12-03), so there the ad keeps its
  // space and is only made invisible.
  style.textContent = '[data-omt-ad=""] { display: none !important; }'
    + '[data-omt-ad="keep"] { visibility: hidden !important; pointer-events: none !important; }' + (site === 'youtube' ? `
    html[data-omt-ads="on"] :is(ytd-ad-slot-renderer, ytd-in-feed-ad-layout-renderer, ytd-display-ad-renderer,
      ytd-promoted-sparkles-web-renderer, ytd-promoted-video-renderer, ytd-banner-promo-renderer,
      #masthead-ad, #player-ads) { display: none !important; }` : '');
  root.appendChild(style);

  // Post containers per site; the label is searched inside each.
  const POSTS = {
    x: 'article[data-testid="tweet"]',
    threads: '[data-pressable-container]',
    instagram: 'article',
    youtube: null,
  }[site];

  // X prints the label as a sentence under the post, measured 2026-12-03: "lightsprint.ai에서 온 광고".
  // English forms ("Ad", "Promoted by X") are covered by the plain label list and the pattern below.
  const X_PHRASE = /^(ad|promoted|sponsored)( (by|from) .{1,40})?$|에서 (온|의) 광고$/i;
  const isLabel = (t) => LABELS.has(t) || (site === 'x' && t.length <= 60 && X_PHRASE.test(t));

  // Elements whose whole text is a label, outside links and the post's own body text.
  function hasLabel(post) {
    for (const el of post.querySelectorAll('span,div')) {
      if (el.childElementCount) continue;
      const t = el.textContent;
      if (t.length > 60 || !isLabel(t.trim().toLowerCase())) continue;
      if (el.closest('[data-testid="tweetText"]')) continue;
      // X puts "advertiser.com에서 온 광고" inside the card's link; elsewhere links are names.
      if (el.closest('a') && !(site === 'x' && X_PHRASE.test(t.trim()))) continue;
      return true;
    }
    return false;
  }

  function hideTarget(post) {
    if (site === 'x') return post.closest('[data-testid="cellInnerDiv"]') || post;
    return post;
  }

  function scan() {
    if (!enabled || !POSTS) return;
    for (const post of document.querySelectorAll(POSTS)) {
      const target = hideTarget(post);
      if (target.hasAttribute('data-omt-ad')) continue;
      // X wraps every promoted tweet's article in div[data-testid="placementTracking"] (measured
      // 2026-12-03; organic video players carry it inside the article instead).
      const promoted = site === 'x' && post.closest('[data-testid="placementTracking"]');
      if (promoted || hasLabel(post)) target.setAttribute('data-omt-ad', site === 'instagram' ? 'keep' : '');
    }
  }

  let queued = false;
  const schedule = () => {
    if (!queued) { queued = true; requestAnimationFrame(() => { queued = false; scan(); }); }
  };

  window.__omtAds = {
    setEnabled(on) {
      enabled = !!on;
      setFlag();
      if (!enabled) for (const el of document.querySelectorAll('[data-omt-ad]')) el.removeAttribute('data-omt-ad');
      schedule();
    },
    count() { return document.querySelectorAll('[data-omt-ad]').length; },
  };

  const start = () => {
    new MutationObserver(schedule).observe(root, { childList: true, subtree: true });
    schedule();
  };
  start();
})();
"""#
}
