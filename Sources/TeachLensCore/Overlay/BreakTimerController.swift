import AppKit

private final class BreakTimerWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

enum BreakTimerError: LocalizedError {
    case noDisplay
    case backgroundImageUnavailable(String)
    case resourceAccessFailed(String)

    var errorDescription: String? {
        switch self {
        case .noDisplay:
            L10n.t("The active display could not be found.", "找不到目前使用的螢幕。")
        case .backgroundImageUnavailable(let path):
            path.isEmpty
                ? L10n.t("Choose a background image for the break timer first.", "請先選擇休息計時器的背景圖片。")
                : L10n.t("The break timer background image could not be loaded: \(path)", "無法載入休息計時器的背景圖片：\(path)")
        case .resourceAccessFailed(let description):
            description
        }
    }
}

enum BreakTimerLayout {
    nonisolated static func timerText(for seconds: Int) -> String {
        guard seconds > 0 else { return "0:00" }
        return String(format: "%2d:%02d", seconds / 60, seconds % 60)
    }

    /// The time after pressing ↑ or ↓: from 4:30, up is 5:00 and down is 4:00.
    nonisolated static func stepped(_ seconds: Int, minutes: Int) -> Int {
        let seconds = max(0, seconds)
        guard minutes != 0 else { return seconds }
        let whole = seconds / 60
        let start = minutes < 0 && seconds % 60 != 0 ? whole + 1 : whole
        return max(0, (start + minutes) * 60)
    }

    nonisolated static func expiredText(for seconds: Int) -> String {
        let elapsed = max(0, -seconds)
        return String(format: "(-%2d:%02d)", elapsed / 60, elapsed % 60)
    }

    nonisolated static func timerOrigin(textSize: CGSize, expiredSize: CGSize, bounds: CGRect, position: Int) -> CGPoint {
        let clampedPosition = min(max(position, 0), 8)
        let row = clampedPosition / 3
        let column = clampedPosition % 3
        let totalHeight = textSize.height + (expiredSize.height > 0 ? expiredSize.height + 10 : 0)

        let x: CGFloat
        switch column {
        case 0:
            x = 50
        case 1:
            x = (bounds.width - textSize.width) / 2
        default:
            x = bounds.width - textSize.width - 50
        }

        let y: CGFloat
        switch row {
        case 0:
            y = 50
        case 1:
            y = (bounds.height - textSize.height) / 2
        default:
            y = bounds.height - totalHeight - 50
        }
        return CGPoint(x: x, y: y)
    }

    /// Draws a background image into the (flipped, top-left origin) break timer
    /// view. The break timer view uses a flipped coordinate system, which would
    /// otherwise render images upside down, so this always passes
    /// `respectFlipped: true` to keep the image right-side up like Windows.
    @MainActor
    static func drawBackground(_ image: NSImage, in rect: CGRect, fraction: CGFloat) {
        image.draw(in: rect, from: .zero, operation: .sourceOver, fraction: fraction,
                   respectFlipped: true, hints: nil)
    }
}

@MainActor
final class BreakTimerController {
    private let displayManager: DisplayManager
    private let captureService: ScreenCaptureService
    private let settingsStore: SettingsStore
    private let userSelectedResourceAccess: UserSelectedResourceAccess
    private var window: NSWindow?
    private weak var timerView: BreakTimerView?
    private var onFinished: (() -> Void)?
    /// Keeps the display awake / screen saver suppressed while the break timer
    /// is on screen, matching Windows ZoomIt.
    private let idleSleepAssertion = IdleSleepAssertion()

    init(
        displayManager: DisplayManager,
        captureService: ScreenCaptureService,
        settingsStore: SettingsStore,
        userSelectedResourceAccess: UserSelectedResourceAccess
    ) {
        self.displayManager = displayManager
        self.captureService = captureService
        self.settingsStore = settingsStore
        self.userSelectedResourceAccess = userSelectedResourceAccess
    }

    var isActive: Bool { window != nil }

