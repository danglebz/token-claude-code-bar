import AppKit

/// The one visual primitive in the app: a rounded slab with a label and a
/// progress bar hugging its bottom edge.
///
/// The bar is drawn *under* the text rather than as a full-height fill, because
/// at Touch Bar size white-on-yellow is unreadable — this keeps every state
/// legible while the colour still carries the warning.
enum Pill {
    static let height: CGFloat = 24
    static let radius: CGFloat = 6

    static let markSize: CGFloat = 11

    /// Which provider a pill belongs to. Claude gets its real mark; anything
    /// else gets a glyph, so the two never look like the same source.
    enum Mark {
        case claude
        case glyph(String)
    }

    struct Content {
        var mark: Mark = .claude
        var leading: String          // "5h" — the mark is drawn before it
        var value: String            // "42%"
        var trailing: String?        // "1h12m"
        var percent: Double?         // nil = no data
        var dimmed: Bool = false     // stale snapshot
    }

    static func draw(_ content: Content, in rect: CGRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let body = NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)
        Palette.track.setFill()
        body.fill()

        let accent = content.percent.map(Palette.fill(for:)) ?? Palette.dimLabel
        let alpha: CGFloat = content.dimmed ? 0.4 : 1

        if let percent = content.percent {
            let inset: CGFloat = 5
            let track = CGRect(x: rect.minX + inset, y: rect.minY + 4,
                               width: rect.width - inset * 2, height: 3)
            NSColor.white.withAlphaComponent(0.16).setFill()
            NSBezierPath(roundedRect: track, xRadius: 1.5, yRadius: 1.5).fill()

            let filled = track.width * CGFloat(min(max(percent, 0), 100) / 100)
            if filled > 0 {
                accent.withAlphaComponent(alpha).setFill()
                NSBezierPath(roundedRect: CGRect(x: track.minX, y: track.minY,
                                                 width: max(filled, 3), height: track.height),
                             xRadius: 1.5, yRadius: 1.5).fill()
            }
        }

        // Warning states tint the number itself so the pill reads at a glance
        // even when the bar is short.
        let valueColor: NSColor = (content.percent ?? 0) >= 75 ? accent : Palette.label
        let dim = Palette.dimLabel.withAlphaComponent(content.dimmed ? 0.3 : 0.55)

        let leading = run(content.leading, size: 10, weight: .medium, color: dim)
        let value = run(content.value, size: 13, weight: .semibold,
                        color: valueColor.withAlphaComponent(alpha))
        var trailing = content.trailing.map {
            run($0, size: 9.5, weight: .regular, color: dim.withAlphaComponent(content.dimmed ? 0.3 : 0.45))
        }

        // Mark and label pinned left, number pinned right: the gap between them
        // grows with the pill instead of everything bunching up in the middle.
        let inset: CGFloat = 8
        let gap: CGFloat = 6
        let markGap: CGFloat = 5
        let available = rect.width - inset * 2
        func widths() -> CGFloat {
            markSize + markGap + leading.size().width + gap + value.size().width
                + (trailing.map { $0.size().width + gap } ?? 0)
        }
        // The reset countdown is the first thing to go when space runs out.
        if widths() > available { trailing = nil }

        // Text sits in the band above the progress bar, not centred on the
        // whole pill, or it drifts low.
        let band = CGRect(x: rect.minX, y: rect.minY + 7, width: rect.width, height: rect.height - 7)
        func draw(_ text: NSAttributedString, atX x: CGFloat) {
            text.draw(at: CGPoint(x: x, y: band.midY - text.size().height / 2))
        }

        ctx.saveGState()
        let markRect = CGRect(x: rect.minX + inset, y: band.midY - markSize / 2,
                              width: markSize, height: markSize)
        let markAlpha: CGFloat = content.dimmed ? 0.35 : 0.95
        switch content.mark {
        case .claude:
            ClaudeLogo.draw(in: markRect, color: ClaudeLogo.clay.withAlphaComponent(markAlpha))
        case .glyph(let text):
            run(text, size: 12, weight: .medium,
                color: NSColor.white.withAlphaComponent(markAlpha * 0.8))
                .draw(at: CGPoint(x: markRect.minX, y: band.midY - 7))
        }
        draw(leading, atX: rect.minX + inset + markSize + markGap)

        var x = rect.maxX - inset
        if let trailing {
            x -= trailing.size().width
            draw(trailing, atX: x)
            x -= gap
        }
        draw(value, atX: x - value.size().width)
        ctx.restoreGState()
    }

    private static func run(_ s: String, size: CGFloat, weight: NSFont.Weight, color: NSColor) -> NSAttributedString {
        NSAttributedString(string: s, attributes: [
            .font: NSFont.systemFont(ofSize: size, weight: weight),
            .foregroundColor: color,
        ])
    }

    /// One pill per usage window, with its reset countdown.
    static func detailed(_ snapshot: Snapshot, gauge: Gauge) -> Content {
        Content(mark: snapshot.providerID == ClaudeProvider.id ? .claude : .glyph(snapshot.symbol),
                leading: gauge.label,
                value: "\(Int(gauge.percent.rounded()))%",
                trailing: gauge.resetText.map { "↻\($0)" },
                percent: gauge.percent,
                dimmed: snapshot.isStale)
    }
}
