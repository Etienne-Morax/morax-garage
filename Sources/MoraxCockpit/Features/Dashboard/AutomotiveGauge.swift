import SwiftUI
import MoraxCockpitKit

public struct AutomotiveGauge: View {
    public let value: Double
    public let config: AutomotiveGaugeConfig
    public var style: CockpitGaugeStyle = .standard
    public var subtitle: String? = nil
    public var statusBadge: String? = nil
    public let accessibilityCustomValue: String?
    
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    
    public init(
        value: Double,
        config: AutomotiveGaugeConfig,
        style: CockpitGaugeStyle = .standard,
        subtitle: String? = nil,
        statusBadge: String? = nil,
        accessibilityValue: String? = nil
    ) {
        self.value = value
        self.config = config
        self.style = style
        self.subtitle = subtitle
        self.statusBadge = statusBadge
        self.accessibilityCustomValue = accessibilityValue
    }
    
    public init(
        value: Double,
        title: String = "CPU Utilisation",
        unit: String = "%",
        minValue: Double = 0,
        maxValue: Double = 100,
        warningThreshold: Double? = 70,
        criticalThreshold: Double? = 90,
        majorTicksCount: Int = 4,
        minorTicksPerInterval: Int = 3,
        displayDecimals: Int = 1,
        isInverted: Bool = false,
        style: CockpitGaugeStyle = .standard,
        subtitle: String? = nil,
        statusBadge: String? = nil,
        accessibilityValue: String? = nil
    ) {
        self.value = value
        self.config = AutomotiveGaugeConfig(
            title: title,
            unit: unit,
            minValue: minValue,
            maxValue: maxValue,
            warningThreshold: warningThreshold,
            criticalThreshold: criticalThreshold,
            majorTicksCount: majorTicksCount,
            minorTicksPerInterval: minorTicksPerInterval,
            displayDecimals: displayDecimals,
            isInverted: isInverted,
            startAngle: 140.0,
            sweepAngle: 260.0
        )
        self.style = style
        self.subtitle = subtitle
        self.statusBadge = statusBadge
        self.accessibilityCustomValue = accessibilityValue
    }
    
    private var fraction: Double {
        config.fraction(for: value)
    }
    
    /// Short ease-out (none under Reduce Motion), keyed on visible arc steps only.
    private var arcAnimation: Animation? {
        GaugeMotion.animation(reduceMotion: reduceMotion)
    }
    
    private var arcAnimationKey: Int {
        GaugeMotion.animationKey(for: fraction)
    }
    
    private var zoneStatus: GaugeZoneStatus {
        config.zoneStatus(for: value)
    }
    
    private var currentAccentColor: Color {
        let isDark = colorScheme == .dark
        switch zoneStatus {
        case .safe:
            return isDark ? Color(hex: style.safeArcHex) : Color(hex: "#047857")
        case .warning:
            return isDark ? Color(hex: style.warningArcHex) : Color(hex: "#B45309")
        case .critical:
            return isDark ? Color(hex: style.criticalArcHex) : Color(hex: "#DC2626")
        }
    }
    
