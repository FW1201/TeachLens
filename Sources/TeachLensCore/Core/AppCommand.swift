import CoreGraphics

enum AppCommand: Equatable {
    case activateStaticZoom
    case activateLiveZoom
    case activateDrawWithoutZoom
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