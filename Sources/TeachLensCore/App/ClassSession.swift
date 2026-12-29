import AppKit

/// "Start class" / "End class": one switch for the whole teaching setup.
///
/// Starting checks the two permissions a class depends on (Screen Recording
/// and Input Monitoring), remembers what is on now, applies the current course
/// mode (Lecture when none is chosen) and shows the Graphical Mode toolbar.
/// Ending puts everything back as it was before the class.
@MainActor
final class ClassSession: ObservableObject {
    @Published private(set) var inClass = false
    /// Whole minutes since the class started; nil outside a class.
    private(set) var minutes: Int? { didSet { if minutes != oldValue { onMinute?(minutes) } } }
    private var clock: Timer?

    private let courseModes: CourseModeController
    private let testCenter: TestCenter
    /// The setup before class. Also kept on disk, so it comes back even when
    /// TeachLens quits in the middle of a class.
    private var before: Before? {
        didSet {
            if let before, let data = try? JSONEncoder().encode(before) {
                UserDefaults.standard.set(data, forKey: Self.beforeKey)
            } else {
                UserDefaults.standard.removeObject(forKey: Self.beforeKey)
            }
        }
    }
    /// Collects what the class leaves, while it runs.
    private(set) var record: ClassRecord?
    /// The record of the last class, until the next one starts.
    private(set) var lastRecord: ClassRecord? { didSet { onRecordChange?() } }

    private struct Before: Codable {
        var mode: CourseMode
        var modeID: String?
    }

    private static let beforeKey = "classSession.before"

    /// Called whenever `inClass` changes (menu title, menu-bar icon).
    var onChange: ((Bool) -> Void)?
    /// Called at the start, every minute and at the end of a class.
    var onMinute: ((Int?) -> Void)?
    /// Called when the record of the last class appears or goes.
    var onRecordChange: (() -> Void)?
    /// Opens Settings ▸ Check & Test.
    var openCheck: (() -> Void)?
    /// Whether a screen recording is running, for the reminder at the end.
    var isRecording: (() -> Bool)?

    /// Starts collecting what the class leaves behind.
    var makeRecord: (() -> ClassRecord)?

    /// Permissions without which a class in this mode visibly fails.
    static func requiredPermissions(for mode: CourseMode) -> Set<String> {
        var needed: Set<String> = ["screen"]
        if mode.keystrokes { needed.insert("input") }
        if mode.captions { needed.formUnion(["mic", "speech"]) }
        return needed
    }

    /// What to warn about at the start. macOS is asking for the microphone
    /// itself when it was never asked before.
    static func missingPermissions(for mode: CourseMode, in permissions: [PermissionCheck]) -> [PermissionCheck] {
        let needed = requiredPermissions(for: mode)
        return permissions.filter { needed.contains($0.id) && $0.state == .missing }
    }

    init(courseModes: CourseModeController, testCenter: TestCenter) {
        self.courseModes = courseModes
        self.testCenter = testCenter
    }

    @objc func toggle() {
        inClass ? end() : start()
    }

    /// The mode a class starts with: the current one, or Lecture.
    var startingMode: CourseMode {
        let id = courseModes.currentModeID
        return courseModes.allModes.first { $0.id == id && $0.id != "break" }
            ?? CourseMode.builtIns.first { $0.id == "lecture" }!
    }

