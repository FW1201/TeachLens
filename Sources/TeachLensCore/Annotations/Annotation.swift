import AppKit

enum AnnotationTool: String, Equatable {
    case pen
    case line
    case rectangle
    case ellipse
    case arrow
    case text
    case highlighter
}

enum AnnotationColor: String, CaseIterable, Equatable {
    case red
    case green
    case blue
    case yellow
    case orange
    case pink
    case white
    case black

    var nsColor: NSColor {
        switch self {
        case .red: .systemRed
        case .green: .systemGreen
        case .blue: .systemBlue
        case .yellow: .systemYellow
        case .orange: .systemOrange
        case .pink: .systemPink
        case .white: .white
        case .black: .black
        }
    }

    var displayName: String {
        switch self {
        case .red: L10n.t("Red", "紅")
        case .green: L10n.t("Green", "綠")
        case .blue: L10n.t("Blue", "藍")
        case .yellow: L10n.t("Yellow", "黃")
        case .orange: L10n.t("Orange", "橘")
        case .pink: L10n.t("Pink", "粉紅")
        case .white: L10n.t("White", "白")
        case .black: L10n.t("Black", "黑")
        }
    }
}

struct AnnotationStyle: Equatable {
    var color: AnnotationColor
    var rootWidth: CGFloat
    var alpha: CGFloat

    /// Translucency used for highlighting (Shift+color and the highlighter
    /// tool), matching Windows ZoomIt's g_AlphaBlend (0x80 = 50%).
    static let highlightAlpha: CGFloat = 0.5

    static let `default` = AnnotationStyle(color: .red, rootWidth: 5, alpha: 1)
}

struct Annotation: Equatable {
    var tool: AnnotationTool
    var points: [CGPoint]
    var style: AnnotationStyle
    var text: String = ""
    var fontSize: CGFloat = 36
    var fontName: String = ""
    var rightAligned: Bool = false
}

/// The tool and colour the teacher drew with last, so the next drawing starts
/// with the same pen. The width is kept in the settings (`rootPenWidth`).
struct PenMemory: Equatable {
    static let toolKey = "penTool"
    static let colorKey = "penColor"

    var tool: AnnotationTool = .pen
    var color: AnnotationColor = AnnotationStyle.default.color

    static func load(_ defaults: UserDefaults = .standard) -> PenMemory {
        var memory = PenMemory()
        if let tool = defaults.string(forKey: toolKey).flatMap(AnnotationTool.init(rawValue:)), tool != .text { memory.tool = tool }
        if let color = defaults.string(forKey: colorKey).flatMap(AnnotationColor.init(rawValue:)) { memory.color = color }
        return memory
    }

    func save(_ defaults: UserDefaults = .standard) {
        defaults.set(tool.rawValue, forKey: Self.toolKey)
        defaults.set(color.rawValue, forKey: Self.colorKey)
    }
}