    func begin(settings: AppSettings, onFinished: @escaping () -> Void) async throws {
        close(notify: false)

        // Students read this, so it belongs on the screen they are shown.
        let shared = PresentationDisplay.fixedScreen.flatMap(PresentationDisplay.displayID)
        guard let display = displayManager.displays().first(where: { $0.id == shared }) ?? displayManager.activeDisplay() else {
            throw BreakTimerError.noDisplay
        }

        let backgroundImage = try await makeBackgroundImage(settings: settings, display: display)
        let window = BreakTimerWindow(
            contentRect: display.frame,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.level = .screenSaver
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        window.backgroundColor = .clear
        window.isOpaque = false
        window.alphaValue = CGFloat(min(max(settings.breakOpacity, 10), 100)) / 100
        window.acceptsMouseMovedEvents = true
        window.isReleasedWhenClosed = false
        window.sharingType = .readOnly

        let timerView = BreakTimerView(
            frame: CGRect(origin: .zero, size: display.frame.size),
            settings: settings,
            backgroundImage: backgroundImage,
            userSelectedResourceAccess: userSelectedResourceAccess,
            onSettingsChanged: { [weak self] updated in
                self?.persistRuntimeSettings(updated)
            },
            onClose: { [weak self] in
                self?.close()
            }
        )
        window.contentView = timerView
        window.makeKeyAndOrderFront(nil)
        FocusReturn.takeFocus()
        window.makeKey()
        window.makeFirstResponder(timerView)
        EscapeKey.shared.cover(window) { [weak self] in self?.close() }

        self.window = window
        self.timerView = timerView
        self.onFinished = onFinished
        idleSleepAssertion.begin(reason: "TeachLens break timer")
        timerView.start()
    }

    func close() {
        close(notify: true)
    }

    private func close(notify: Bool) {
        timerView?.prepareForClose()
        idleSleepAssertion.end()
        guard let window else { return }

        EscapeKey.shared.uncover(window)
        window.orderOut(nil)
        self.window = nil
        timerView = nil
        FocusReturn.giveBack()
        let completion = onFinished
        onFinished = nil
        DispatchQueue.main.async {
            window.close()
        }
        if notify {
            completion?()
        }
    }

    private func makeBackgroundImage(settings: AppSettings, display: DisplayDescriptor) async throws -> NSImage? {
        switch settings.breakBackgroundMode {
        case 1:
            let frame = try await captureService.captureDisplay(display)
            let image = NSImage(cgImage: frame.image, size: display.frame.size)
            image.isTemplate = false
            return image
        case 2:
            guard !settings.breakBackgroundFile.isEmpty else {
                throw BreakTimerError.backgroundImageUnavailable(settings.breakBackgroundFile)
            }
            do {
                return try userSelectedResourceAccess.withAccess(
                    to: .breakBackground,
                    legacyPath: settings.breakBackgroundFile
                ) { url in
                    let data = try Data(contentsOf: url)
                    guard let image = NSImage(data: data) else {
                        throw BreakTimerError.backgroundImageUnavailable(settings.breakBackgroundFile)
                    }
                    image.isTemplate = false
                    return image
                }
            } catch let error as BreakTimerError {
                throw error
            } catch {
                throw BreakTimerError.resourceAccessFailed(error.localizedDescription)
            }
        default:
            return nil
        }
    }

    private func persistRuntimeSettings(_ updated: AppSettings) {
        var settings = settingsStore.load()
        settings.breakTextColorRGB = updated.breakTextColorRGB
        settings.breakBackgroundColorRGB = updated.breakBackgroundColorRGB
        settingsStore.save(settings)
    }
}

@MainActor
private final class BreakTimerView: NSView {
    private var settings: AppSettings
    private let backgroundImage: NSImage?
    private let userSelectedResourceAccess: UserSelectedResourceAccess
    private let onSettingsChanged: (AppSettings) -> Void
    private let onClose: () -> Void
    private var timer: Timer?
    private var clock: CountdownClock
    /// Whole seconds left on `clock` when it was last read (negative: overtime).
    private var remainingSeconds: Int
    private var playedSoundAtZero = false
    private var scrollStepper = ScrollStepper(pointsPerStep: 24)

    override var acceptsFirstResponder: Bool { true }
    override var isFlipped: Bool { true }