    func start() {
        guard !inClass else { return }
        before = Before(mode: courseModes.snapshot(name: "before-class"), modeID: courseModes.currentModeID)
        lastRecord = nil
        record = makeRecord?()

        var mode = startingMode
        mode.startBreakTimer = false
        mode.showToolbar = true
        courseModes.choose(mode, showToast: false)
        inClass = true
        onChange?(true)
        startClock()

        testCenter.refreshPermissions()
        let missing = Self.missingPermissions(for: mode, in: testCenter.permissions)
        if missing.isEmpty {
            let hidden = courseModes.overlaysHidden?() == true
            GlassToast.shared.show(symbol: "play.circle.fill", title: L10n.t("Class started", "開始上課"),
                                   message: hidden ? mode.name + L10n.t(" · overlays are still hidden", "，畫面提示仍在隱藏中") : mode.name,
                                   tint: .green)
        } else {
            let names = missing.map(\.title).joined(separator: L10n.t(", ", "、"))
            GlassToast.shared.show(
                symbol: "exclamationmark.triangle.fill",
                title: L10n.t("Class started — permission needed", "已開始上課，但缺少權限"),
                message: names, tint: .orange,
                action: GlassToast.Action(title: L10n.t("Fix", "修正")) { [weak self] in self?.openCheck?() }
            )
        }
    }

    private func startClock() {
        let start = Date()
        minutes = 0
        let clock = Timer(timeInterval: 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.minutes = Self.minutes(from: start, to: Date()) }
        }
        RunLoop.main.add(clock, forMode: .common)
        self.clock = clock
    }

    /// The clock ticks a hair before or after the full minute, so round.
    /// After a sleep of the Mac the time asleep counts too.
    static func minutes(from start: Date, to now: Date) -> Int {
        max(0, Int((now.timeIntervalSince(start) + 1) / 60))
    }

    static func text(minutes: Int) -> String {
        L10n.t("\(minutes) min", "\(minutes) 分")
    }

    func end() {
        guard inClass else { return }
        restoreSetup()
        let record = lastRecord
        let question = record?.summary
        if isRecording?() == true {
            GlassToast.shared.show(symbol: "record.circle", title: L10n.t("Class ended", "已下課"),
                                   message: L10n.t("Recording is still running — stop it to save the video.",
                                                   "錄影仍在進行，記得停止並存檔。"),
                                   tint: .red, duration: 4)
            guard let record, let question else { return }
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 4_500_000_000)
                Self.offer(record, question)
            }
        } else if let record, let question {
            Self.offer(record, question)
        } else {
            GlassToast.shared.show(symbol: "stop.circle.fill", title: L10n.t("Class ended", "已下課"),
                                   message: L10n.t("Your setup before class is back.", "已還原上課前的設定。"))
        }
    }

    /// Ends the class without a word, because TeachLens quits.
    func endQuietly() {
        if inClass { restoreSetup() }
    }

    private func restoreSetup() {
        if let before {
            courseModes.apply(before.mode, showToast: false)
            courseModes.markCurrent(before.modeID)
        }
        before = nil
        clock?.invalidate()
        clock = nil
        minutes = nil
        inClass = false
        onChange?(false)
        record?.finish()
        lastRecord = record?.summary == nil ? nil : record
        record = nil
    }

    private static func offer(_ record: ClassRecord, _ question: String) {
        GlassToast.shared.show(
            symbol: "tray.and.arrow.down", title: L10n.t("Class ended", "已下課"), message: question,
            action: GlassToast.Action(title: L10n.t("Save…", "儲存…")) { record.save() },
            duration: 12)
    }

    /// At launch: TeachLens quit during a class, so put the setup before that
    /// class back. False when there is nothing to restore.
    func restoreInterruptedClass() -> Bool {
        guard let data = UserDefaults.standard.data(forKey: Self.beforeKey),
              let saved = try? JSONDecoder().decode(Before.self, from: data) else { return false }
        UserDefaults.standard.removeObject(forKey: Self.beforeKey)
        var mode = saved.mode
        // Never switch the microphone on by itself at launch.
        mode.captions = false
        mode.startBreakTimer = false
        courseModes.apply(mode, showToast: false)
        courseModes.markCurrent(saved.modeID)
        GlassToast.shared.show(
            symbol: "arrow.uturn.backward.circle", title: L10n.t("The last class was not ended", "上次上課沒有按「下課」"),
            message: L10n.t("Your setup before that class is back.", "已還原上課前的設定。"), duration: 5)
        return true
    }
}
