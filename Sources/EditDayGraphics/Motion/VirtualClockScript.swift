import CoreGraphics
import Foundation

/// The host-driven virtual clock injected at document start (spike, kept for A2).
///
/// It replaces `performance.now`, `Date` (`Date.now` and `new Date()`), `requestAnimationFrame` and
/// `setTimeout`/`setInterval` with a clock that only moves when the host calls `__edFrame(t)`. Per frame it:
/// 1. sets the clock to `t`; 2. fires due timers in (time, id) order; 3. flushes queued rAF callbacks once;
/// 4. awaits `ed.render(t)` (may return a Promise; timers it schedules at +0 ms fire while awaiting);
/// 5. pauses and seeks every `document.getAnimations()` entry to `t`; 6. forces style and layout.
/// The snapshot that follows paints the DOM as it is then, so real time never leaks into a frame.
enum VirtualClockScript {
    static let source = #"""
    (() => {
      let now = 0;
      const epoch = 1767225600000;
      const RealDate = Date;
      class VDate extends RealDate {
        constructor(...a) { if (a.length === 0) { super(epoch + now); } else { super(...a); } }
        static now() { return epoch + now; }
      }
      window.Date = VDate;
      try { Object.defineProperty(performance, 'now', { value: () => now, configurable: true }); }
      catch (e) { performance.now = () => now; }
      let rafId = 0; let rafQueue = new Map();
      window.requestAnimationFrame = (cb) => { const id = ++rafId; rafQueue.set(id, cb); return id; };
      window.cancelAnimationFrame = (id) => { rafQueue.delete(id); };
      let timerId = 0; const timers = new Map();
      const add = (cb, ms, args, repeat) => {
        const id = ++timerId; const d = Math.max(0, Number(ms) || 0);
        timers.set(id, { cb, at: now + (repeat ? Math.max(1, d) : d), args, every: repeat ? Math.max(1, d) : 0 });
        return id;
      };
      window.setTimeout = (cb, ms, ...args) => add(cb, ms, args, false);
      window.setInterval = (cb, ms, ...args) => add(cb, ms, args, true);
      window.clearTimeout = window.clearInterval = (id) => { timers.delete(id); };
      const runTimers = () => {
        for (let guard = 0; guard < 100000; guard++) {
          let pick = null;
          for (const [id, t] of timers) {
            if (t.at <= now && (pick === null || t.at < pick[1].at || (t.at === pick[1].at && id < pick[0]))) pick = [id, t];
          }
          if (pick === null) return;
          const [id, t] = pick;
          if (t.every > 0) { t.at += t.every; } else { timers.delete(id); }
          if (typeof t.cb === 'function') t.cb(...t.args);
        }
      };
      const settle = async () => {
        for (let i = 0; i < 64; i++) {
          await Promise.resolve();
          const due = [...timers.values()].some((t) => t.at <= now && t.every === 0);
          if (!due) return;
          runTimers();
        }
      };
      const seek = () => {
        for (const a of document.getAnimations()) { a.pause(); a.currentTime = now; }
      };
      window.__edReady = async () => {
        if (document.fonts) await document.fonts.ready;
        seek();
        return { ed: typeof window.ed === 'object' && window.ed !== null && typeof window.ed.render === 'function',
                 w: window.innerWidth, h: window.innerHeight, dpr: window.devicePixelRatio };
      };
      window.__edFrame = async (t) => {
        now = t * 1000;
        runTimers();
        const q = rafQueue; rafQueue = new Map();
        for (const cb of q.values()) cb(now);
        const p = window.ed.render(t);
        if (p && typeof p.then === 'function') {
          let done = false;
          p.then(() => { done = true; }, () => { done = true; });
          for (let i = 0; i < 64 && !done; i++) { await settle(); runTimers(); await Promise.resolve(); }
          await p;
        }
        seek();
        void document.documentElement.getBoundingClientRect();
        if (document.body) void document.body.offsetHeight;
        return true;
      };
      window.__edBackground = (css) => { document.documentElement.style.background = css; return true; };
    })();
    """#

    /// `window.edHost` for the page (page contract, `Resources/motion/templates/README.md`).
    /// `zoom`: how much the web view enlarges the page. The system font spaces its letters by the size after that.
    static func host(_ h: PageHost, zoom: Double = 1) -> String {
        "window.edHost = Object.freeze({values: \(h.valuesJSON), cues: \(h.cuesJSON), "
            + "safeBox: Object.freeze({x: \(h.safeBox.minX), y: \(h.safeBox.minY), w: \(h.safeBox.width), h: \(h.safeBox.height)}), "
            + "width: \(h.width), height: \(h.height), fps: \(h.fps), duration: \(h.duration), "
            + "backdrop: '\(h.backdrop.rawValue)', zoom: \(zoom)});"
    }
}

/// What the page sees as `window.edHost`. `safeBox` is in canvas pixels; values and cues are JSON text.
struct PageHost: Sendable {
    var width: Int
    var height: Int
    var fps: Double
    var duration: Double
    var valuesJSON = "{}"
    var cuesJSON = "{}"
    var safeBox: CGRect
    var backdrop: Backdrop = .none

    init(width: Int, height: Int, fps: Double, duration: Double) {
        self.width = width; self.height = height; self.fps = fps; self.duration = duration
        safeBox = CGRect(x: 0, y: 0, width: width, height: height)
    }

    init(_ spec: MotionSpec) throws(MotionError) {
        self.init(width: spec.width, height: spec.height, fps: spec.fps,
                  duration: spec.duration + (spec.skipStart ?? 0) + (spec.skipEnd ?? 0))
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        do {
            valuesJSON = String(decoding: try encoder.encode(spec.values), as: UTF8.self)
            cuesJSON = String(decoding: try encoder.encode(spec.cues), as: UTF8.self)
        } catch {
            throw .page("cannot encode values/cues: \(error.localizedDescription)")
        }
        let w = Double(spec.width), h = Double(spec.height)
        safeBox = CGRect(x: (spec.safeBox.x * w).rounded(), y: (spec.safeBox.y * h).rounded(),
                         width: (spec.safeBox.width * w).rounded(), height: (spec.safeBox.height * h).rounded())
        backdrop = spec.backdrop
    }
}
