import SwiftUI

/// Responsive scaling metrics derived from the dashboard's current detail-pane width.
///
/// Allows gauges, credit dials, paddings, and typography to shrink proportionally
/// when the window is narrowed instead of breaking or forcing wide minimum constraints.
public struct DashboardScaleMetrics: Sendable, Equatable {
    public let availableWidth: CGFloat
    public let scale: CGFloat
    public let fontScale: CGFloat

    public init(availableWidth: CGFloat) {
        let finiteWidth = availableWidth.isFinite && availableWidth > 0 ? availableWidth : 1020
        self.availableWidth = finiteWidth

        let minWidth: CGFloat = 460
        let maxWidth: CGFloat = 1020
        let t = min(1.0, max(0.0, (finiteWidth - minWidth) / (maxWidth - minWidth)))

        self.scale = 0.68 + (1.0 - 0.68) * t
        self.fontScale = 0.80 + (1.0 - 0.80) * t
    }

    public var isCompact: Bool { availableWidth < 740 }
    public var isVeryCompact: Bool { availableWidth < 580 }
    /// Switches credit/API cards to a vertical dial-over-metadata layout so 3 cards
    /// fit on a single row when the window is reduced, matching the 3-column Plans grid.
    public var useCompactCreditCardLayout: Bool { availableWidth < 820 }

    public var outerHorizontalPadding: CGFloat { (18 * scale).rounded() }
    public var outerVerticalPadding: CGFloat { (14 * scale).rounded() }
    public var sectionSpacing: CGFloat { (14 * scale).rounded() }
    public var cardPadding: CGFloat { (14 * scale).rounded() }
    public var gridSpacing: CGFloat { (12 * scale).rounded() }
    public var dialGridSpacing: CGFloat { scale < 0.88 ? 6 : 8 }

    public var dialPodMinWidth: CGFloat { max(96, (124 * scale).rounded()) }
    public var dialMaxDiameter: CGFloat { max(84, (140 * scale).rounded()) }

    public var creditCardMinWidth: CGFloat { max(140, (182 * scale).rounded()) }
    public var creditDialPodWidth: CGFloat { max(76, (108 * scale).rounded()) }
    public var creditDialRingWidth: CGFloat { max(58, (80 * scale).rounded()) }
    public var creditDialRingHeight: CGFloat { max(52, (70 * scale).rounded()) }
    public var compactCreditDialRingWidth: CGFloat { max(56, (68 * scale).rounded()) }
    public var compactCreditDialRingHeight: CGFloat { max(50, (60 * scale).rounded()) }

    public var metaMuseGaugeHeight: CGFloat { max(76, (120 * scale).rounded()) }

    public var quotaCardMinWidth: CGFloat { max(138, (180 * scale).rounded()) }
    public var quotaGaugeWidth: CGFloat { max(82, (120 * scale).rounded()) }
    public var quotaGaugeHeight: CGFloat { max(68, (98 * scale).rounded()) }

    public var telemetryCardMinWidth: CGFloat { max(185, (230 * scale).rounded()) }
    public var cacheAggregateMinWidth: CGFloat { max(150, (175 * scale).rounded()) }
    public var cacheDomainMinWidth: CGFloat { max(145, (170 * scale).rounded()) }

    public func scaled(_ base: CGFloat, min floor: CGFloat = 2) -> CGFloat {
        max(floor, (base * scale).rounded())
    }

    public func fontSize(_ base: CGFloat, min floor: CGFloat = 7) -> CGFloat {
        max(floor, base * fontScale)
    }

    public static let standard = DashboardScaleMetrics(availableWidth: 1020)
}

public extension EnvironmentValues {
    @Entry var dashboardScale: DashboardScaleMetrics = .standard
}
