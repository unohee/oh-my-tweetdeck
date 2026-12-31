// Kept as a Swift string because scripts/build-app.sh copies no SwiftPM resource bundle.

/// Content script for Threads columns. Runs in the isolated `omt` content world.
let threadsFilterScript = #"""
// Threads feed filter, injected into Threads columns by FeedFilterController.
// It only reads posts and collapses them; every decision is made natively (RuleEngine / Clef).
//
// Structure, measured on www.threads.com 2026-12-02:
//   - one post = one [data-pressable-container] element (not nested);
//   - its permalink is the a[href*="/post/"] that wraps the <time> element: /@handle/post/<code>;
//   - body text = span[dir="auto"] inside the post, outside links and buttons, without <time>; none of
//     66 posts (home, search, profile, 2027-01-01) showed any other text outside links and buttons,
//     and none of the 44 on home and search was without text;
//   - the feed is virtualised: nodes are removed while scrolling and re-created later, so verdicts
//     are kept here by post id and re-applied whenever a node appears.
// Selectors come from a live site and rot.
(() => {
  if (window.__omt) return;
  // Login flows hop to instagram.com / meta.com in the same web view: stay out of those pages.
  if (!/(^|\.)threads\.(com|net)$/.test(location.hostname)) return;
  const handler = window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.omtFeed;
  if (!handler) return;

  const POST = '[data-pressable-container]';
  const verdicts = new Map();      // id -> {hide, reason}
  const revealed = new Set();      // ids the reader chose to show
  const sent = new Set();          // posts already reported to native, again once they have text
  let enabled = true;
  let lastStatus = '';

  const style = document.createElement('style');
  style.textContent = `
    [data-omt-hidden] > * { display: none !important; }
    [data-omt-hidden] { cursor: pointer; padding: 10px 16px !important; min-height: 0 !important; }
    [data-omt-hidden]::before {
      content: attr(data-omt-label); display: block; font-size: 12px; line-height: 1.35;
      color: inherit; opacity: 0.5; white-space: nowrap; overflow: hidden; text-overflow: ellipsis;
    }`;
  (document.head || document.documentElement).appendChild(style);

  // Profiles and permalinks (/@handle...) are visited on purpose: never filter them.
  const filteredPage = () => !location.pathname.startsWith('/@');

  function permalink(el) {
    const links = el.querySelectorAll('a[href*="/post/"]');
    for (const a of links) if (a.querySelector('time')) return a;
    return links[0] || null;
  }

  function handleOf(segment) {
    try { return decodeURIComponent(segment); } catch { return segment; }
  }

  function parse(el) {
    const a = permalink(el);
    if (!a) return null;
    const m = (a.getAttribute('href') || '').match(/^\/@([^/]+)\/post\/([^/?#]+)/);
    if (!m) return null;
    const parts = [];
    for (const s of el.querySelectorAll('span[dir="auto"]')) {
      if (s.closest(POST) !== el || s.closest('a,[role="button"]') || s.querySelector('time')) continue;
      // Keep only outermost matching spans so nested ones are not repeated.
      const outer = s.parentElement && s.parentElement.closest('span[dir="auto"]');
      if (outer && el.contains(outer) && !outer.closest('a,[role="button"]')) continue;
      const t = s.innerText.trim();
      if (t) parts.push(t);
    }
    return { id: m[2], handle: handleOf(m[1]), text: parts.join('\n') || looseText(el) };
  }

  function looseText(el) {
    const lines = [];
    let last = null;
    const walker = document.createTreeWalker(el, NodeFilter.SHOW_TEXT);
    while (walker.nextNode()) {
      const text = walker.currentNode.data;
      let block = walker.currentNode.parentElement;
      if (block.closest(POST) !== el || block.closest('a,button,[role="button"],time,svg,style,script,noscript')) continue;
      while (block !== el && getComputedStyle(block).display.startsWith('inline')) block = block.parentElement;
      if (block === last) lines[lines.length - 1] += text; else lines.push(text);
      last = block;
    }
    return lines.map((line) => line.replace(/\s+/g, ' ').trim()).filter(Boolean).join('\n');
  }

  function apply(el, id) {
    const v = verdicts.get(id);
    const hide = enabled && filteredPage() && v && v.hide && !revealed.has(id);
    if (hide) {
      el.setAttribute('data-omt-hidden', '');
      el.setAttribute('data-omt-label', `Hidden: @${v.handle} · ${v.reason} — click to show, ⌥-click to hide this account`);
    } else if (el.hasAttribute('data-omt-hidden')) {
      el.removeAttribute('data-omt-hidden');
      el.removeAttribute('data-omt-label');
    }
  }

  function scan() {
    const fresh = [];
    let hasText = false;
    for (const el of document.querySelectorAll(POST)) {
      const p = parse(el);
      const id = p ? p.id : '';
      el.setAttribute('data-omt-id', id);
      apply(el, id);
      if (!p) continue;
      if (p.text) hasText = true;
      const version = p.text ? id : `${id} without text`;
      if (!sent.has(version) && filteredPage()) { sent.add(version); fresh.push(p); }
    }
    if (fresh.length) handler.postMessage({ type: 'posts', posts: fresh });
    const status = !filteredPage() ? 'paused' : hasText ? 'active' : 'inactive';
    if (status !== lastStatus) { lastStatus = status; handler.postMessage({ type: 'status', status, path: location.pathname }); }
  }

  let queued = false;
  const schedule = () => { if (!queued) { queued = true; requestAnimationFrame(() => { queued = false; scan(); }); } };

  // Clicks on a stub reveal the post (⌥ blocks the account) instead of opening it.
  document.addEventListener('click', (e) => {
    const el = e.target && e.target.closest && e.target.closest('[data-omt-hidden]');
    if (!el) return;
    e.preventDefault();
    e.stopImmediatePropagation();
    const id = el.getAttribute('data-omt-id');
    const v = verdicts.get(id);
    if (e.altKey && v) {
      handler.postMessage({ type: 'block', handle: v.handle });
    } else {
      revealed.add(id);
      apply(el, id);
    }
  }, true);

  window.__omt = {
    // [{id, handle, hide, reason}] from native.
    apply(list) {
      for (const v of list) verdicts.set(v.id, v);
      schedule();
    },
    setEnabled(on) { enabled = !!on; schedule(); },
    // Rules changed: forget verdicts and re-send every visible post.
    reset() { verdicts.clear(); sent.clear(); revealed.clear(); schedule(); },
    counts() { return { verdicts: verdicts.size, hidden: document.querySelectorAll('[data-omt-hidden]').length }; },
  };

  const start = () => {
    new MutationObserver(schedule).observe(document.body, { childList: true, subtree: true });
    schedule();
  };
  if (document.body) start(); else document.addEventListener('DOMContentLoaded', start);
  // Threads is a SPA: path changes do not reload the script.
  setInterval(() => { if (location.pathname !== (window.__omtPath || '')) { window.__omtPath = location.pathname; schedule(); } }, 1000);
})();
"""#
