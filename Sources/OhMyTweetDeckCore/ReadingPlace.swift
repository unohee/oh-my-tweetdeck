/// Keeps the post at the top of a column where it is when the column gets wider or narrower, as it does
/// when another column is added or removed. WebKit keeps only the scroll offset.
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
      const find = () => {
        for (let y = 1; y < innerHeight; y += 16) {
          const e = document.elementFromPoint(innerWidth / 2, y);
          if (!e || e === document.body || e === document.documentElement) continue;
          const scroller = scrollerOf(e), box = e.getBoundingClientRect();
          if (!scroller || isPinned(e, scroller) || e.contains(scroller) || box.height > 2 * innerHeight) continue;
          return scroller.scrollTop > 0 ? { e, scroller, y, part: (y - box.top) / box.height } : null;
        }
        return null;
      };
      const remember = () => {
        if (isQueued || isHolding) return;
        isQueued = true;
        setTimeout(() => { isQueued = false; if (!isHolding && innerWidth === width) anchor = find(); }, 100);
      };
      const hold = () => {
        if (performance.now() > holdUntil || !anchor || !anchor.e.isConnected) { isHolding = false; return remember(); }
        const box = anchor.e.getBoundingClientRect(), off = box.top + anchor.part * box.height - anchor.y;
        if (Math.abs(off) >= 1) anchor.scroller.scrollBy({ top: off, behavior: 'instant' });
        requestAnimationFrame(hold);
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
