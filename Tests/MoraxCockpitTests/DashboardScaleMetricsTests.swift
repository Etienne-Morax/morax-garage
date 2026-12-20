import Foundation
import Testing
@testable import MoraxCockpitKit

struct DashboardScaleMetricsTests {
    @Test("wide widths clamp at full scale without shrinking")
    func wideWidthsUseStandardScale() {
        for width in [CGFloat(1020), CGFloat(1400), CGFloat(2000)] {
            let metrics = DashboardScaleMetrics(availableWidth: width)
            #expect(metrics.scale == 1.0)
            #expect(metrics.fontScale == 1.0)
            #expect(metrics.dialMaxDiameter == 140)
            #expect(metrics.isCompact == false)
            #expect(metrics.isVeryCompact == false)
        }
    }

    @Test("narrow widths clamp cleanly at compact floors")
    func narrowWidthsClampAtFloors() {
        for width in [CGFloat(460), CGFloat(300)] {
            let metrics = DashboardScaleMetrics(availableWidth: width)
            #expect(abs(metrics.scale - 0.68) < 0.0001)
            #expect(abs(metrics.fontScale - 0.80) < 0.0001)
            #expect(metrics.isCompact == true)
            #expect(metrics.isVeryCompact == true)
            #expect(metrics.dialMaxDiameter >= 84)
            #expect(metrics.creditDialPodWidth >= 76)
        }
    }

    @Test("non-finite or non-positive widths fall back safely")
    func invalidWidthsFallBackSafely() {
        for width in [CGFloat.nan, CGFloat.infinity, -CGFloat.infinity, 0, -250] {
            let metrics = DashboardScaleMetrics(availableWidth: width)
            #expect(metrics.scale == 1.0)
            #expect(metrics.fontScale == 1.0)
            #expect(metrics.dialMaxDiameter == 140)
            #expect(metrics.creditDialRingWidth == 80)
        }
    }

    @Test("scaled metrics shrink monotonically as width narrows")
    func metricsShrinkMonotonically() {
        let widths: [CGFloat] = [1200, 1020, 920, 820, 720, 620, 520, 460]
        let samples = widths.map(DashboardScaleMetrics.init(availableWidth:))

        for pair in zip(samples, samples.dropFirst()) {
            let wider = pair.0
            let narrower = pair.1
            #expect(narrower.scale <= wider.scale)
            #expect(narrower.fontScale <= wider.fontScale)
            #expect(narrower.dialMaxDiameter <= wider.dialMaxDiameter)
            #expect(narrower.dialPodMinWidth <= wider.dialPodMinWidth)
            #expect(narrower.creditCardMinWidth <= wider.creditCardMinWidth)
            #expect(narrower.creditDialPodWidth <= wider.creditDialPodWidth)
            #expect(narrower.creditDialRingWidth <= wider.creditDialRingWidth)
            #expect(narrower.creditDialRingHeight <= wider.creditDialRingHeight)
            #expect(narrower.compactCreditDialRingWidth <= wider.compactCreditDialRingWidth)
            #expect(narrower.compactCreditDialRingHeight <= wider.compactCreditDialRingHeight)
            #expect(narrower.metaMuseGaugeHeight <= wider.metaMuseGaugeHeight)
            #expect(narrower.quotaCardMinWidth <= wider.quotaCardMinWidth)
            #expect(narrower.quotaGaugeWidth <= wider.quotaGaugeWidth)
            #expect(narrower.quotaGaugeHeight <= wider.quotaGaugeHeight)
            #expect(narrower.telemetryCardMinWidth <= wider.telemetryCardMinWidth)
            #expect(narrower.cardPadding <= wider.cardPadding)
        }
    }

    @Test("six-dial BalancedGrid stays balanced across wide, medium, and narrow widths")
    func sixDialGridTransitionsCleanly() {
        func columns(for detailWidth: CGFloat) -> Int {
            let m = DashboardScaleMetrics(availableWidth: detailWidth)
            let gridWidth = detailWidth - m.outerHorizontalPadding * 2 - m.scaled(14, min: 8) * 2
            let grid = BalancedGrid(minItemWidth: m.dialPodMinWidth, maxColumns: 6, spacing: m.dialGridSpacing)
            return grid.columnCount(for: gridWidth, itemCount: 6)
        }

        // Wide & medium-wide stay 6 across while dials shrink
        #expect(columns(for: 920) == 6)
        #expect(columns(for: 760) == 6)

        // Medium narrows to 3+3 or 4 (-> 3+3 balanced rows)
        let midCols = columns(for: 620)
        #expect(BalancedGrid.rowSizes(itemCount: 6, columns: midCols) == [3, 3])

        // Compact (minimum window detail width ~320) narrows to 2+2+2
        let narrowCols = columns(for: 320)
        #expect(BalancedGrid.rowSizes(itemCount: 6, columns: narrowCols) == [2, 2, 2])
    }

    @Test("three credit/API cards stay on one single row when reduced")
    func threeCreditCardsStayOnOneRow() {
        func creditRows(for detailWidth: CGFloat) -> [Int] {
            let m = DashboardScaleMetrics(availableWidth: detailWidth)
            let gridWidth = detailWidth - m.outerHorizontalPadding * 2
            let grid = BalancedGrid(minItemWidth: m.creditCardMinWidth, spacing: m.gridSpacing)
            let cols = grid.columnCount(for: gridWidth, itemCount: 3)
            return BalancedGrid.rowSizes(itemCount: 3, columns: cols)
        }

        #expect(DashboardScaleMetrics(availableWidth: 920).useCompactCreditCardLayout == false)
        #expect(DashboardScaleMetrics(availableWidth: 680).useCompactCreditCardLayout == true)
        #expect(DashboardScaleMetrics(availableWidth: 580).useCompactCreditCardLayout == true)

        for width in [CGFloat(920), CGFloat(680), CGFloat(580), CGFloat(480)] {
            #expect(creditRows(for: width) == [3])
        }
    }
}
