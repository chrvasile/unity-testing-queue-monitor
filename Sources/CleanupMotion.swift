import Foundation

/// The row fades at full height, then its space closes. The panel and the
/// native popover use the same frame so their bottom edges stay together.
struct CleanupMotion {
    struct Frame {
        var opacity: Double
        var collapse: Double
    }

    private let start: TimeInterval
    private let fade = 0.105
    private let slide: TimeInterval

    init(start: TimeInterval, count: Int, reduceMotion: Bool) {
        self.start = start
        slide = reduceMotion ? 0 : 0.185 + 0.015 * Double(min(max(count - 1, 0), 4))
    }

    func frame(at time: TimeInterval) -> Frame {
        let elapsed = max(0, time - start)
        let fadeLeft = max(0, 1 - elapsed / fade)
        let progress = slide == 0 ? (elapsed >= fade ? 1.0 : 0.0)
                                  : min(1, max(0, (elapsed - fade) / slide))
        // A gentle start, then ease out as the gap closes.
        let remaining = 1 - progress
        let collapse = 1 - remaining * remaining * remaining * (1 + 3 * progress)
        return Frame(opacity: fadeLeft * fadeLeft, collapse: collapse)
    }
}