    private var gradientPalette: [Color] {
        let isDark = colorScheme == .dark
        switch zoneStatus {
        case .safe:
            if config.title.contains("CPU") {
                return isDark
                    ? [Color(hex: "#FF2A54"), Color(hex: "#FF758C")]
                    : [Color(hex: "#BE123C"), Color(hex: "#E11D48")]
            } else if config.title.contains("GPU") {
                return isDark
                    ? [Color(hex: "#00E5FF"), Color(hex: "#38BDF8")]
                    : [Color(hex: "#0369A1"), Color(hex: "#0284C7")]
            } else if config.title.contains("Memory") || config.title.contains("RAM") || config.title.localizedCaseInsensitiveContains("mémoire") {
                return isDark
                    ? [Color(hex: "#A855F7"), Color(hex: "#EC4899")]
                    : [Color(hex: "#7E22CE"), Color(hex: "#BE185D")]
            } else if config.title.contains("Swap") {
                return isDark
                    ? [Color(hex: "#8B5CF6"), Color(hex: "#F43F5E")]
                    : [Color(hex: "#4338CA"), Color(hex: "#BE123C")]
            } else if config.title.contains("Power") || config.title.contains("Puissance") {
                return isDark
                    ? [Color(hex: "#FB923C"), Color(hex: "#E11D48")]
                    : [Color(hex: "#C2410C"), Color(hex: "#BE123C")]
            } else if config.title.contains("Buffer") || config.title.contains("Stockage") {
                return isDark
                    ? [Color(hex: "#00C6FF"), Color(hex: "#0072FF")]
                    : [Color(hex: "#0369A1"), Color(hex: "#1D4ED8")]
            } else {
                return isDark
                    ? [Color(hex: style.safeArcHex), Color(hex: style.secondaryAccentHex)]
                    : [Color(hex: "#047857"), Color(hex: "#0284C7")]
            }
        case .warning:
            if config.title.contains("GPU") {
                return isDark
                    ? [Color(hex: "#00E5FF"), Color(hex: "#F59E0B")]
                    : [Color(hex: "#0369A1"), Color(hex: "#B45309")]
            }
            return isDark
                ? [Color(hex: "#F59E0B"), Color(hex: "#EF4444")]
                : [Color(hex: "#B45309"), Color(hex: "#DC2626")]
        case .critical:
            if config.title.contains("GPU") {
                return isDark
                    ? [Color(hex: "#F59E0B"), Color(hex: "#FF2E93")]
                    : [Color(hex: "#B45309"), Color(hex: "#BE123C")]
            }
            return isDark
                ? [Color(hex: "#DC2626"), Color(hex: "#991B1B")]
                : [Color(hex: "#991B1B"), Color(hex: "#7F1D1D")]
        }
    }
    
