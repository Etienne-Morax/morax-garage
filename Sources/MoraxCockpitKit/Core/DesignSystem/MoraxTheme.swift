import SwiftUI
import AppKit

public enum MoraxTheme {
    // MARK: - Dynamic Color Helper
    public static func dynamicColor(dark: String, light: String) -> Color {
        Color(nsColor: NSColor(name: nil, dynamicProvider: { appearance in
            if appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua {
                return NSColor(hexString: dark)
            } else {
                return NSColor(hexString: light)
            }
        }))
    }

    // MARK: - Morax tokens (tokens.json v1.1.1, docs/MORAX-DESIGN.md)
    // Vivid tints are for fills/glass/glyphs on dark. Text and informative glyphs
    // always use the *Text variants (>= 4.5:1 on quiet backgrounds and paper).
    public static let accent = dynamicColor(dark: "#FFB04A", light: "#FFB04A")
    public static let accentDeep = dynamicColor(dark: "#FA734D", light: "#FA734D")
    public static let accentText = dynamicColor(dark: "#FFC173", light: "#8A5000")
    public static let successText = dynamicColor(dark: "#5CDB9E", light: "#166F46")
    public static let dangerText = dynamicColor(dark: "#FF8A92", light: "#B4232F")
    public static let cautionText = dynamicColor(dark: "#FFCC4D", light: "#855400")
    public static let calmText = dynamicColor(dark: "#8FB0FF", light: "#2A55C4")
    public static let violetText = dynamicColor(dark: "#B3A8FF", light: "#5A45D0")
    public static let pinkText = dynamicColor(dark: "#FF8CB3", light: "#B02A63")
    public static let skyText = dynamicColor(dark: "#8CD9FF", light: "#0B6385")
    public static let inkText = dynamicColor(dark: "#BFC1FF", light: "#262861")
    public static let paper = dynamicColor(dark: "#1E2040", light: "#FFFFFF")
    public static let ink = dynamicColor(dark: "#4A4CA8", light: "#262861")
    public static let onAccent = dynamicColor(dark: "#1F1300", light: "#1F1300")

    // Legacy aliases: light now resolves to the contrasted *Text variant, dark keeps the vivid tint.
    public static let electricCyan = dynamicColor(dark: "#00E5FF", light: "#0B6385")
    public static let electricBlue = dynamicColor(dark: "#38BDF8", light: "#0B6385")
    public static let deepIndigo = dynamicColor(dark: "#6366F1", light: "#262861")
    public static let neonViolet = dynamicColor(dark: "#8B5CF6", light: "#5A45D0")
    public static let vividPurple = dynamicColor(dark: "#A855F7", light: "#5A45D0")
    public static let hotPink = dynamicColor(dark: "#EC4899", light: "#B02A63")
    public static let neonRose = dynamicColor(dark: "#FF2E93", light: "#B4232F")
    public static let vividRose = dynamicColor(dark: "#F43F5E", light: "#B4232F")

    public static let inkBlack = Color(hex: "#080612")
    public static let warmOffWhite = Color(hex: "#F8FAFC")
    public static let oxbloodRed = dynamicColor(dark: "#F43F5E", light: "#B4232F")

    public static let successGreen = dynamicColor(dark: "#10B981", light: "#166F46")
    public static let warningAmber = dynamicColor(dark: "#F59E0B", light: "#855400")
    public static let infoBlue = dynamicColor(dark: "#38BDF8", light: "#2A55C4")
    public static let cleanPurple = dynamicColor(dark: "#A855F7", light: "#5A45D0")
    public static let cleanRose = dynamicColor(dark: "#FF2E93", light: "#B4232F")
    public static let cleanCoral = dynamicColor(dark: "#FB7185", light: "#B4232F")
    public static let cleanCrimson = dynamicColor(dark: "#FF2E93", light: "#B4232F")
    public static let cleanRuby = dynamicColor(dark: "#E11D74", light: "#B4232F")
    public static let cleanOrange = dynamicColor(dark: "#FB923C", light: "#855400")

    // MARK: - Dynamic Adaptive Colors (Light & Dark appearance)
    // Light background is never flat grey/white: quiet lavender (tokens quiet.light).
    public static let background: Color = dynamicColor(dark: "#0B0C1E", light: "#EEF0FF")
    public static let surface: Color = paper
    public static let surfaceSubtle: Color = dynamicColor(dark: "#1D1B3E", light: "#E0DEFA")
    public static let border: Color = dynamicColor(dark: "#2B2857", light: "#C7C9E8")
    public static let glassBorder: Color = dynamicColor(dark: "#3B3878", light: "#FFFFFF")

