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
        case codex
        case glyph(String)

        /// The colour this provider's bar rests in.
        var accent: NSColor {
            switch self {
            case .claude: return ClaudeLogo.clay
            case .codex: return CodexLogo.solid
            case .glyph: return .systemGray
            }
        }

        /// Codex's mark is a gradient, so its bar is too. Claude's mark is one
        /// flat colour, so a gradient there would match nothing.
        var barGradient: NSGradient? {
            guard case .codex = self else { return nil }
            return CodexLogo.barGradient
        }
    }

    struct Content {
        var mark: Mark = .claude
        var leading: String          // "5h" — the mark is drawn before it
        var value: String            // "42%"
        var trailing: String?        // "1h12m"
        var shortTrailing: String?   // "1h" — used when the full form overflows
        var percent: Double?         // nil = no data
        var dimmed: Bool = false     // stale snapshot
    }

    static func draw(_ content: Content, in rect: CGRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let body = NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)
        Palette.track.setFill()
        body.fill()

        let accent = content.percent.map { Palette.fill(for: $0, base: content.mark.accent) }
            ?? Palette.dimLabel
        let alpha: CGFloat = content.dimmed ? 0.4 : 1

        if let percent = content.percent {
            let inset: CGFloat = 5
            let track = CGRect(x: rect.minX + inset, y: rect.minY + 4,
                               width: rect.width - inset * 2, height: 3)
            NSColor.white.withAlphaComponent(0.16).setFill()
            NSBezierPath(roundedRect: track, xRadius: 1.5, yRadius: 1.5).fill()

            let filled = track.width * CGFloat(min(max(percent, 0), 100) / 100)
            if filled > 0 {
                let bar = NSBezierPath(roundedRect: CGRect(x: track.minX, y: track.minY,
                                                          width: max(filled, 3), height: track.height),
                                       xRadius: 1.5, yRadius: 1.5)
                // The brand gradient only survives while the bar is resting in
                // it; a warning colour has to be unmistakable, not decorative.
                if percent < 75, let gradient = content.mark.barGradient {
                    ctx.saveGState()
                    ctx.setAlpha(alpha)
                    gradient.draw(in: bar, angle: 0)
                    ctx.restoreGState()
                } else {
                    accent.withAlphaComponent(alpha).setFill()
                    bar.fill()
                }
            }
        }

        // Warning states tint the number itself so the pill reads at a glance
        // even when the bar is short.
        let valueColor: NSColor = (content.percent ?? 0) >= 75 ? accent : Palette.label
        let dim = Palette.dimLabel.withAlphaComponent(content.dimmed ? 0.3 : 0.55)

        let leading = run(content.leading, size: 10, weight: .medium, color: dim)
        let value = run(content.value, size: 13, weight: .semibold,
                        color: valueColor.withAlphaComponent(alpha))
        func trailingRun(_ text: String) -> NSAttributedString {
            run(text, size: 9.5, weight: .regular,
                color: dim.withAlphaComponent(content.dimmed ? 0.3 : 0.45))
        }
        var trailing = content.trailing.map(trailingRun)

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
        // Shorten the countdown before dropping it — a pill with no reset time
        // beside pills that have one looks like missing data rather than a
        // layout decision.
        if widths() > available, let short = content.shortTrailing {
            trailing = trailingRun(short)
        }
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
        case .codex:
            CodexLogo.draw(in: markRect, alpha: markAlpha)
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

    private static func mark(for providerID: String) -> Mark {
        switch providerID {
        case ClaudeProvider.id: return .claude
        case CodexProvider.id: return .codex
        default: return .glyph("•")
        }
    }

    private static func run(_ s: String, size: CGFloat, weight: NSFont.Weight, color: NSColor) -> NSAttributedString {
        NSAttributedString(string: s, attributes: [
            .font: NSFont.systemFont(ofSize: size, weight: weight),
            .foregroundColor: color,
        ])
    }

    /// One pill per usage window, with its reset countdown.
    static func detailed(_ snapshot: Snapshot, gauge: Gauge) -> Content {
        Content(mark: mark(for: snapshot.providerID),
                leading: gauge.label,
                value: "\(Int(gauge.percent.rounded()))%",
                trailing: gauge.resetText.map { "↻\($0)" },
                shortTrailing: gauge.shortResetText.map { "↻\($0)" },
                percent: gauge.percent,
                dimmed: snapshot.isStale)
    }
}