    public var body: some View {
        GeometryReader { geometry in
            let size = min(geometry.size.width, geometry.size.height)
            let s = max(0.45, size / 150.0)
            let center = CGPoint(x: geometry.size.width / 2, y: geometry.size.height / 2)
            let radius = 63.0 * s
            let trackLineWidth: CGFloat = max(3.5, 7.0 * s)
            
            ZStack {
                // 1. CleanMyMac Glass Dial Face Background
                CleanDialFaceDisc(radius: radius, scale: s)
                
                // 2. Translucent Base Track (260° sweep)
                GaugeArcShape(
                    startAngle: config.startAngle,
                    sweepAngle: config.sweepAngle,
                    center: center,
                    radius: radius
                )
                .stroke(
                    colorScheme == .dark
                        ? Color(hex: "#262350").opacity(0.65)
                        : Color(hex: "#E2E8F0").opacity(0.8),
                    style: StrokeStyle(lineWidth: trackLineWidth, lineCap: .round)
                )
                
                // 3. Subtle Peripheral Redline / Warning zones
                ForEach(config.zones) { zone in
                    let zoneStartAngle = config.angleDegrees(forFraction: zone.startFraction)
                    let zoneSweep = (zone.endFraction - zone.startFraction) * config.sweepAngle
                    GaugeArcShape(
                        startAngle: zoneStartAngle,
                        sweepAngle: zoneSweep,
                        center: center,
                        radius: radius + trackLineWidth / 2 + 2.2 * s
                    )
                    .stroke(
                        Color(hex: zone.colorHex).opacity(0.6),
                        style: StrokeStyle(lineWidth: max(1.0, 1.5 * s), lineCap: .round)
                    )
                }
                
                // 4. Active Radiant Gradient Arc with CleanMyMac Ambient Glow
                if fraction > 0.005 {
                    // Ambient Glow behind active arc
                    GaugeArcShape(
                        startAngle: config.startAngle,
                        sweepAngle: fraction * config.sweepAngle,
                        center: center,
                        radius: radius
                    )
                    .stroke(
                        gradientPalette.first?.opacity(0.5) ?? currentAccentColor.opacity(0.5),
                        style: StrokeStyle(lineWidth: trackLineWidth + 3.5 * s, lineCap: .round)
                    )
                    .blur(radius: 3.5 * s)
                    .animation(arcAnimation, value: arcAnimationKey)
                    
                    // Main Gradient Arc
                    GaugeArcShape(
                        startAngle: config.startAngle,
                        sweepAngle: fraction * config.sweepAngle,
                        center: center,
                        radius: radius
                    )
                    .stroke(
                        LinearGradient(
                            colors: gradientPalette,
                            startPoint: .init(x: 0, y: 1),
                            endPoint: .init(x: 1, y: 0)
                        ),
                        style: StrokeStyle(lineWidth: trackLineWidth, lineCap: .round)
                    )
                    .animation(arcAnimation, value: arcAnimationKey)
                    
                    // Luminous Beacon Tip Dot
                    let currentAngleDeg = config.angleDegrees(forFraction: fraction)
                    let angleRad = currentAngleDeg * .pi / 180.0
                    let tipX = center.x + radius * CGFloat(cos(angleRad))
                    let tipY = center.y + radius * CGFloat(sin(angleRad))
                    
                    Circle()
                        .fill(colorScheme == .dark ? Color.white : (gradientPalette.last ?? currentAccentColor))
                        .frame(width: max(3.5, trackLineWidth * 0.72), height: max(3.5, trackLineWidth * 0.72))
                        .shadow(color: gradientPalette.last ?? currentAccentColor, radius: 3.5 * s)
                        .position(x: tipX, y: tipY)
                        .animation(arcAnimation, value: arcAnimationKey)
                }
                
                // 5. Clean Micro-Ticks & Numbers
                CleanTicksOverlay(
                    ticks: config.generateTicks(),
                    config: config,
                    center: center,
                    radius: radius,
                    trackLineWidth: trackLineWidth,
                    scale: s,
                    showLabels: size >= 70
                )
                
                // 6. Central Clean HUD Digital Readout
                CleanDigitalHUDReadout(
                    numberString: config.formatNumberOnly(value),
                    unit: config.unit,
                    title: config.title,
                    subtitle: subtitle,
                    statusText: statusBadge ?? zoneStatus.rawValue,
                    accentColor: gradientPalette.first ?? currentAccentColor,
                    scale: s,
                    showIcon: size >= 68,
                    center: center
                )
            }
        }
        .aspectRatio(1, contentMode: .fit)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(config.title)
        .accessibilityValue(accessibilityCustomValue ?? "\(config.formatValue(value)), \(zoneStatus.rawValue)")
    }
}

// MARK: - Subcomponents

private struct CleanDialFaceDisc: View {
    let radius: CGFloat
    let scale: CGFloat
    @Environment(\.colorScheme) private var colorScheme
    
