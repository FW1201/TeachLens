#if DEBUG
import AppKit

/// Self-tests for TeachLens's teaching features beyond keystrokes.
@MainActor
enum TeachingSelfTests {
    static func run() throws {
        try testBilingualMerge()
        try testCaptionRefinement()
        try testPauseDetector()
        try testSpotlightPathContainsPointer()
        try testSpotlightSettingsDecode()
        try testSpotlightDimmingCoversScreen()
        try testCourseModeBuiltIns()
        try testCourseModeImportExport()
        try testCourseModeMerge()
        try testCountdownPlacement()
        try testWhiteboardCovered()
        try testPenMemory()
        try testWhiteboardRedo()
        try testWhiteboardMoveAndDuplicate()
        try testLaserTrail()
        try testDrawingKeys()
        try testLiveInk()
        try testOptionalShortcuts()
        try testRecordingSizeAndSettings()
        try testClassClock()
        try testMicrophoneLevel()
        try testWindowsEquivalents()
        try testCaptionFormats()
        try testCaptionSentenceTracker()
        try testWhiteboardPagesAndEraser()
        try testWhiteboardExportAndStore()
        try testLanguageSetting()
        try testSettingsPaneTitles()
        try testKeystrokeDemoSequence()
        try testBuildCommitFallback()
        try testShortcutDescriptions()
        try testGraphicalToolsLayout()
        try testWhiteboardScreenshotScaling()
        try testWhiteboardUndoSkipsNoOps()
        try testWhiteboardShapesAndPages()
        try testSettingsGroups()
        try testCaptionsOfPausedRecording()
        try testUnsavedTranscript()
        try testClassPermissions()
        try testQuitQuestion()
        try testChoosingCourseModes()
        try testRoomForKeystrokeCaption()
    }

    /// The video leaves out the pauses; its captions have to as well.
    private static func testCaptionsOfPausedRecording() throws {
        let said = [CaptionSegment(start: 12, end: 18, text: "before"), CaptionSegment(start: 25, end: 40, text: "pause"),
                    CaptionSegment(start: 48, end: 53, text: "across"), CaptionSegment(start: 55, end: 60, text: "after"),
                    CaptionSegment(start: 90, end: 95, text: "too late")]
        let cut = CaptionFormatter.slice(said, from: 10, to: 80, without: [20...50])
        try expect(cut == [CaptionSegment(start: 2, end: 8, text: "before"), CaptionSegment(start: 10, end: 13, text: "across"),
                           CaptionSegment(start: 15, end: 20, text: "after")], "Captions should skip the pauses: \(cut)")
        try expect(CaptionFormatter.slice(said, from: 10, to: 80, without: []) == CaptionFormatter.slice(said, from: 10, to: 80),
                   "Without pauses nothing changes")
        let two = CaptionFormatter.slice(said, from: 0, without: [0...10, 20...50])
        try expect(two.first?.start == 2 && two.last?.start == 50, "Several pauses add up: \(two)")

        var span = CaptionController.RecordedSpan(start: 5)
        span.setPaused(true, at: 10)
        span.setPaused(true, at: 11)
        span.setPaused(false, at: 15)
        span.setPaused(true, at: 20)
        span.finish(at: 30)
        try expect(span.pauses == [10...15, 20...30] && span.end == 30, "A recording may end during a pause: \(span)")
    }

    private static func testUnsavedTranscript() throws {
        let suite = "TeachLensSelfTest.captions.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suite) else { throw SelfTestError.failure("defaults") }
        defer { defaults.removePersistentDomain(forName: suite) }
        let captions = CaptionController(store: CaptionSettingsStore(defaults: defaults))
        try expect(captions.unsavedSentences() == 0, "An empty transcript needs no saving")
        captions.add(CaptionSegment(start: 1, end: 2, text: "one"))
        let mark = captions.mark()
        captions.add(CaptionSegment(start: 1e9, end: 1e9 + 1, text: "two"))
        try expect(captions.unsavedSentences() == 2, "Both sentences are unsaved")
        let excerpt = captions.transcript(since: mark)
        try expect(excerpt.segments.map(\.text) == ["two"], "A class keeps only what was said in it")
        captions.markSaved(excerpt)
        try expect(captions.unsavedSentences() == 1, "Saving the class leaves the sentence before it")
        captions.eraseTranscript()
        try expect(captions.transcript.isEmpty && captions.unsavedSentences() == 0, "Clearing removes everything")
        captions.add(CaptionSegment(start: 0, end: 1, text: "three"))
        captions.markSaved(excerpt)
        try expect(captions.unsavedSentences() == 1, "An excerpt of the old transcript says nothing about the new one")
        try expect(captions.transcript(since: mark).segments.map(\.text) == ["three"],
                   "After clearing, the new transcript belongs to the class as a whole")
        captions.setHidden(true)
        try expect(captions.hidden && !captions.isShowing, "Hidden captions don't show")
        captions.setHidden(false)
    }

    private static func testClassPermissions() throws {
        func check(_ id: String, _ state: PermissionCheck.State) -> PermissionCheck {
            PermissionCheck(id: id, title: id, purpose: "", state: state, needsRelaunch: false)
        }
        let all = [check("screen", .granted), check("input", .missing), check("mic", .missing), check("speech", .notAsked),
                   check("camera", .missing)]
        let quiet = CourseMode(id: "a", name: "a", keystrokes: false), talk = CourseMode(id: "b", name: "b", captions: true)
        try expect(ClassSession.missingPermissions(for: quiet, in: all).isEmpty, "A class without keystrokes needs no Input Monitoring")
        try expect(ClassSession.missingPermissions(for: talk, in: all).map(\.id) == ["input", "mic"],
                   "A class with captions needs the microphone; macOS asks for speech itself")
    }

    private static func testQuitQuestion() throws {
        try expect(QuitCheck.concerns(recording: false, unsaved: 0, inClass: false).isEmpty && QuitCheck.offer(for: []) == nil,
                   "Nothing going on: quit at once")
        let all = QuitCheck.concerns(recording: true, unsaved: 3, inClass: true)
        try expect(all == [.recording, .transcript(3), .inClass] && QuitCheck.offer(for: all) == .stopRecording,
                   "A running recording comes first")
        try expect(QuitCheck.offer(for: QuitCheck.concerns(recording: false, unsaved: 1, inClass: true)) == .saveTranscript,
                   "An unsaved transcript should be offered for saving")
        try expect(QuitCheck.offer(for: [.inClass]) == .endClass, "A class is ended before quitting")
    }