    public static let textPrimary: Color = dynamicColor(dark: "#F8FAFC", light: "#262861")
    public static let textSecondary: Color = dynamicColor(dark: "#CBD5E1", light: "#4A4A6A")
    public static let textMuted: Color = dynamicColor(dark: "#8B8FA8", light: "#5C5C7A")
    public static let textDisabled: Color = dynamicColor(dark: "#8B8FA8", light: "#8A8AA8")

    public static let sidebarBackground: Color = dynamicColor(dark: "#0D0C22", light: "#EEF0FF")
}

// MARK: - Blue-Violet Cosmic Modern Background View (Liquid Glass)
public struct CleanMyMacBackground: View {
    @Environment(\.colorScheme) private var colorScheme
    
    public init() {}
    
    public var body: some View {
        let isDark = colorScheme == .dark
        
        ZStack {
            // Authentic macOS Liquid Glass native blur backdrop
            VisualEffectBackdrop(
                material: isDark ? .hudWindow : .underWindowBackground,
                blendingMode: .behindWindow,
                state: .active,
                cornerRadius: 0
            )
            
            if isDark {
                // Base Deep Midnight Indigo Gradient with subtle translucency for Liquid Glass
                LinearGradient(
                    stops: [
                        .init(color: Color(hex: "#0E1029").opacity(0.88), location: 0.0),
                        .init(color: Color(hex: "#140F30").opacity(0.84), location: 0.45),
                        .init(color: Color(hex: "#0E0922").opacity(0.86), location: 0.80),
                        .init(color: Color(hex: "#080614").opacity(0.90), location: 1.0)
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
                
                // Ambient Blue & Violet Radial Auras (Cosmic Aurora Depth - ZERO Red)
                GeometryReader { geo in
                    let w = geo.size.width
                    let h = geo.size.height
                    
                    // Top-Right: Radiant Electric Violet Glow (Replaced Red/Rose)
                    RadialGradient(
                        colors: [
                            Color(hex: "#8B5CF6").opacity(0.24),
                            Color(hex: "#7C3AED").opacity(0.10),
                            Color.clear
                        ],
                        center: .topTrailing,
                        startRadius: 20,
                        endRadius: max(w, h) * 0.75
                    )
                    
                    // Center-Left: Vivid Electric Cyan / Azure Glow
                    RadialGradient(
                        colors: [
                            Color(hex: "#00C6FF").opacity(0.22),
                            Color(hex: "#3B82F6").opacity(0.08),
                            Color.clear
                        ],
                        center: .init(x: 0.12, y: 0.40),
                        startRadius: 10,
                        endRadius: max(w, h) * 0.55
                    )
                    
                    // Bottom-Center: Deep Electric Violet Aura
                    RadialGradient(
                        colors: [
                            Color(hex: "#6366F1").opacity(0.18),
                            Color(hex: "#4F46E5").opacity(0.06),
                            Color.clear
                        ],
                        center: .init(x: 0.65, y: 0.85),
                        startRadius: 10,
                        endRadius: max(w, h) * 0.50
                    )
                }
            } else {
                // Light mesh (tokens mesh.light): lavender-blue to peach, never flat grey/white.
                if #available(macOS 15.0, *) {
                    MeshGradient(
                        width: 3, height: 3,
                        points: [[0, 0], [0.5, 0], [1, 0], [0, 0.5], [0.5, 0.5], [1, 0.5], [0, 1], [0.5, 1], [1, 1]],
                        colors: [
                            Color(hex: "#E0E5FF"), Color(hex: "#CCD1FF"), Color(hex: "#E0D1FF"),
                            Color(hex: "#D6E3FF"), Color(hex: "#DBD1FF"), Color(hex: "#F2D6F5"),
                            Color(hex: "#EFF0FF"), Color(hex: "#FFE0D6"), Color(hex: "#FFD6A8"),
                        ],
                        smoothsColors: true
                    )
                } else {
                    LinearGradient(
                        stops: [
                            .init(color: Color(hex: "#E0E5FF"), location: 0.0),
                            .init(color: Color(hex: "#DBD1FF"), location: 0.5),
                            .init(color: Color(hex: "#FFD6A8"), location: 1.0),
                        ],
                        startPoint: .topLeading, endPoint: .bottomTrailing
                    )
                }
            }
        }
        .ignoresSafeArea()
    }
}

// MARK: - Glassmorphism View Modifiers
public struct CleanGlassCardModifier: ViewModifier {
    public var cornerRadius: CGFloat
    public var strokeColor: Color?
    public var hasHoverGlow: Bool
    public var isHovered: Bool
    @Environment(\.colorScheme) private var colorScheme
    
    public init(
        cornerRadius: CGFloat = 14,
        strokeColor: Color? = nil,
        hasHoverGlow: Bool = false,
        isHovered: Bool = false
    ) {
        self.cornerRadius = cornerRadius
        self.strokeColor = strokeColor
        self.hasHoverGlow = hasHoverGlow
        self.isHovered = isHovered
    }
    