    var body: some View {
        let isDark = colorScheme == .dark
        ZStack {
            // Soft Glass Outer Bezel
            Circle()
                .strokeBorder(
                    LinearGradient(
                        colors: isDark
                        ? [Color(hex: "#38BDF8").opacity(0.35), Color(hex: "#FF2E93").opacity(0.35), Color.white.opacity(0.06)]
                        : [Color.white, Color(hex: "#CBD5E1").opacity(0.8)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: max(0.8, 1.2 * scale)
                )
                .frame(width: radius * 2 + 10 * scale, height: radius * 2 + 10 * scale)
            
            // Translucent Frosted Glass Face
            Circle()
                .fill(
                    RadialGradient(
                        colors: isDark
                        ? [Color(hex: "#1A1738").opacity(0.75), Color(hex: "#0E0C22").opacity(0.92)]
                        : [Color.white.opacity(0.98), Color(hex: "#F1F5F9").opacity(0.95)],
                        center: .center,
                        startRadius: 0,
                        endRadius: radius
                    )
                )
                .frame(width: radius * 2 + 8 * scale, height: radius * 2 + 8 * scale)
                .shadow(
                    color: isDark ? Color.black.opacity(0.35) : Color.black.opacity(0.05),
                    radius: max(2, 5 * scale),
                    x: 0,
                    y: max(1, 2 * scale)
                )
        }
    }
}

private struct CleanTicksOverlay: View {
    let ticks: [GaugeTick]
    let config: AutomotiveGaugeConfig
    let center: CGPoint
    let radius: CGFloat
    let trackLineWidth: CGFloat
    let scale: CGFloat
    let showLabels: Bool
    @Environment(\.colorScheme) private var colorScheme
    
    var body: some View {
        ZStack {
            ForEach(ticks) { tick in
                let angleDeg = config.angleDegrees(forFraction: tick.fraction)
                let angleRad = angleDeg * .pi / 180.0
                let isMajor = tick.isMajor
                let tickLen: CGFloat = isMajor ? max(3.0, 4.5 * scale) : max(1.8, 2.5 * scale)
                let outerR = radius - trackLineWidth / 2 - 1.5 * scale
                let innerR = outerR - tickLen
                
                CleanTickLineShape(
                    center: center,
                    innerRadius: innerR,
                    outerRadius: outerR,
                    angleRad: angleRad
                )
                .stroke(
                    isMajor
                        ? (colorScheme == .dark ? MoraxTheme.textPrimary.opacity(0.65) : MoraxTheme.textSecondary)
                        : (colorScheme == .dark ? MoraxTheme.textMuted.opacity(0.3) : MoraxTheme.border),
                    lineWidth: isMajor ? max(0.9, 1.2 * scale) : max(0.6, 0.8 * scale)
                )
                
                // Tick Label for Major Ticks
                if isMajor && !tick.label.isEmpty && showLabels {
                    let labelR = innerR - 6.5 * scale
                    let lx = center.x + labelR * CGFloat(cos(angleRad))
                    let ly = center.y + labelR * CGFloat(sin(angleRad))
                    
                    Text(tick.label)
                        .font(.system(size: max(5.5, 6.8 * scale), weight: .bold, design: .rounded))
                        .fixedSize()
                        .foregroundStyle(MoraxTheme.textSecondary)
                        .position(x: lx, y: ly)
                }
            }
        }
    }
}

private struct CleanTickLineShape: Shape {
    let center: CGPoint
    let innerRadius: CGFloat
    let outerRadius: CGFloat
    let angleRad: Double
    
    func path(in rect: CGRect) -> Path {
        var path = Path()
        let cosA = CGFloat(cos(angleRad))
        let sinA = CGFloat(sin(angleRad))
        let p1 = CGPoint(x: center.x + innerRadius * cosA, y: center.y + innerRadius * sinA)
        let p2 = CGPoint(x: center.x + outerRadius * cosA, y: center.y + outerRadius * sinA)
        path.move(to: p1)
        path.addLine(to: p2)
        return path
    }
}

private struct CleanDigitalHUDReadout: View {
    let numberString: String
    let unit: String
    let title: String
    let subtitle: String?
    let statusText: String
    let accentColor: Color
    let scale: CGFloat
    let showIcon: Bool
    let center: CGPoint
    @Environment(\.colorScheme) private var colorScheme
    
    private var iconForTitle: String {
        let t = title.lowercased()
        if t.contains("cpu") { return "cpu" }
        if t.contains("gpu") { return "display" }
        if t.contains("memory") || t.contains("ram") || t.contains("unifi") || t.contains("mémoire") { return "memorychip" }
        if t.contains("swap") { return "arrow.triangle.2.circlepath" }
        if t.contains("power") || t.contains("puissance") { return "bolt.fill" }
        if t.contains("buffer") || t.contains("stockage") || t.contains("disk") { return "internaldrive" }
        return "gauge.with.needle"
    }
    
    var body: some View {
        let iconSize: CGFloat = max(6.5, 9.5 * scale)
        let numberSize: CGFloat = max(10.5, 20.0 * scale)
        let unitSize: CGFloat = max(6.5, 9.5 * scale)
        let titleSize: CGFloat = max(5.5, 7.2 * scale)
        let statusSize: CGFloat = max(5.5, 6.8 * scale)
        let subtitleSize: CGFloat = max(5.5, 6.8 * scale)
        let isDark = colorScheme == .dark
        let statusBg: Color = isDark ? accentColor.opacity(0.15) : accentColor.opacity(0.12)
        let statusStroke: Color = isDark ? Color.clear : accentColor.opacity(0.35)
        let statusHPadding: CGFloat = max(3.5, 5.0 * scale)
        let statusVPadding: CGFloat = max(0.8, 1.2 * scale)

        VStack(spacing: max(1.0, 2.0 * scale)) {
            if showIcon {
                Image(systemName: iconForTitle)
                    .font(.system(size: iconSize, weight: .bold))
                    .foregroundStyle(accentColor)
                    .padding(max(1.5, 2.5 * scale))
                    .background(accentColor.opacity(0.12))
                    .clipShape(Circle())
            }
            
            HStack(alignment: .firstTextBaseline, spacing: max(1.5, 2.0 * scale)) {
                Text(numberString)
                    .font(.system(size: numberSize, weight: .bold, design: .rounded))
                    .tabularFigures()
                    .foregroundStyle(MoraxTheme.textPrimary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.55)
                
                Text(unit)
                    .font(.system(size: unitSize, weight: .bold, design: .rounded))
                    .foregroundStyle(accentColor)
                    .lineLimit(1)
                    .fixedSize()
            }
            .frame(maxWidth: 82.0 * scale)
            
            Text(title.uppercased())
                .font(.system(size: titleSize, weight: .bold))
                .foregroundStyle(MoraxTheme.textSecondary)
                .lineLimit(1)
                .minimumScaleFactor(0.65)
                .frame(maxWidth: 84.0 * scale)
            
            Text(statusText)
                .font(.system(size: statusSize, weight: .bold))
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .foregroundStyle(accentColor)
                .padding(.horizontal, statusHPadding)
                .padding(.vertical, statusVPadding)
                .background(statusBg)
                .overlay(Capsule().stroke(statusStroke, lineWidth: 0.75))
                .clipShape(.capsule)
            
            if let sub = subtitle {
                Text(sub)
                    .font(.system(size: subtitleSize, weight: .medium, design: .monospaced))
                    .foregroundStyle(MoraxTheme.textMuted)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                    .frame(maxWidth: 96.0 * scale)
                    .padding(.top, max(0.5, 1.0 * scale))
            }
        }
        // Shift slightly downward into the wide waist and open bottom mouth of the 260° arc
        // so the top icon and numeric readout stay clear of the upper/side tick labels.
        .position(x: center.x, y: center.y + 7.5 * scale)
    }
}

// MARK: - Unavailable Placeholder Clean Gauge

public struct UnavailableGaugePlaceholder: View {
    public let title: String
    public let reason: String
    public let iconName: String
    public var style: CockpitGaugeStyle = .standard
    @Environment(\.colorScheme) private var colorScheme
    
    public init(
        title: String = "System Power",
        reason: String = String(localized: "macmon requis"),
        iconName: String = "bolt.slash",
        style: CockpitGaugeStyle = .standard
    ) {
        self.title = title
        self.reason = reason
        self.iconName = iconName
        self.style = style
    }
    
    public var body: some View {
        GeometryReader { geometry in
            let size = min(geometry.size.width, geometry.size.height)
            let s = max(0.45, size / 150.0)
            let center = CGPoint(x: geometry.size.width / 2, y: geometry.size.height / 2)
            let radius = 63.0 * s
            let trackLineWidth: CGFloat = max(3.5, 7.0 * s)
            
            ZStack {
                // Glass Disc
                CleanDialFaceDisc(radius: radius, scale: s)
                
                // Dashed Track Arc (260°)
                GaugeArcShape(
                    startAngle: 140.0,
                    sweepAngle: 260.0,
                    center: center,
                    radius: radius
                )
                .stroke(
                    MoraxTheme.border.opacity(0.6),
                    style: StrokeStyle(lineWidth: trackLineWidth, lineCap: .round, dash: [max(2.5, 4 * s), max(3.5, 6 * s)])
                )
                
                // Center Icon & Reason
                VStack(spacing: max(1.5, 3.0 * s)) {
                    Image(systemName: iconName)
                        .font(.system(size: max(9.5, 17.5 * s), weight: .semibold))
                        .foregroundStyle(MoraxTheme.textMuted)
                    
                    Text("—")
                        .font(.system(size: max(10, 20.0 * s), weight: .bold, design: .rounded))
                        .foregroundStyle(MoraxTheme.textMuted)
                    
                    Text(title.uppercased())
                        .font(.system(size: max(5.5, 7.5 * s), weight: .semibold))
                        .foregroundStyle(MoraxTheme.textMuted)
                        .lineLimit(1)
                        .minimumScaleFactor(0.65)
                        .frame(maxWidth: 84.0 * s)
                    
                    Text(reason)
                        .font(.system(size: max(5.5, 6.5 * s), weight: .medium))
                        .foregroundStyle(Color(hex: style.primaryAccentHex).opacity(0.85))
                        .padding(.horizontal, max(3.5, 5.0 * s))
                        .padding(.vertical, max(0.8, 1.0 * s))
                        .background(Color(hex: style.primaryAccentHex).opacity(0.12))
                        .clipShape(.capsule)
                        .lineLimit(1)
                        .minimumScaleFactor(0.65)
                        .frame(maxWidth: 92.0 * s)
                }
                .position(center)
            }
        }
        .aspectRatio(1, contentMode: .fit)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue("Indisponible, \(reason)")
    }
}

// MARK: - Input equality

/// Lets SwiftUI skip re-rendering a dial whose inputs did not change between two
/// telemetry samples (e.g. swap or disk buffer), even though the parent re-renders.
/// Environment values (Reduce Motion, color scheme) still invalidate it on their own.
extension AutomotiveGauge: Equatable {
    nonisolated public static func == (lhs: AutomotiveGauge, rhs: AutomotiveGauge) -> Bool {
        lhs.value == rhs.value
            && lhs.config == rhs.config
            && lhs.style == rhs.style
            && lhs.subtitle == rhs.subtitle
            && lhs.statusBadge == rhs.statusBadge
            && lhs.accessibilityCustomValue == rhs.accessibilityCustomValue
    }
}

#Preview("CleanMyMac Gauges") {
    HStack(spacing: 20) {
        AutomotiveGauge(
            value: 42.5,
            title: "CPU Utilisation",
            unit: "%",
            subtitle: "8P / 2E CORES"
        )
        
        AutomotiveGauge(
            value: 23.4,
            config: AutomotiveGaugeConfig(
                title: "Unified Memory",
                unit: "GB",
                minValue: 0,
                maxValue: 32,
                warningThreshold: 25,
                criticalThreshold: 29
            ),
            subtitle: "32 GB TOTAL"
        )
        
        AutomotiveGauge(
            value: 18.5,
            config: AutomotiveGaugeConfig(
                title: "System Power",
                unit: "W",
                minValue: 0,
                maxValue: 100,
                warningThreshold: 45,
                criticalThreshold: 75
            ),
            subtitle: "56.4°C TEMP"
        )
    }
    .padding(32)
    .background(CleanMyMacBackground())
}
