import CoreGraphics
import EditDayCore
import Foundation

/// Draws a text card as one picture, at rest, and measures its text. Keeps its web page between pictures: the first takes a moment, the
/// others are quick enough to follow a slider. The page and its layout are those of the full render, so lines break in the same places.
///
/// One picture at a time: a call waits for the one before it.
@MainActor
public final class MotionStill {
    public struct Picture: Sendable {
        /// Premultiplied, the size of the page.
        public let image: CGImage
        /// The text as drawn (with its box, when it has one), in fractions of the page. Nil when the page has no card.
        public let text: NormalizedRect?
    }

    private var capture: WebFrameCapture?
    private var size: (Int, Int) = (0, 0)
    private var last: Task<Void, Never>?

    public init() {}

    public func draw(_ spec: MotionSpec) async throws(MotionError) -> Picture {
        let before = last
        let task = Task { () -> Result<Picture, MotionError> in
            await before?.value
            guard !Task.isCancelled else { return .failure(.cancelled) }
            do throws(MotionError) { return .success(try await self.make(spec)) } catch {
                self.close()
                return .failure(error)
            }
        }
        last = Task { _ = await task.value }
        return try await task.value.get()
    }

    public func close() {
        capture?.close()
        capture = nil
    }

    private func make(_ spec: MotionSpec) async throws(MotionError) -> Picture {
        var spec = spec
        // Long enough for the page's own fades to be over in the middle.
        (spec.duration, spec.skipStart, spec.skipEnd, spec.scale) = (2, nil, nil, nil)
        // At rest all of a typed text is there.
        if var values = spec.values.objectValue, values.removeValue(forKey: MotionSpec.typeSeconds) != nil {
            values[MotionSpec.typeStart] = nil
            spec.values = .object(values)
        }
        let page = try WebKitMotionRenderer().pageURL(spec), host = try PageHost(spec)
        let capture: WebFrameCapture
        if let kept = self.capture, !kept.terminated, size == (spec.width, spec.height) {
            kept.setHost(host)
            capture = kept
        } else {
            close()
            capture = try WebFrameCapture(host: host, method: .kvc)
            (self.capture, size) = (capture, (spec.width, spec.height))
        }
        try await capture.load(page)
        let image = try await capture.frame(0, at: 1).primary
        return Picture(image: image, text: Self.rect(try await capture.measure(Self.measureText)))
    }

    /// The lines from edge to edge, not the box around them: a wrapped block is as wide as it may be. Spaces that hang over the end of a
    /// line do not count.
    private static let measureText = """
        const card = document.getElementById('card'); if (!card) return null;
        const c = card.getBoundingClientRect(), W = window.innerWidth, H = window.innerHeight;
        let l = c.left, r = c.right;
        if (!card.classList.contains('box')) {
          const node = card.firstChild, range = document.createRange(), lines = [];
          for (const word of (node?.data ?? '').matchAll(/\\S+/g)) {
            range.setStart(node, word.index); range.setEnd(node, word.index + word[0].length);
            lines.push(...[...range.getClientRects()].filter(q => q.width > 0));
          }
          if (lines.length) { l = Math.max(c.left, Math.min(...lines.map(q => q.left))); r = Math.min(c.right, Math.max(...lines.map(q => q.right))); }
        }
        return [l / W, c.top / H, (r - l) / W, c.height / H];
        """

    private static func rect(_ value: Any?) -> NormalizedRect? {
        guard let numbers = (value as? [NSNumber])?.map(\.doubleValue), numbers.count == 4, numbers.allSatisfy(\.isFinite),
              numbers[2] > 0, numbers[3] > 0 else { return nil }
        return NormalizedRect(x: numbers[0], y: numbers[1], width: numbers[2], height: numbers[3])
    }
}