    /// The first mode that shows every key asks, and modes stay hidden while
    /// the overlays are hidden.
    private static func testChoosingCourseModes() throws {
        let suite = "TeachLensSelfTest.modes.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suite) else { throw SelfTestError.failure("defaults") }
        defer { defaults.removePersistentDomain(forName: suite) }
        let keystrokes = KeystrokeController(store: KeystrokeSettingsStore(defaults: defaults))
        let spotlight = SpotlightController(store: SpotlightSettingsStore(defaults: defaults))
        let modes = CourseModeController(keystrokes: keystrokes, spotlight: spotlight, store: CourseModeStore(defaults: defaults))
        keystrokes.setHidden(true)
        spotlight.setSuspended(true)
        defer { keystrokes.stop() }
        var asked = 0, answer = false
        modes.confirmEveryKey = { asked += 1; return answer }
        guard let coding = CourseMode.builtIns.first(where: { $0.id == "coding" }),
              let focus = CourseMode.builtIns.first(where: { $0.id == "focus" }),
              let lecture = CourseMode.builtIns.first(where: { $0.id == "lecture" }) else { throw SelfTestError.failure("modes") }
        modes.choose(lecture, showToast: false)
        try expect(asked == 0, "A mode with shortcuts only doesn't ask")
        modes.choose(coding, showToast: false)
        try expect(asked == 1 && keystrokes.settings.filter == .modifiers && keystrokes.settings.showHistory
            && modes.currentModeID == "coding", "Declining keeps the mode, with shortcuts only")
        answer = true
        modes.choose(coding, showToast: false)
        try expect(asked == 2 && keystrokes.settings.filter == .none, "Agreeing shows every key")
        modes.choose(focus, showToast: false)
        try expect(spotlight.spotlightOn && !spotlight.isShowing && !keystrokes.settings.enabled, "Focus is set up, but hidden")
        modes.choose(lecture, showToast: false)
        try expect(keystrokes.settings.enabled && keystrokes.hidden && !keystrokes.isActive && !spotlight.spotlightOn,
                   "Changing the mode must not end \"Hide overlays\"")
    }

    private static func testRoomForKeystrokeCaption() throws {
        var settings = KeystrokeSettings()
        let plain = settings.occupiedHeight
        settings.customShortcuts = [CustomShortcut(keys: ["MetaLeft", "KeyK"], label: " ")]
        try expect(settings.occupiedHeight == plain, "A shortcut without a caption takes no more room")
        settings.customShortcuts[0].label = "Brush"
        try expect(settings.occupiedHeight >= plain + 30, "Captions must keep clear of a shortcut's own caption")
    }

    private static func testSettingsGroups() throws {
        let groups = SettingsWindowController.paneGroups
        try expect(groups.count <= 8, "Settings should show at most eight groups, got \(groups.count)")
        let members = groups.flatMap(\.members)
        try expect(Set(members) == Set(SettingsWindowController.settingsTabTitles) && members.count == Set(members).count,
                   "Every settings pane should belong to exactly one group")
        for group in groups {
            let symbol = SettingsWindowController.paneSymbolName(for: group.id)
            try expect(NSImage(systemSymbolName: symbol, accessibilityDescription: nil) != nil,
                       "Group \(group.id) needs a resolvable SF Symbol, got \(symbol)")
        }
        try expect(groups.first?.id == "Check", "Check & Test should stay first")
    }

