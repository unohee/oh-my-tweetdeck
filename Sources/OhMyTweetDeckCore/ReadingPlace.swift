/// Keeps the post at the top of a column where it is when the column gets wider or narrower, as it does
/// when another column is added or removed. WebKit keeps only the scroll offset, and threads.com draws its
/// whole page anew when it crosses 700 px (measured 2027-01-01); the post is then found by its permalink.
public enum ReadingPlace {
    public static let worldName = "omtPlace"

    public static let script = """
    (() => {
      let anchor = null, width = innerWidth, holdUntil = 0, isHolding = false, isQueued = false;

      const scrollerOf = e => {
        for (; e && e !== document.body && e !== document.documentElement; e = e.parentElement) {
          if (e.scrollHeight > e.clientHeight && /auto|scroll/.test(getComputedStyle(e).overflowY)) return e;
        }
        return document.scrollingElement;
      };
      const isPinned = (e, scroller) => {
        for (; e && e !== scroller; e = e.parentElement) {
          if (/fixed|sticky/.test(getComputedStyle(e).position)) return true;
        }
        return false;
      };
      const permalinks = () => [...document.querySelectorAll('a[href] time')].map(t => t.closest('a'));
      const spanFrom = n => {
        const all = permalinks(), top = all[n].getBoundingClientRect().top;
        return { link: all[n], top, height: all[n + 1] ? all[n + 1].getBoundingClientRect().top - top : 0 };
      };
      const postAt = y => {
        const n = permalinks().findLastIndex(a => a.getBoundingClientRect().top <= y);
        if (n < 0) return null;
        const { link, top, height } = spanFrom(n);
        return { href: link.getAttribute('href'), part: height > 0 ? (y - top) / height : 0 };
      };
      const placeNow = () => {
        if (anchor.e.isConnected) {
          const box = anchor.e.getBoundingClientRect();
          return { e: anchor.e, y: box.top + anchor.part * box.height };
        }
        const n = anchor.post ? permalinks().findIndex(a => a.getAttribute('href') === anchor.post.href) : -1;
        if (n < 0) return null;
        const { link, top, height } = spanFrom(n);
        return { e: link, y: top + anchor.post.part * height };
      };
      const find = () => {
        for (let y = 1; y < innerHeight; y += 16) {
          const e = document.elementFromPoint(innerWidth / 2, y);
          if (!e || e === document.body || e === document.documentElement) continue;
          const scroller = scrollerOf(e), box = e.getBoundingClientRect();
          if (!scroller || isPinned(e, scroller) || e.contains(scroller) || box.height > 2 * innerHeight) continue;
          return scroller.scrollTop > 0 ? { e, y, part: (y - box.top) / box.height, post: postAt(y) } : null;
        }
        return null;
      };
      const remember = () => {
        if (isQueued || isHolding) return;
        isQueued = true;
        setTimeout(() => { isQueued = false; if (!isHolding && innerWidth === width) anchor = find(); }, 100);
      };
      const hold = () => {
        if (performance.now() > holdUntil || !anchor) { isHolding = false; return remember(); }
        requestAnimationFrame(hold);
        const place = placeNow();
        if (place && Math.abs(place.y - anchor.y) >= 1) {
          scrollerOf(place.e).scrollBy({ top: place.y - anchor.y, behavior: 'instant' });
        }
      };

      addEventListener('scroll', remember, { capture: true, passive: true });
      addEventListener('resize', () => {
        if (innerWidth === width) return;
        width = innerWidth;
        holdUntil = performance.now() + 1000;
        if (!isHolding) { isHolding = true; hold(); }
      });
      for (const type of ['wheel', 'keydown', 'mousedown', 'touchstart']) {
        addEventListener(type, () => { holdUntil = 0; }, { capture: true, passive: true });
      }
      addEventListener('DOMContentLoaded', () => new ResizeObserver(remember).observe(document.body));
    })()
    """
}
