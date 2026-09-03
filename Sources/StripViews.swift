import AppKit

/// Providers are listed here rather than derived from the snapshots so the
/// pills keep their slots when there is no data yet.
let trackedProviders: [(id: String, symbol: String)] = [
    (ClaudeProvider.id, ClaudeProvider.symbol),
    (CodexProvider.id, CodexProvider.symbol),
]

private enum Metrics {
    static let gap: CGFloat = 8
    /// Claude contributes session, weekly and any per-model weeklies; Codex
    /// adds its primary and, on some plans, a secondary window.
    /// Five is what fits alongside the system buttons.
    static let maxPills = 5

    /// Spend the spare width on fewer pills rather than leaving a gap at the
    /// end — with the usual four, each one gets room to breathe.
    static func pill(for count: Int) -> CGFloat {
        switch count {
        case ...3: return 140
        case 4: return 126
        case 5: return 104
        default: return 94
        }
    }

    static func row(_ count: Int) -> CGFloat {
        guard count > 0 else { return pill(for: 1) }
        return CGFloat(count) * pill(for: count) + CGFloat(count - 1) * gap
    }
}

/// The usage half of the Touch Bar: one pill per window, tap to refresh.
final class UsageStripView: NSView {
    var onTap: (() -> Void)?

    var snapshots: [Snapshot] = [] {
        didSet {
            guard snapshots != oldValue else { return }
            resize()
            needsDisplay = true
        }
    }

    private var widthConstraint: NSLayoutConstraint!

    init() {
        let width = Metrics.row(trackedProviders.count)
        super.init(frame: CGRect(x: 0, y: 0, width: width, height: 30))
        widthConstraint = widthAnchor.constraint(equalToConstant: width)
        widthConstraint.isActive = true
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var intrinsicContentSize: NSSize { NSSize(width: widthConstraint.constant, height: 30) }
    override var allowsVibrancy: Bool { true }

    override func mouseDown(with event: NSEvent) { onTap?() }

    override func draw(_ dirtyRect: NSRect) {
        let pills = plan()
        let width = Metrics.pill(for: pills.count)
        for (index, pill) in pills.enumerated() {
            Pill.draw(pill, in: CGRect(x: CGFloat(index) * (width + Metrics.gap),
                                       y: (bounds.height - Pill.height) / 2,
                                       width: width, height: Pill.height))
        }
    }

    private func resize() {
        let width = Metrics.row(plan().count)
        guard width != widthConstraint.constant else { return }
        widthConstraint.constant = width
        invalidateIntrinsicContentSize()
    }

    /// Single source of truth for what gets drawn, so the view's width and its
    /// contents can never disagree.
    private func plan() -> [Pill.Content] {
        var pills: [Pill.Content] = []

        for provider in trackedProviders {
            guard pills.count < Metrics.maxPills else { break }
            let snapshot = snapshots.first { $0.providerID == provider.id }

            guard let snapshot, !snapshot.gauges.isEmpty else {
                pills.append(Pill.Content(leading: "", value: "no data",
                                          trailing: nil, percent: nil, dimmed: true))
                continue
            }

            for gauge in snapshot.gauges {
                guard pills.count < Metrics.maxPills else { break }
                pills.append(Pill.detailed(snapshot, gauge: gauge))
            }
        }
        return pills
    }
}