    public func body(content: Content) -> some View {
        let isDark = colorScheme == .dark

        content
            .background(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(
                        isDark
                        ? Color(hex: "#12112C").opacity(isHovered ? 0.78 : 0.62)
                        : MoraxTheme.paper.opacity(isHovered ? 0.88 : 0.72)
                    )
                    .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            )
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(
                        strokeColor ?? (
                            isDark
                            ? (isHovered ? Color(hex: "#38BDF8").opacity(0.4) : Color(hex: "#2F2B5E").opacity(0.85))
                            : (isHovered ? MoraxTheme.accent.opacity(0.55) : Color.white.opacity(0.65))
                        ),
                        lineWidth: 1
                    )
            )
            .shadow(
                color: isDark
                ? (isHovered ? Color(hex: "#38BDF8").opacity(0.15) : Color.black.opacity(0.25))
                : MoraxTheme.ink.opacity(isHovered ? 0.10 : 0.06),
                radius: isHovered ? 10 : 8,
                x: 0,
                y: 2
            )
    }
}

extension View {
    public func cleanGlassCard(
        cornerRadius: CGFloat = 20,
        strokeColor: Color? = nil,
        hasHoverGlow: Bool = false,
        isHovered: Bool = false
    ) -> some View {
        modifier(CleanGlassCardModifier(
            cornerRadius: cornerRadius,
            strokeColor: strokeColor,
            hasHoverGlow: hasHoverGlow,
            isHovered: isHovered
        ))
    }
    
    public func cleanGlassSurface(cornerRadius: CGFloat = 10) -> some View {
        modifier(CleanGlassCardModifier(cornerRadius: cornerRadius))
    }
}

// MARK: - Helpers
extension NSColor {
    convenience init(hexString: String) {
        let hex = hexString.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        var int: UInt64 = 0
        Scanner(string: hex).scanHexInt64(&int)
        let a, r, g, b: UInt64
        switch hex.count {
        case 3:
            (a, r, g, b) = (255, (int >> 8) * 17, (int >> 4 & 0xF) * 17, (int & 0xF) * 17)
        case 6:
            (a, r, g, b) = (255, int >> 16, int >> 8 & 0xFF, int & 0xFF)
        case 8:
            (a, r, g, b) = (int >> 24, int >> 16 & 0xFF, int >> 8 & 0xFF, int & 0xFF)
        default:
            (a, r, g, b) = (255, 0, 0, 0)
        }
        self.init(
            srgbRed: CGFloat(r) / 255,
            green: CGFloat(g) / 255,
            blue: CGFloat(b) / 255,
            alpha: CGFloat(a) / 255
        )
    }
}

/// Memoized store for colors built from hex literals.
///
/// `Color(hex:)` is called hundreds of times per frame from gauge, navigation and
/// treemap drawing loops. Parsing the string every time is a dominant CPU cost, so
/// parsed colors are cached by their raw hex literal.
private enum HexColorCache {
    nonisolated(unsafe) private static var storage: [String: Color] = [:]
    private static let lock = NSLock()

    static func color(for hex: String) -> Color {
        lock.lock()
        defer { lock.unlock() }
        if let cached = storage[hex] { return cached }
        let color = parse(hex)
        storage[hex] = color
        return color
    }

    private static func parse(_ rawHex: String) -> Color {
        let hex = rawHex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        var int: UInt64 = 0
        Scanner(string: hex).scanHexInt64(&int)
        let a, r, g, b: UInt64
        switch hex.count {
        case 3:
            (a, r, g, b) = (255, (int >> 8) * 17, (int >> 4 & 0xF) * 17, (int & 0xF) * 17)
        case 6:
            (a, r, g, b) = (255, int >> 16, int >> 8 & 0xFF, int & 0xFF)
        case 8:
            (a, r, g, b) = (int >> 24, int >> 16 & 0xFF, int >> 8 & 0xFF, int & 0xFF)
        default:
            (a, r, g, b) = (255, 0, 0, 0)
        }
        return Color(
            .sRGB,
            red: Double(r) / 255,
            green: Double(g) / 255,
            blue: Double(b) / 255,
            opacity: Double(a) / 255
        )
    }
}

extension Color {
    public init(hex: String) {
        self = HexColorCache.color(for: hex)
    }
}

public struct TabularFigureModifier: ViewModifier {
    public func body(content: Content) -> some View {
        content
            .fontDesign(.monospaced)
            .monospacedDigit()
    }
}

extension View {
    public func tabularFigures() -> some View {
        modifier(TabularFigureModifier())
    }
}