    private static func testWhiteboardShapesAndPages() throws {
        // Boards saved before shapes existed still load.
        let old = Data(#"{"points":[[1,2]],"color":{"r":0,"g":0,"b":0},"width":4,"isHighlighter":false}"#.utf8)
        let stroke = try JSONDecoder().decode(WhiteboardStroke.self, from: old)
        try expect(stroke.kind == .free, "Whiteboard: old strokes should load as free strokes")

        // The pen starts black, which nobody could see on a black page.
        let black = WhiteboardColor.palette[0], white = WhiteboardColor.palette[WhiteboardColor.palette.count - 1]
        let pen = WhiteboardModel(document: WhiteboardDocument())
        try expect(pen.ink == black, "Whiteboard: black ink on a white page")
        pen.document.currentPage.background = .black
        try expect(pen.ink == white && pen.color == black, "Whiteboard: black ink should turn white on a black page")
        pen.document.currentPage.imagePNG = Data([0])
        try expect(pen.ink == black, "Whiteboard: on a picture the chosen colour stays")

        var document = WhiteboardDocument()
        let box = WhiteboardStroke(points: [CGPoint(x: 100, y: 100), CGPoint(x: 300, y: 200)],
                                   color: WhiteboardColor.palette[0], width: 4, isHighlighter: false, kind: .rectangle)
        document.currentPage.strokes = [box]
        document.erase(at: CGPoint(x: 200, y: 150), radius: 10)
        try expect(document.currentPage.strokes.count == 1, "Whiteboard: erasing inside a box should not hit its outline")
        document.erase(at: CGPoint(x: 200, y: 100), radius: 10)
        try expect(document.currentPage.strokes.isEmpty, "Whiteboard: erasing on the box edge should remove it")

        document.addPage()
        document.addPage()
        document.currentIndex = 0
        document.movePage(from: 0, by: 2)
        try expect(document.currentIndex == 2, "Whiteboard: the moved current page should stay current")
    }

    private static func testWhiteboardScreenshotScaling() throws {
        let width = WhiteboardController.maxScreenshotWidth * 2, height = 1200
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let image = context.makeImage(),
              let png = WhiteboardController.storablePNG(image),
              let rep = NSBitmapImageRep(data: png) else { throw SelfTestError.failure("Whiteboard: screenshot PNG") }
        try expect(rep.pixelsWide == WhiteboardController.maxScreenshotWidth && rep.pixelsHigh == height / 2,
                   "Whiteboard: large screenshots should be scaled to the stored width, got \(rep.pixelsWide)×\(rep.pixelsHigh)")
    }

    private static func testWhiteboardUndoSkipsNoOps() throws {
        let model = WhiteboardModel(document: WhiteboardDocument())
        model.checkpoint()
        model.discardCheckpointIfUnchanged()
        try expect(!model.canUndo, "Whiteboard: a gesture that changed nothing should not use an undo step")
        model.checkpoint()
        model.document.currentPage.strokes.append(
            WhiteboardStroke(points: [.zero], color: WhiteboardColor.palette[0], width: 4, isHighlighter: false))
        model.discardCheckpointIfUnchanged()
        try expect(model.canUndo, "Whiteboard: a real change should keep its undo step")
        model.undo()
        try expect(model.document.currentPage.strokes.isEmpty && !model.canUndo, "Whiteboard: undo should restore the page")
    }

    private static func testGraphicalToolsLayout() throws {
        let screen = CGRect(x: 0, y: 25, width: 1440, height: 875)
        let home = GraphicalToolsLayout.defaultOrigin(in: screen)
        try expect(home.x + GraphicalToolsLayout.width <= screen.maxX && home.y >= screen.minY,
                   "The launcher should dock inside the bottom-right corner")
        let offRight = GraphicalToolsLayout.clampedOrigin(CGPoint(x: 5000, y: -300), in: screen)
        try expect(offRight.x == screen.maxX - GraphicalToolsLayout.width && offRight.y == screen.minY,
                   "The launcher should reach the corner of the screen and stay inside it")
        let tooHigh = GraphicalToolsLayout.clampedOrigin(CGPoint(x: 100, y: screen.maxY), in: screen)
        try expect(tooHigh.y == screen.maxY - GraphicalToolsLayout.collapsedHeight, "The launcher should reach the top edge")
        try expect(GraphicalToolsLayout.opensDown(originY: tooHigh.y, in: screen, items: 7, scale: 1)
                   && !GraphicalToolsLayout.opensDown(originY: home.y, in: screen, items: 7, scale: 1),
                   "The column should open below a launcher near the top, and above one near the bottom")
        let below = GraphicalToolsLayout.panelFrame(origin: tooHigh, in: screen, items: 7, scale: 1, open: true, down: true)
        try expect(below.maxY == screen.maxY && below.minY > screen.minY
                   && below.height == GraphicalToolsLayout.openHeight(items: 7, scale: 1),
                   "Opening downward should leave the launcher in place and show the whole column")
        let second = CGRect(x: 1440, y: 0, width: 1920, height: 1080)
        try expect(GraphicalToolsLayout.nearest(to: CGPoint(x: 700, y: 2000), in: [second, screen]) == 1
                   && GraphicalToolsLayout.nearest(to: CGPoint(x: 1500, y: -40), in: [screen, second]) == 1,
                   "Past an edge the launcher should stay on the nearest screen")
        // On a tall screen the open panel is exactly as tall as its content:
        // launcher + gap + column, with no empty glass.
        let items = ToolbarTool.defaultPinned.count + 1
        let wanted = GraphicalToolsLayout.collapsedHeight(scale: 1) + GraphicalToolsLayout.columnGap
            + GraphicalToolsLayout.columnHeight(items: items, scale: 1)
        try expect(GraphicalToolsLayout.expandedHeight(originY: home.y, in: screen, items: items, scale: 1) == wanted,
                   "The open toolbar should fit its six tools without empty space")
        try expect(wanted < 400, "Six tools should need well under 400 pt, got \(wanted)")
        for size in ToolbarSize.allCases {
            let scale = size.scale
            let available = GraphicalToolsLayout.columnHeight(items: items, scale: scale)
                - GraphicalToolsLayout.columnPadding
                - CGFloat(items) * (TeachLensChrome.iconHeight * scale + GraphicalToolsLayout.rowSpacing)
            try expect(abs(available - 24 * scale) < 0.001,
                       "The eye marker should have a 24 pt row that scales with toolbar size")
        }
        // Large buttons make it taller and wider; small ones smaller.
        let large = GraphicalToolsLayout.expandedHeight(originY: home.y, in: screen, items: items, scale: ToolbarSize.large.scale)
        let small = GraphicalToolsLayout.expandedHeight(originY: home.y, in: screen, items: items, scale: ToolbarSize.small.scale)
        try expect(small < wanted && wanted < large, "Toolbar height should follow the button size")
        try expect(GraphicalToolsLayout.width(scale: ToolbarSize.large.scale) > GraphicalToolsLayout.width,
                   "Large buttons need a wider toolbar")
        // Switching to Large while docked bottom-right keeps the right margin.
        let docked = CGRect(origin: home, size: CGSize(width: GraphicalToolsLayout.width,
                                                       height: GraphicalToolsLayout.collapsedHeight(scale: 1)))
        let grown = GraphicalToolsLayout.resizedOrigin(from: docked, toScale: ToolbarSize.large.scale, in: screen)
        let rightGap = screen.maxX - (grown.x + GraphicalToolsLayout.width(scale: ToolbarSize.large.scale))
        try expect(abs(rightGap - GraphicalToolsLayout.margin) < 0.001,
                   "A Large toolbar docked right should keep its \(GraphicalToolsLayout.margin) pt margin, got \(rightGap)")
        let leftDocked = CGRect(x: screen.minX + 40, y: home.y, width: GraphicalToolsLayout.width, height: 56)
        let leftGrown = GraphicalToolsLayout.resizedOrigin(from: leftDocked, toScale: ToolbarSize.large.scale, in: screen)
        try expect(leftGrown.x == leftDocked.minX, "A toolbar on the left keeps its left edge when resized")
        let short = CGRect(x: 0, y: 0, width: 800, height: 300)
        let low = GraphicalToolsLayout.clampedOrigin(CGPoint(x: 0, y: 200), in: short)
        let height = GraphicalToolsLayout.expandedHeight(originY: low.y, in: short)
        try expect(low.y + height <= short.maxY && height >= GraphicalToolsLayout.collapsedHeight,
                   "On a short screen the column should stay on screen and scroll")
        try expect(ToolbarTool.defaultPinned.count == 6 && Set(ToolbarTool.defaultPinned).count == 6,
                   "The toolbar should pin six distinct tools by default")
    }

    private static func testLanguageSetting() throws {
        let suite = "TeachLensSelfTest.Language.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suite) else { throw SelfTestError.failure("defaults") }
        let previousDefaults = L10n.defaults, previousForced = L10n.forcedLanguage
        defer {
            L10n.defaults = previousDefaults
            L10n.forcedLanguage = previousForced
            defaults.removePersistentDomain(forName: suite)
        }
        L10n.defaults = defaults
        L10n.forcedLanguage = nil
        try expect(L10n.language == .system, "Language should default to the system language")
        L10n.language = .zhHant
        try expect(L10n.isChinese && L10n.t("Zoom", "放大") == "放大", "Traditional Chinese should be used when chosen")
        L10n.language = .en
        try expect(!L10n.isChinese && L10n.t("Zoom", "放大") == "Zoom", "English should be used when chosen")
        try expect(L10n.language == .en, "The choice should persist")
    }

    private static func testSettingsPaneTitles() throws {
        let previous = L10n.forcedLanguage
        defer { L10n.forcedLanguage = previous }
        let ids = SettingsWindowController.settingsTabTitles
        try expect(ids.first == "Check", "Check & Test should be the first pane")
        for id in ["Captions", "Modes", "Whiteboard"] {
            try expect(ids.contains(id), "Expected a \(id) pane")
        }
        L10n.forcedLanguage = "zh-Hant"
        for id in ids where id != "DemoType" && id != "DemoMirror" {
            let title = SettingsWindowController.displayTitle(for: id)
            try expect(title != id, "Pane \(id) should have a Chinese title")
        }
        L10n.forcedLanguage = "en"
        try expect(SettingsWindowController.displayTitle(for: "Check") == "Check & Test", "English title for Check")
        try expect(Set(ids).count == ids.count, "Pane ids must be unique")
    }

    private static func testKeystrokeDemoSequence() throws {
        let groups = KeystrokeController.demoGroups()
        let rendered = groups.map { $0.modifierGlyphs + $0.chips.map(\.text).joined() + ($0.count > 1 ? "×\($0.count)" : "") }
        try expect(rendered == ["⌘C", "⇧⌘4", "⌘Z×3"], "Demo should show ⌘C, ⇧⌘4, ⌘Z ×3, got \(rendered)")
    }

    private static func testBuildCommitFallback() throws {
        try expect(AppInfo.resolveCommit(from: nil) == "unknown", "Missing commit should read unknown")
        try expect(AppInfo.resolveCommit(from: ["TeachLensCommit": "abc1234"]) == "abc1234", "Commit should be read from Info.plist")
    }

    private static func testShortcutDescriptions() throws {
        let previous = L10n.forcedLanguage
        L10n.forcedLanguage = "zh-Hant"
        defer { L10n.forcedLanguage = previous }
        try expect(TestCenter.describe(.toggleWhiteboard) == "白板", "Shortcut names should be localized")
        try expect(TestCenter.describe(.toggleKeystrokes) == "顯示按鍵", "Shortcut names should be localized")
    }

    private static func testWhiteboardPagesAndEraser() throws {
        var doc = WhiteboardDocument()
        let stroke = WhiteboardStroke(points: [CGPoint(x: 100, y: 100), CGPoint(x: 200, y: 100)],
                                      color: WhiteboardColor.palette[1], width: 4, isHighlighter: false)
        doc.currentPage.strokes.append(stroke)
        doc.addPage()
        doc.addPage()
        try expect(doc.pages.count == 3 && doc.currentIndex == 2, "Adding pages should move to the new page")
        doc.go(-5)
        try expect(doc.currentIndex == 0, "Navigation should clamp at the first page")
        doc.erase(at: CGPoint(x: 150, y: 300), radius: 10)
        try expect(doc.currentPage.strokes.count == 1, "Erasing far away should keep the stroke")
        doc.erase(at: CGPoint(x: 150, y: 104), radius: 10)
        try expect(doc.currentPage.strokes.isEmpty, "Erasing on the stroke should remove it")
        doc.deleteCurrentPage()
        try expect(doc.pages.count == 2, "Deleting should remove a page")
    }

    private static func testWhiteboardExportAndStore() throws {
        var doc = WhiteboardDocument()
        doc.currentPage.background = .grid
        doc.currentPage.strokes.append(WhiteboardStroke(points: [CGPoint(x: 10, y: 10), CGPoint(x: 800, y: 500)],
                                                        color: WhiteboardColor.palette[2], width: 6, isHighlighter: false))
        for _ in 0..<49 { doc.addPage(after: .lines) }
        let pdf = WhiteboardRenderer.pdfData(doc)
        guard let provider = CGDataProvider(data: pdf as CFData), let parsed = CGPDFDocument(provider) else {
            throw SelfTestError.failure("Teaching: whiteboard PDF did not parse")
        }
        try expect(parsed.numberOfPages == 50, "Expected a 50-page PDF, got \(parsed.numberOfPages)")
        try expect(WhiteboardRenderer.pngData(doc.pages[0]) != nil, "PNG export should succeed")

        let url = FileManager.default.temporaryDirectory.appendingPathComponent("TeachLensSelfTest-\(UUID().uuidString)/whiteboard.json")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let store = WhiteboardStore(url: url)
        store.save(doc)
        try expect(store.load() == doc, "Whiteboard should round-trip through its store")
    }

    private static func testCaptionFormats() throws {
        let segments = [
            CaptionSegment(start: 1.5, end: 4.25, text: "大家好"),
            CaptionSegment(start: 3_661.0, end: 3_663.5, text: "Second line"),
        ]
        let srt = CaptionFormatter.srt(segments)
        try expect(srt.hasPrefix("1\n00:00:01,500 --> 00:00:04,250\n大家好\n"), "Unexpected SRT:\n\(srt)")
        try expect(srt.contains("2\n01:01:01,000 --> 01:01:03,500\nSecond line"), "Hours should be formatted")
        let vtt = CaptionFormatter.vtt(segments)
        try expect(vtt.hasPrefix("WEBVTT\n\n00:00:01.500 --> 00:00:04.250\n大家好"), "Unexpected VTT:\n\(vtt)")
        let sliced = CaptionFormatter.slice(segments, from: 2, to: 10)
        try expect(sliced.count == 1 && sliced[0].start == 0 && sliced[0].end == 2.25,
                   "Slicing should shift times to the recording start, got \(sliced)")
    }

    private static func testCaptionSentenceTracker() throws {
        var tracker = CaptionSentenceTracker()
        tracker.partial("今天", at: 10)
        tracker.partial("今天我們", at: 10.4)
        try expect(tracker.finishIfDue(at: 11) == nil, "No pause yet")
        let segment = tracker.finishIfDue(at: 11.7)
        try expect(segment == CaptionSegment(start: 10, end: 10.5, text: "今天我們"), "Pause should end the sentence, got \(String(describing: segment))")
        try expect(tracker.finishIfDue(at: 20) == nil, "Tracker should be empty after finishing")
        tracker.partial("long", at: 30)
        for i in 1...60 { tracker.partial("long \(i)", at: 30 + Double(i)) }
        try expect(tracker.finishIfDue(at: 90.5) != nil, "Long requests should rotate before the one-minute limit")
    }

    private static func testWindowsEquivalents() throws {
        func w(_ names: [String]) -> String? { WindowsEquivalent.text(for: names) }
        let cmd = KeyName.metaLeft, shift = KeyName.shiftLeft, opt = KeyName.alt, ctrl = KeyName.controlLeft
        let cases: [([String], String?)] = [
            ([cmd, "KeyC"], "Ctrl + C"),
            ([cmd, shift, "KeyZ"], "Ctrl + Y"),
            ([shift, cmd, "KeyS"], "Ctrl + Shift + S"),
            ([cmd, "KeyQ"], "Alt + F4"),
            ([cmd, "Tab"], "Alt + Tab"),
            ([opt, cmd, "Escape"], "Ctrl + Alt + Delete"),
            ([cmd, shift, "Num4"], "⊞ Win + Shift + S"),
            ([cmd, "LeftArrow"], "Home"),
            ([opt, "LeftArrow"], "Ctrl + ←"),
            ([opt, "KeyE"], "Alt + E"),
            ([ctrl, KeyName.mouseLeft], "Right-click"),
            (["Return"], "Enter"),
            (["KeyA"], nil),
        ]
        for (names, expected) in cases {
            try expect(w(names) == expected, "Windows equivalent of \(names) should be \(expected ?? "nil"), got \(w(names) ?? "nil")")
        }
    }

    private static func testCourseModeBuiltIns() throws {
        let modes = CourseMode.builtIns
        try expect(Set(modes.map(\.id)) == CourseMode.builtInIDs, "Expected the four built-in modes")
        try expect(modes.first { $0.id == "focus" }?.spotlight == true, "Focus mode should turn on the spotlight")
        try expect(modes.first { $0.id == "break" }?.startBreakTimer == true, "Break mode should start the break timer")
        for mode in modes {
            try expect(NSImage(systemSymbolName: mode.symbol, accessibilityDescription: nil) != nil,
                       "Mode \(mode.id) has an unknown symbol \(mode.symbol)")
        }
    }

    private static func testCourseModeImportExport() throws {
        let custom = CourseMode(id: "custom-1", name: "Lab", keystrokes: true, keystrokeFilter: .none, spotlight: true)
        let data = try CourseModeStore.encode(CourseMode.builtIns + [custom])
        let decoded = try CourseModeStore.decode(data)
        try expect(decoded.count == 5, "Expected five modes back, got \(decoded.count)")
        try expect(decoded.allSatisfy { !$0.isBuiltIn }, "Imported modes must never replace built-in ids")
        try expect(decoded.last?.name == "Lab" && decoded.last?.id == "custom-1" && decoded.last?.spotlight == true,
                   "Custom mode should round-trip")
        let bare = try CourseModeStore.decode(Data(#"[{"id":"x","name":"Bare"}]"#.utf8))
        try expect(bare.first?.keystrokes == true && bare.first?.captions == false, "Missing fields should use defaults")

        let suite = "TeachLensSelfTest.Modes.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suite) else { throw SelfTestError.failure("defaults") }
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = CourseModeStore(defaults: defaults)
        store.saveCustomModes(CourseMode.builtIns + [custom])
        try expect(store.customModes() == [custom], "Only custom modes should be stored")
        store.currentModeID = "focus"
        try expect(store.currentModeID == "focus", "Current mode should persist")
    }

    /// Importing the same file twice, or one written by an earlier version
    /// (built-in modes included), must not fill the list with copies.
    private static func testCourseModeMerge() throws {
        let lab = CourseMode(id: "custom-1", name: "Lab", keystrokes: true, keystrokeFilter: .none, spotlight: true)
        let old = try CourseModeStore.decode(CourseModeStore.encode(CourseMode.builtIns + [lab]))
        let first = CourseModeStore.merge(old, into: [])
        try expect(first.added == 1 && first.modes.map(\.name) == ["Lab"], "Only the teacher's own mode should arrive, got \(first.modes.map(\.name))")
        let second = CourseModeStore.merge(old, into: first.modes)
        try expect(second.added == 0 && second.modes == first.modes, "A second import should add nothing")
        var changed = lab
        changed.spotlight = false
        let third = CourseModeStore.merge([changed], into: first.modes)
        try expect(third.added == 1 && Set(third.modes.map(\.id)).count == 2, "A changed mode should arrive under its own id")
    }

    private static func testCountdownPlacement() throws {
        let screen = CGRect(x: 100, y: 50, width: 1000, height: 700)
        let size = CGSize(width: 268, height: 84)
        let corner = CountdownPlacement.frame(size: size, offset: CGSize(width: 16, height: 16), in: screen)
        try expect(corner.maxX == 1084 && corner.maxY == 734, "The countdown should start in the top-right corner, got \(corner)")
        let moved = CGRect(x: 300, y: 200, width: size.width, height: size.height)
        let offset = CountdownPlacement.offset(of: moved, in: screen)
        try expect(CountdownPlacement.frame(size: size, offset: offset, in: screen) == moved, "A dragged countdown should stay where it was put")
        let small = CGRect(x: 0, y: 0, width: 400, height: 300)
        try expect(small.contains(CountdownPlacement.frame(size: size, offset: offset, in: small)), "It must stay on a smaller screen")
        try expect(CountdownPlacement.offset(of: screen.offsetBy(dx: 50, dy: 50), in: screen) == .zero, "Dragged past the edge counts as the edge")
    }

    private static func testWhiteboardCovered() throws {
        let board = CGRect(x: 0, y: 0, width: 800, height: 600)
        try expect(!WhiteboardController.isCovered(board, by: []), "Nothing above means it can be seen")
        try expect(!WhiteboardController.isCovered(board, by: [CGRect(x: 790, y: 0, width: 500, height: 600)]), "A window at the edge covers nothing")
        try expect(WhiteboardController.isCovered(board, by: [CGRect(x: 400, y: 100, width: 500, height: 600)]), "A window on half of it covers it")
    }

    private static func testWhiteboardRedo() throws {
        let model = WhiteboardModel(document: WhiteboardDocument())
        func draw(_ x: Double) {
            model.checkpoint()
            model.document.currentPage.strokes.append(
                WhiteboardStroke(points: [CGPoint(x: x, y: 10)], color: WhiteboardColor.palette[0], width: 4, isHighlighter: false))
        }
        draw(1); draw(2)
        model.undo(); model.undo()
        try expect(model.document.currentPage.isEmpty && model.canRedo && !model.canUndo, "Undo should take both strokes back")
        model.redo()
        try expect(model.document.currentPage.strokes.count == 1 && model.canUndo && model.canRedo, "Redo should bring one back")
        model.checkpoint()
        model.discardCheckpointIfUnchanged()
        try expect(model.canRedo, "A gesture that changed nothing must keep Redo")
        draw(3)
        try expect(!model.canRedo && model.document.currentPage.strokes.count == 2, "Something new ends Redo")
        model.redo()
        try expect(model.document.currentPage.strokes.count == 2, "Redo with nothing to redo changes nothing")
    }

    private static func testWhiteboardMoveAndDuplicate() throws {
        let ink = WhiteboardColor.palette[0]
        let line = WhiteboardStroke(points: [CGPoint(x: 100, y: 100), CGPoint(x: 300, y: 100)], color: ink, width: 4, isHighlighter: false, kind: .line)
        let circle = WhiteboardStroke(points: [CGPoint(x: 400, y: 200), CGPoint(x: 800, y: 600)], color: ink, width: 4, isHighlighter: false, kind: .ellipse)
        var document = WhiteboardDocument()
        document.currentPage.strokes = [line, circle]
        let page = document.currentPage
        try expect(page.topStroke(at: CGPoint(x: 200, y: 105)) == 0, "A line is grabbed near its ink")
        try expect(page.topStroke(at: CGPoint(x: 400, y: 400)) == 1 && page.topStroke(at: CGPoint(x: 600, y: 400)) == 1,
                   "An ellipse is grabbed at its rim or from inside")
        try expect(page.topStroke(at: CGPoint(x: 1200, y: 900)) == nil, "Nothing to grab on empty paper")
        try expect(!document.hasStroke(at: CGPoint(x: 600, y: 400), radius: 14) && document.hasStroke(at: CGPoint(x: 600, y: 200), radius: 14),
                   "The eraser touches the rim of an ellipse, not its middle")

        let moved = line.moved(from: CGPoint(x: 200, y: 100), to: CGPoint(x: 250, y: 160))
        try expect(moved.points == [CGPoint(x: 150, y: 160), CGPoint(x: 350, y: 160)], "Unexpected move: \(moved.points)")
        let away = line.moved(from: CGPoint(x: 200, y: 100), to: CGPoint(x: 5000, y: -900))
        try expect(away.points == [CGPoint(x: 1500, y: 0), CGPoint(x: 1700, y: 0)], "The grabbed point must stay on the page: \(away.points)")

        document.addPage()
        document.go(-1)
        document.duplicateCurrentPage()
        try expect(document.pages.count == 3 && document.currentIndex == 1 && document.pages[1] == document.pages[0],
                   "The copy should come right after the page")
        document.currentPage.strokes.removeAll()
        try expect(document.pages[0].strokes.count == 2, "Changing the copy must not change the original")
        let saved = try JSONDecoder().decode(WhiteboardDocument.self, from: JSONEncoder().encode(document))
        try expect(saved == document, "An ellipse should survive saving")
    }

    private static func testLaserTrail() throws {
        var laser = LaserTrail()
        laser.begin(at: CGPoint(x: 10, y: 10), now: 0)
        laser.add(CGPoint(x: 50, y: 10), now: 0.5)
        try expect(!laser.isResting && laser.rect.contains(CGPoint(x: 50, y: 10)), "Two points make a trail")
        laser.fade(now: 1.8)
        try expect(laser.isResting && laser.strokes[0][0].point == CGPoint(x: 50, y: 10), "The dot stays under a resting pointer")
        laser.fade(now: 60)
        try expect(laser.isResting, "However long it rests")
        laser.add(CGPoint(x: 60, y: 10), now: 90)
        laser.fade(now: 90.1)
        try expect(laser.strokes[0].count == 2, "Moving on starts from the dot")
        laser.isHeld = false
        laser.fade(now: 92)
        try expect(laser.isEmpty, "A released laser fades completely")
    }

    private static func testDrawingKeys() throws {
        try expect(AppCommand.drawingKey("r", shift: false) == .setColor(.red), "R is red")
        try expect(AppCommand.drawingKey("p", shift: true) == .setHighlightColor(.pink), "Shift marks")
        try expect(AppCommand.drawingKey("e", shift: false) == .clear && AppCommand.drawingKey("]", shift: false) == .increasePenWidth,
                   "E clears and ] widens")
        // D is the laser on the live screen, T typing on a frozen one.
        try expect(["d", "t", "q", ""].allSatisfy { AppCommand.drawingKey($0, shift: false) == nil }, "Other keys are free")
    }

    /// The live screen shows ink through a clear window, and only a pen takes
    /// the mouse and the keyboard.
    private static func testLiveInk() throws {
        let frame = CGRect(x: 0, y: 0, width: 200, height: 100)
        let panel = LiveInk.makePanel(frame: frame)
        panel.takesInput = true
        try expect(panel.canBecomeKey && !panel.ignoresMouseEvents && !panel.isOpaque, "The pen takes clicks and keys")
        panel.takesInput = false
        try expect(!panel.canBecomeKey && panel.ignoresMouseEvents, "The laser leaves both to the app beneath")

        let annotations = AnnotationController()
        let view = LiveInkView(frame: frame, annotations: annotations)
        let container = view.makeContainer()
        annotations.apply(.setPenWidth(10))
        annotations.begin(at: CGPoint(x: 20, y: 20))
        annotations.end(at: CGPoint(x: 180, y: 20))
        view.updateScene()
        guard let context = CGContext(data: nil, width: 200, height: 100, bitsPerComponent: 8, bytesPerRow: 800,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let layer = view.scene.layer, let data = context.data else { throw SelfTestError.failure("bitmap") }
        layer.layoutIfNeeded()
        layer.render(in: context)
        func pixel(_ x: Int, _ y: Int) -> [UInt8] {
            (0..<4).map { data.load(fromByteOffset: y * 800 + x * 4 + $0, as: UInt8.self) }
        }
        let ink = pixel(100, 20), empty = pixel(100, 70)
        try expect(ink[3] == 255 && ink[0] > 180 && ink[2] < 120, "The stroke should be red near the top, got \(ink)")
        try expect(empty[3] <= 2, "The rest should let the screen through, got \(empty)")
        try expect(container.subviews.count == 2, "Ink beneath, input above")

        view.usesLaser = true
        view.moveLaser(to: CGPoint(x: 50, y: 50), now: 1)
        try expect(view.laser.isResting, "The laser starts under the pointer")
        view.moveLaser(to: CGPoint(x: 500, y: 50), now: 1.1)
        try expect(!view.laser.isHeld, "On another screen it goes out")
        view.usesLaser = false
        try expect(view.laser.isEmpty && annotations.annotationSnapshot.count == 1, "Back to the pen the drawing is still there")
    }

    private static func testOptionalShortcuts() throws {
        let suite = "TeachLensSelfTest.Optional.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suite) else { throw SelfTestError.failure("defaults") }
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = UserDefaultsSettingsStore(defaults: defaults)
        var settings = store.load()
        let optional: Set<String> = ["Live Drawing", "Pause Recording", "Class"]
        func registered(_ settings: AppSettings) -> Set<String> {
            optional.intersection(HotkeyConflicts.registeredShortcuts(app: settings).map(\.name))
        }
        try expect(registered(settings).isEmpty, "They are off until the teacher chooses a shortcut")
        let modifiers = NSEvent.ModifierFlags([.control, .option]).rawValue
        settings.liveInkHotKeyCode = 2; settings.liveInkHotKeyModifiers = modifiers
        settings.pauseRecordHotKeyCode = 35; settings.pauseRecordHotKeyModifiers = modifiers
        settings.classSessionHotKeyCode = 8; settings.classSessionHotKeyModifiers = modifiers
        store.save(settings)
        let saved = store.load()
        try expect(saved == settings && registered(saved) == optional, "Chosen shortcuts should be saved and registered")
        try expect(HotkeyConflicts.conflict(keyCode: 35, modifiers: modifiers, app: saved) == "Pause Recording", "And they count as taken")
    }

    private static func testRecordingSizeAndSettings() throws {
        func size(_ width: Int, _ height: Int, _ fullHD: Bool = true) -> [Int] {
            let result = RecordingSize.fitted(width: width, height: height, fullHD: fullHD)
            return [result.width, result.height]
        }
        try expect(size(5120, 2880) == [1920, 1080] && size(1080 * 4, 1920 * 4) == [1080, 1920], "A 5K screen fits Full HD, standing too")
        try expect(size(3024, 1964) == [1662, 1080], "The shape is kept, in even pixels: \(size(3024, 1964))")
        try expect(size(1280, 721) == [1280, 721] && size(5120, 2880, false) == [5120, 2880], "Never larger, and untouched at original size")
        try expect(size(6000, 3) == [1920, 2], "A sliver still has a picture")

        let suite = "TeachLensSelfTest.Record.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suite) else { throw SelfTestError.failure("defaults") }
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = UserDefaultsSettingsStore(defaults: defaults)
        var settings = store.load()
        try expect(settings.recordCountdown && !settings.recordFullHD, "Count down, at original size, unless told otherwise")
        settings.recordCountdown = false
        settings.recordFullHD = true
        store.save(settings)
        try expect(store.load() == settings, "Both choices should be saved")
    }

    private static func testClassClock() throws {
        let start = Date(timeIntervalSince1970: 1_000_000)
        func minutes(_ seconds: Double) -> Int { ClassSession.minutes(from: start, to: start.addingTimeInterval(seconds)) }
        try expect(minutes(0) == 0 && minutes(58) == 0 && minutes(59.99) == 1 && minutes(60.2) == 1 && minutes(3000) == 50,
                   "Whole minutes, also when the clock ticks a hair early")
        try expect(minutes(-500) == 0, "A clock set back must not show negative time")
    }

    private static func testMicrophoneLevel() throws {
        func level(_ samples: [Float]) -> Double { samples.withUnsafeBufferPointer(SoundLevel.decibels) }
        try expect(level([]) == -160 && level([0, 0]) == -160 && abs(level([0.1, -1]) ) < 0.001 && abs(level([0.1]) + 20) < 0.001,
                   "Decibels follow the loudest sample")
        try expect(SoundLevel.bar(-160) == 0 && SoundLevel.bar(0) == 1 && SoundLevel.bar(6) == 1, "The bar stays within its track")
        try expect(SoundLevel.isSpeech(-20) && !SoundLevel.isSpeech(-45), "Room noise is not speech")

        let quiet = MicrophoneCheck()
        quiet.update(decibels: -50, elapsed: 2)
        try expect(quiet.result == nil && quiet.bar < 0.1, "Before it listens there is no verdict")
        quiet.update(decibels: -10, elapsed: 3)
        let loud = quiet.bar
        quiet.update(decibels: -160, elapsed: 9)
        try expect(quiet.result == .heard && quiet.bar < loud && quiet.bar > 0.5, "Once heard it stays heard, and the bar sinks slowly")
    }

    private static func testPenMemory() throws {
        let suite = "TeachLensSelfTest.Pen.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suite) else { throw SelfTestError.failure("defaults") }
        defer { defaults.removePersistentDomain(forName: suite) }
        try expect(PenMemory.load(defaults) == PenMemory(tool: .pen, color: .red), "The first pen is red")
        PenMemory(tool: .arrow, color: .pink).save(defaults)
        try expect(PenMemory.load(defaults) == PenMemory(tool: .arrow, color: .pink), "The last pen should come back")
        try expect(Set(PenPalette.colors) == Set(AnnotationColor.allCases), "The palette should offer every colour")
        try expect(PenPalette.widths.count == WhiteboardModel.widths.count, "Every width needs a name")
    }

    static func expect(_ condition: Bool, _ message: String) throws {
        if !condition { throw SelfTestError.failure("Teaching: " + message) }
    }

    /// Times and confidences as macOS returned them for spoken test sentences.
    private static func testBilingualMerge() throws {
        let known: Set<String> = ["upload", "share", "feedback", "the", "key", "point", "here", "is", "keep", "pointers",
                                  "feed", "back", "drive", "google", "tong", "and", "answer", "should", "be", "prom", "prompt"]
        let merge = BilingualMerge(isWord: { known.contains($0.lowercased()) },
                                   correction: { $0 == "empafize" ? "empathize" : nil })
        func words(_ list: [(String, Double, Double, Double)]) -> [SpokenWord] {
            list.map { SpokenWord(text: $0.0, start: $0.1, end: $0.2, confidence: $0.3) }
        }
        let upload = merge.text(
            chinese: words([("檔", 2.2, 2.3, 1), ("案", 2.3, 2.5, 0.4), ("oblot", 2.5, 3.3, 0.53), ("到", 3.3, 3.4, 0.95),
                            ("Google", 3.4, 4.0, 0.91), ("drive", 4.0, 4.4, 0.89), ("然", 4.4, 4.6, 0.96), ("後", 4.6, 4.7, 0.99)]),
            english: words([("tang", 2.2, 2.4, 0.27), ("and", 2.4, 2.6, 0.23), ("upload,", 2.6, 3.3, 0.37),
                            ("Google", 3.4, 3.9, 0.84), ("Drive,", 3.9, 4.4, 0.59), ("yang", 4.4, 4.6, 0.39)]))
        try expect(upload == "檔案 upload 到 Google Drive 然後", "The English model should spell the English words, got \(upload)")
        let sentence = merge.text(
            chinese: words([("the", 0, 0.2, 0.79), ("keep", 0.2, 0.5, 0.7), ("pointers", 0.5, 1.2, 0.69), ("feed", 1.2, 1.6, 0.8),
                            ("back", 1.6, 1.8, 0.8), ("學", 1.8, 2, 1), ("生", 2, 2.2, 1)]),
            english: words([("The", 0, 0.3, 0.82), ("key", 0.3, 0.4, 0.96), ("point", 0.4, 0.6, 0.94), ("here", 0.6, 0.8, 0.89),
                            ("is", 0.8, 1, 0.91), ("feedback.", 1, 1.6, 0.78), ("Shi", 1.6, 2, 0.18)]))
        try expect(sentence == "The key point here is feedback 學生", "A whole English sentence should win, got \(sentence)")
        let kept = merge.text(chinese: words([("empafize", 3.9, 4.9, 0.68), ("同", 4.9, 5.2, 1), ("理", 5.2, 5.3, 1)]),
                              english: words([("Tong", 1.9, 5.2, 0.46), ("Li", 5.2, 5.3, 0.16)]))
        try expect(kept == "empathize 同理", "Chinese syllables must not replace a word, got \(kept)")
        let answer = merge.text(
            chinese: words([("的", 0.5, 0.7, 1), ("ar", 0.7, 1.4, 0.68), ("是", 1.4, 1.6, 1), ("B", 1.6, 1.9, 0.53), ("因", 1.9, 2.1, 1)]),
            english: words([("answer", 0.9, 1.1, 0.76), ("should", 1.2, 1.6, 0.94), ("be", 1.7, 1.9, 0.93)]))
        try expect(answer == "的 answer 是 B 因", "是 is not \"should\" and B is not \"be\", got \(answer)")
        let prompt = merge.text(chinese: words([("把", 0.3, 0.5, 1), ("prom", 0.5, 1, 0.69), ("貼", 1, 1.2, 1)]),
                                english: words([("prompt,", 0.8, 1.1, 0.29)]))
        try expect(prompt == "把 prompt 貼", "The fuller spelling should win, got \(prompt)")
        // What the models really heard for 用 Claude 來寫, 存在 cloud 雲端 and Anthropic.
        let claude = merge.text(chinese: words([("用", 0.8, 1, 1), ("cloud", 1, 1.6, 0.65), ("來", 1.6, 1.8, 1)]),
                                english: words([("quad,", 1.4, 1.7, 0.34)]))
        try expect(claude == "用 Claude 來", "Claude is not a cloud, got \(claude)")
        let cloud = merge.text(chinese: words([("在", 0.6, 0.8, 1), ("cloud", 0.8, 1.6, 0.81), ("雲", 1.6, 1.8, 1)]),
                               english: words([("cloud,", 1.3, 1.6, 0.26)]))
        try expect(cloud == "在 cloud 雲", "A cloud should stay a cloud, got \(cloud)")
        let anthropic = merge.text(chinese: words([("OpenI", 0, 0.7, 0.77), ("和", 0.8, 1, 1), ("antroket", 1.1, 2, 0.53), ("都", 2, 2.2, 1)]),
                                   english: words([("Open", 0, 0.3, 0.89), ("AI,", 0.5, 0.8, 0.53), ("Anthropic,", 1.1, 2.9, 0.61)]))
        try expect(anthropic == "OpenAI 和 Anthropic 都", "Names in pieces should be joined, got \(anthropic)")
        // The same through a loudspeaker: 用 Claude 來寫, 用到 Claude Code, Google 的 Antigravity.
        let court = merge.text(chinese: words([("用", 1.1, 1.3, 1), ("court", 1.3, 2, 0.5), ("來", 2, 2.2, 1)]),
                               english: words([("kad,", 1.6, 1.9, 0.17), ("lai", 2, 2.2, 0.32)]))
        try expect(court == "用 Claude 來", "Both models misheard Claude, got \(court)")
        let realCourt = merge.text(chinese: words([("到", 1.3, 1.5, 1), ("court", 1.5, 2.2, 0.57), ("審", 2.2, 2.4, 1)]),
                                   english: words([("court,", 1.6, 2.1, 0.4)]))
        try expect(realCourt == "到 court 審", "A court should stay a court, got \(realCourt)")
        let code = merge.text(chinese: words([("到", 3.8, 4, 1), ("Cocode。", 4, 5.1, 0.54)]),
                              english: words([("kad", 4.4, 4.6, 0.06), ("code.", 4.6, 5, 0.71)]))
        try expect(code == "到 Claude Code。", "Claude Code in pieces, got \(code)")
        let google = merge.text(
            chinese: words([("Google", 0, 0.7, 0.95), ("antiegrabity", 0.8, 2, 0.7), ("是", 2, 2.2, 1), ("新", 2.2, 2.4, 1)]),
            english: words([("Google,", 0.1, 0.7, 0.56), ("the", 0.9, 1, 0.93), ("anti-", 1, 1.3, 0.62), ("gravity,", 1.4, 2, 0.62),
                            ("she", 2.1, 2.2, 0.41)]))
        try expect(google == "Google 的 Antigravity 是新", "的 is not \"the\", got \(google)")
        try expect(SpokenNames.joined(in: "用 cloud code 和 anti gravity，cloud 雲端") == "用 Claude Code 和 Antigravity，cloud 雲端",
                   "A finished sentence should show whole names")
        for (heard, name) in [("gemini", "Gemini"), ("codex", "Codex"), ("Grock", "Grok"), ("llm", "LLM")] {
            try expect(SpokenNames.name(heard) == name, "\(heard) should read \(name)")
        }
        try expect(SpokenNames.near("Antergravity") == "Antigravity" && SpokenNames.near("table") == nil, "Only near misses are names")
        try expect(SpokenNames.all.count <= 100, "macOS takes at most 100 hints")
        try expect(BilingualMerge.taiwanese("在裏麵復習賬號") == "在裡面複習帳號", "Characters should be the ones Taiwan uses")
        try expect(merge.text(chinese: words([("今", 0, 0.2, 1), ("天，", 0.2, 0.4, 1), ("好", 0.4, 0.6, 1)]), english: []) == "今天，好",
                   "Chinese stays as it is")
        try expect(BilingualMerge.taiwanese("即時的迴饋，會迴傳；迴圈和巡迴不變") == "即時的回饋，會回傳；迴圈和巡迴不變", "迴 should read 回 in Taiwan")
        try expect(EnglishSpelling.best(of: ["away", "array", "tray", "a ray"], for: "aray") == "array", "aray is array")
        try expect(EnglishSpelling.best(of: ["design-thinking", "design thinking"], for: "designthinking") == "design thinking",
                   "A missing space is put back")
        var builder = SpokenWordBuilder()
        builder.add("用 Goo", start: 0, end: 1, confidence: 1)
        builder.add("gle ", start: 1, end: 1.5, confidence: 0.5)
        builder.add("Meet上，", start: 1.5, end: 2, confidence: 1)
        try expect(builder.words.map(\.text) == ["用", "Google", "Meet", "上，"], "Pieces should become words, got \(builder.words.map(\.text))")
    }

    private static func testPauseDetector() throws {
        for noise in [0.0005, 0.004] {
            var pause = PauseDetector()
            for _ in 0..<30 { pause.add(level: noise, duration: 0.1) }
            for _ in 0..<40 { pause.add(level: noise + 0.05, duration: 0.1) }
            try expect(pause.quietFor < 0.1, "Speech is not a pause")
            for _ in 0..<8 { pause.add(level: noise, duration: 0.1) }
            try expect(pause.quietFor > 0.7, "Room noise of \(noise) should count as a pause")
        }
        var voice = VoiceWatch()
        for _ in 0..<300 { voice.add(level: 0.001, duration: 0.1) }
        try expect(!voice.isUnheard, "Silence needs no words")
        for _ in 0..<61 { voice.add(level: 0.05, duration: 0.1) }
        try expect(voice.isUnheard, "Speech without words should be noticed")
        voice.startedOver()
        for _ in 0..<61 { voice.add(level: 0.05, duration: 0.1) }
        try expect(!voice.isUnheard, "The second try should wait longer")
        voice.heardWords()
        try expect(!voice.isUnheard && voice.patience == 6, "Words end the wait")
        let levels = [0.1, 0.1, 0.001, 0.001, 0.1, 0.1]
        try expect(SentenceAudio.quietest(levels, within: 5) == 3, "The cut belongs in the quiet part")
        try expect(SentenceAudio.quietest([0.1], within: 5) == 1, "A very short sound stays whole")
    }

    /// The second pass replaces only the sentence it belongs to.
    private static func testCaptionRefinement() throws {
        let suite = "TeachLensSelfTest.refine.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suite) else { throw SelfTestError.failure("Teaching: no defaults") }
        defer { defaults.removePersistentDomain(forName: suite) }
        let captions = CaptionController(store: CaptionSettingsStore(defaults: defaults))
        captions.add(CaptionSegment(start: 0, end: 1, text: "檔案 oblot 到"))
        let session = captions.sessionCount
        captions.refine(0, session: session, from: "檔案 oblot 到", to: "檔案 upload 到")
        try expect(captions.transcript[0].text == "檔案 upload 到", "The better text should replace the first one")
        captions.refine(0, session: session, from: "something else", to: "別的句子在這裡")
        captions.refine(0, session: session, from: "檔案 upload 到", to: "檔")
        captions.refine(5, session: session, from: "", to: "x")
        try expect(captions.transcript[0].text == "檔案 upload 到", "A late or cut-off result must not change the transcript")
        captions.eraseTranscript()
        captions.add(CaptionSegment(start: 0, end: 1, text: "檔案 upload 到"))
        captions.refine(0, session: session, from: "檔案 upload 到", to: "舊的那一份逐字稿")
        try expect(captions.transcript[0].text == "檔案 upload 到", "A result for a cleared transcript is dropped")
        try expect(!CaptionSettings.canMix || CaptionSettings.languages[0].id == CaptionSettings.mixed, "The mixed mode is on offer")
        try expect(CaptionController.shortLanguage(CaptionSettings.mixed) == "中EN", "The chip names both languages")
    }

    private static func testSpotlightPathContainsPointer() throws {
        let center = CGPoint(x: 300, y: 200)
        let circle = SpotlightController.spotlightPath(center: center, radius: 100, shape: .circle)
        try expect(circle.contains(center), "The lit circle should contain the pointer")
        try expect(!circle.contains(CGPoint(x: 420, y: 200)), "Points beyond the radius stay dimmed")
        let bar = SpotlightController.spotlightPath(center: center, radius: 100, shape: .bar)
        try expect(bar.contains(CGPoint(x: 480, y: 200)), "The wide bar should reach further sideways")
        try expect(!bar.contains(CGPoint(x: 300, y: 280)), "The wide bar should be short vertically")
    }

    /// The dimming pieces must meet exactly: a gap shows as a bright line, an
    /// overlap as a dark one.
    private static func testSpotlightDimmingCoversScreen() throws {
        let cases: [(Double, SpotlightShape)] = [(60, .circle), (151.5, .circle), (500, .bar)]
        for (radius, shape) in cases {
            let hole = SpotlightController.spotlightPath(center: .zero, radius: radius, shape: shape).boundingBox
            let tile = SpotlightController.tileRect(around: hole)
            try expect(tile.contains(hole) && tile == tile.integral, "The tile should hold the hole on whole points")
            let pieces = SpotlightController.surroundRects(tile: tile) + [tile]
            for (i, a) in pieces.enumerated() {
                for b in pieces.dropFirst(i + 1) {
                    let shared = a.intersection(b)
                    try expect(shared.isNull || shared.width * shared.height == 0, "Dimming pieces should not overlap")
                }
            }
            let area = pieces.reduce(0) { $0 + $1.width * $1.height }
            try expect(area == 24_000 * 24_000, "Dimming pieces should leave no gap, got \(area)")
        }
    }

    private static func testSpotlightSettingsDecode() throws {
        let decoded = try JSONDecoder().decode(SpotlightSettings.self, from: Data(#"{"radius":220,"shape":"bar"}"#.utf8))
        try expect(decoded.radius == 220 && decoded.shape == .bar, "Known keys should decode")
        try expect(decoded.dimming == SpotlightSettings().dimming, "Missing keys should use defaults")
    }
}
#endif