    init(
        frame frameRect: NSRect,
        settings: AppSettings,
        backgroundImage: NSImage?,
        userSelectedResourceAccess: UserSelectedResourceAccess,
        onSettingsChanged: @escaping (AppSettings) -> Void,
        onClose: @escaping () -> Void
    ) {
        self.settings = settings
        self.backgroundImage = backgroundImage
        self.userSelectedResourceAccess = userSelectedResourceAccess
        self.onSettingsChanged = onSettingsChanged
        self.onClose = onClose
        let seconds = max(1, min(settings.breakDurationMinutes, 99)) * 60
        self.remainingSeconds = seconds
        self.clock = CountdownClock(seconds: seconds, now: Self.now())
        super.init(frame: frameRect)
        wantsLayer = true
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func start() {
        timer?.invalidate()
        clock = CountdownClock(seconds: remainingSeconds, now: Self.now())
        // Looks at the clock often, so a second never shows late; redraws only
        // when the number changes.
        let timer = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.tick()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        needsDisplay = true
    }

    func prepareForClose() {
        timer?.invalidate()
        timer = nil
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        let bounds = self.bounds

        NSColor(rgb: settings.breakBackgroundColorRGB).setFill()
        bounds.fill()

        if let backgroundImage {
            drawBackgroundImage(backgroundImage, in: bounds)
        }

        drawTimer(in: bounds)
    }

    override func keyDown(with event: NSEvent) {
        switch Int(event.keyCode) {
        case 53:
            onClose()
            return
        case 126:
            adjustByMinutes(1)
            return
        case 125:
            adjustByMinutes(-1)
            return
        case 124:
            adjustBySeconds(10)
            return
        case 123:
            adjustBySeconds(-10)
            return
        default:
            break
        }

        guard let character = event.charactersIgnoringModifiers?.uppercased().first else { return }
        if event.modifierFlags.contains(.control), character == "W" || character == "K" {
            settings.breakBackgroundColorRGB = character == "K" ? 0x000000 : 0xFFFFFF
            onSettingsChanged(settings)
            needsDisplay = true
            return
        }

        if let color = Self.colorRGB(for: character) {
            settings.breakTextColorRGB = color
            onSettingsChanged(settings)
            needsDisplay = true
        }
    }

    override func rightMouseDown(with event: NSEvent) {
        onClose()
    }

    override func scrollWheel(with event: NSEvent) {
        let steps = scrollStepper.steps(for: event)
        if steps != 0 { adjustByMinutes(steps) }
    }

    private static func now() -> TimeInterval { Date().timeIntervalSinceReferenceDate }

    /// Sets the time left. Reaching 0 by hand plays no sound; any time left
    /// arms the sound again.
    private func setRemaining(_ seconds: Int) {
        remainingSeconds = seconds
        clock = CountdownClock(seconds: seconds, now: Self.now())
        playedSoundAtZero = seconds == 0
        needsDisplay = true
    }

    private func tick() {
        let remaining = clock.remaining(at: Self.now())
        guard remaining != remainingSeconds else { return }
        remainingSeconds = remaining
        if remainingSeconds <= 0, settings.breakPlaySound, !playedSoundAtZero {
            playedSoundAtZero = true
            if !settings.breakSoundFile.isEmpty {
                do {
                    let played = try userSelectedResourceAccess.withAccess(
                        to: .breakSound,
                        legacyPath: settings.breakSoundFile
                    ) { url in
                        NSSound(contentsOf: url, byReference: false)?.play() ?? false
                    }
                    // An unreadable sound file must not end the break silently.
                    if !played { NSSound.beep() }
                } catch {
                    NSSound.beep()
                }
            } else {
                NSSound.beep()
            }
        }
        needsDisplay = true
    }

    private func drawBackgroundImage(_ image: NSImage, in bounds: CGRect) {
        // This view is flipped (top-left origin), so the image must be drawn
        // with flip awareness or it renders upside down (matches Windows).
        if settings.breakBackgroundMode == 1 {
            BreakTimerLayout.drawBackground(image, in: bounds, fraction: 0.31)
            return
        }

        if settings.breakBackgroundStretch {
            BreakTimerLayout.drawBackground(image, in: bounds, fraction: 1)
        } else {
            let size = image.size
            let origin = CGPoint(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2)
            BreakTimerLayout.drawBackground(image, in: CGRect(origin: origin, size: size), fraction: 1)
        }
    }

    private func drawTimer(in bounds: CGRect) {
        let text = BreakTimerLayout.timerText(for: remainingSeconds)
        let font = NSFont.monospacedDigitSystemFont(ofSize: max(24, bounds.height / 5), weight: .regular)
        let attributes: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: NSColor(rgb: settings.breakTextColorRGB)
        ]
        let attributed = NSAttributedString(string: text, attributes: attributes)
        let textSize = attributed.size()

        let expiredAttributed = makeExpiredAttributedString()
        let expiredSize = expiredAttributed?.size() ?? .zero
        let origin = BreakTimerLayout.timerOrigin(
            textSize: textSize,
            expiredSize: expiredSize,
            bounds: bounds,
            position: settings.breakTimerPosition
        )
        attributed.draw(at: origin)

        guard let expiredAttributed else { return }
        let expiredOrigin = CGPoint(
            x: origin.x + (textSize.width - expiredSize.width) / 2,
            y: origin.y + textSize.height + 10
        )
        expiredAttributed.draw(at: expiredOrigin)
    }

    private func makeExpiredAttributedString() -> NSAttributedString? {
        guard settings.breakShowExpiredTime, remainingSeconds < 0 else { return nil }
        let font = NSFont.monospacedDigitSystemFont(ofSize: max(18, bounds.height / 8), weight: .regular)
        return NSAttributedString(
            string: BreakTimerLayout.expiredText(for: remainingSeconds),
            attributes: [
                .font: font,
                .foregroundColor: NSColor(rgb: settings.breakTextColorRGB)
            ]
        )
    }

    private func adjustByMinutes(_ delta: Int) {
        guard remainingSeconds > 0 || delta > 0 else { return }
        setRemaining(BreakTimerLayout.stepped(remainingSeconds, minutes: delta))
    }

    private func adjustBySeconds(_ delta: Int) {
        guard remainingSeconds > 0 || delta > 0 else { return }
        let seconds = max(0, max(0, remainingSeconds) + delta)
        setRemaining(seconds - seconds % 10)
    }

    private static func colorRGB(for character: Character) -> UInt32? {
        switch character {
        case "R": 0xFF0000
        case "G": 0x00FF00
        case "B": 0x0000FF
        case "Y": 0xFFFF00
        case "O": 0xFFA500
        case "P": 0xFF69B4
        case "W": 0xFFFFFF
        case "K": 0x000000
        default: nil
        }
    }
}

private extension NSColor {
    convenience init(rgb: UInt32) {
        self.init(
            calibratedRed: CGFloat((rgb >> 16) & 0xFF) / 255,
            green: CGFloat((rgb >> 8) & 0xFF) / 255,
            blue: CGFloat(rgb & 0xFF) / 255,
            alpha: 1
        )
    }
}