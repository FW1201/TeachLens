import CoreGraphics

enum AppCommand: Equatable {
    case activateStaticZoom
    case activateLiveZoom
    case activateDrawWithoutZoom
    /// Pen and laser pointer on the screen while it keeps moving.
    case toggleLiveInk
    case zoomIn
    case zoomOutOrExit
    case toggleTyping(rightAligned: Bool)
    case increaseFontSize
    case decreaseFontSize
    case setTool(AnnotationTool)
    case setColor(AnnotationColor)
    case setHighlightColor(AnnotationColor)
    case increasePenWidth
    case decreasePenWidth
    case setPenWidth(CGFloat)
    case undo
    case clear
    case snipRegion(save: Bool)
    case snipOcr
    case startPanorama(save: Bool)
    case toggleRecording(region: Bool)
    /// Pause or go on with the running recording.
    case togglePauseRecording
    #if !TEACHLENS_APP_STORE
    case startDemoType
    case resetDemoType
    #endif
    case toggleBreakTimer
    case toggleKeystrokes
    case toggleSpotlight
    case toggleCaptions
    case toggleWhiteboard
    /// Hide (or bring back) everything students can see.
    case toggleHideOverlays
    /// Start or end the class.
    case toggleClass
    /// Start or stop the classroom countdown in the corner.
    case toggleCountdown
    case toggleDemoMirror(scope: DemoMirrorScope)
    case exit
}

/// What DemoMirror mirrors onto the second monitor: the entire source screen,
/// a user-selected region of it, or the window under the cursor.
enum DemoMirrorScope: Equatable {
    case screen
    case region
    case window
}

extension AppCommand {
    /// What a letter does while drawing: a colour, a tool, the width or Clear.
    /// Shift and a colour marks like a highlighter.
    static func drawingKey(_ key: String, shift: Bool) -> AppCommand? {
        let colors: [String: AnnotationColor] = ["r": .red, "g": .green, "b": .blue, "y": .yellow,
                                                 "o": .orange, "p": .pink, "w": .white, "k": .black]
        if let color = colors[key] { return shift ? .setHighlightColor(color) : .setColor(color) }
        switch key {
        case "f": return .setTool(.pen)
        case "l": return .setTool(.line)
        case "a": return .setTool(.arrow)
        case "h": return .setTool(.highlighter)
        // E erases all drawing, matching Windows ZoomIt.
        case "e": return .clear
        case "[": return .decreasePenWidth
        case "]": return .increasePenWidth
        default: return nil
        }
    }
}
