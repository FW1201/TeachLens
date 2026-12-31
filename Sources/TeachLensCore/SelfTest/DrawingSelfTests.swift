#if DEBUG
import AppKit
import Combine

/// The layered zoom picture and the whiteboard's page bitmap, checked by
/// drawing them and looking at pixels.
@MainActor
enum DrawingSelfTests {
    static func run() throws {
        try testScenePlacement()
        try testScenePixels()
        try testAnnotationLayersOnlyDrawChanges()
        try testAnnotationShapes()
        try testWhiteboardAddsStrokesInPlace()
        try testWhiteboardEraserMiss()
        try testCaptionLinesFitTheirFont()
    }

    private static func expect(_ condition: Bool, _ message: String) throws {
        if !condition { throw SelfTestError.failure("Drawing: " + message) }
    }

    private struct Pixels {
        let width: Int, height: Int
        var bytes: [UInt8]

        init?(width: Int, height: Int, draw: (CGContext) -> Void) {
            self.width = width
            self.height = height
            var buffer = [UInt8](repeating: 0, count: width * height * 4)
            let drawn = buffer.withUnsafeMutableBytes { raw -> Bool in
                guard let context = CGContext(data: raw.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                              bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
                draw(context)
                return true
            }
            guard drawn else { return nil }
            bytes = buffer
        }

        /// The dominant colour at a point with a top-left origin.
        func colour(_ x: Int, _ y: Int) -> String {
            let i = (y * width + x) * 4
            let (r, g, b) = (Int(bytes[i]), Int(bytes[i + 1]), Int(bytes[i + 2]))
            if r > 150, g < 110, b < 110 { return "red" }
            if g > 110, r < 110, b < 130 { return "green" }
            if b > 150, r < 110 { return "blue" }
            if r > 200, g > 200, b > 200 { return "white" }
            return "(\(r),\(g),\(b))"
        }
    }

    private static func testScenePlacement() throws {
        let size = CGSize(width: 200, height: 100)
        let whole = CGRect(origin: .zero, size: size)
        try expect(ZoomSceneView.place(whole, source: whole, in: size) == whole, "At 1x the image fills the view")
        // Zoomed 2x on the top-right quarter: that quarter fills the view.
        let source = CGRect(x: 100, y: 0, width: 100, height: 50)
        try expect(ZoomSceneView.place(source, source: source, in: size) == whole, "The source should fill the view")
        try expect(ZoomSceneView.place(CGRect(x: 100, y: 0, width: 50, height: 25), source: source, in: size)
                   == CGRect(x: 0, y: 50, width: 100, height: 50), "Content at the top should land at the top")
    }

    /// Red above, blue below; the whole picture must keep that orientation.
    private static func testScenePixels() throws {
        let size = CGSize(width: 200, height: 100)
        guard let context = CGContext(data: nil, width: 200, height: 100, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw SelfTestError.failure("Drawing: no bitmap context")
        }
        context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 50, width: 200, height: 50))
        context.setFillColor(CGColor(red: 0, green: 0, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 200, height: 50))
        guard let image = context.makeImage() else { throw SelfTestError.failure("Drawing: no test image") }

        let view = ZoomSceneView(frame: CGRect(origin: .zero, size: size), smoothImage: false)
        view.setImage(image)
        // A green line across the top part, 20 points from the top.
        let line = Annotation(tool: .line, points: [CGPoint(x: 0, y: 20), CGPoint(x: 200, y: 20)],
                              style: AnnotationStyle(color: .green, rootWidth: 6, alpha: 1))
        func render(_ scene: ZoomSceneView.Scene) throws -> Pixels {
            view.update(scene)
            guard let pixels = Pixels(width: 200, height: 100, draw: { view.layer?.render(in: $0) }) else {
                throw SelfTestError.failure("Drawing: could not render the layers")
            }
            return pixels
        }
        var pixels = try render(ZoomSceneView.Scene(source: CGRect(origin: .zero, size: size), annotations: [line]))
        try expect(pixels.colour(100, 5) == "red" && pixels.colour(100, 90) == "blue", "The image should be upright")
        try expect(pixels.colour(100, 20) == "green", "The line belongs 20 points from the top, got \(pixels.colour(100, 20))")
        try expect(pixels.colour(100, 80) == "blue", "The line should not be mirrored")

        // 2x on the middle: content y 25…75 fills the view, the line is above it.
        pixels = try render(ZoomSceneView.Scene(source: CGRect(x: 50, y: 25, width: 100, height: 50), annotations: [line]))
        try expect(pixels.colour(100, 10) == "red" && pixels.colour(100, 90) == "blue" && pixels.colour(100, 48) == "red",
                   "Zooming should keep the middle in the middle")
        // 2x on the top: the line moves to 40 points from the top, twice as thick.
        pixels = try render(ZoomSceneView.Scene(source: CGRect(x: 0, y: 0, width: 100, height: 50), annotations: [line]))
        try expect(pixels.colour(50, 40) == "green" && pixels.colour(50, 36) == "green" && pixels.colour(50, 20) == "red",
                   "Annotations should zoom with the picture")

        var scene = ZoomSceneView.Scene(source: CGRect(origin: .zero, size: size), annotations: [])
        scene.pen = (center: CGPoint(x: 30, y: 10), width: 12, color: NSColor.white)
        pixels = try render(scene)
        try expect(pixels.colour(30, 10) == "white" && pixels.colour(30, 40) == "red", "The pen dot should sit at the pointer")
        try expect(pixels.colour(100, 20) == "red", "Removed annotations should be gone")
        scene.blank = NSColor.white
        scene.pen = nil
        pixels = try render(scene)
        try expect(pixels.colour(100, 90) == "white", "The sketch pad should cover the screen")
    }

    private static func testAnnotationLayersOnlyDrawChanges() throws {
        let layers = AnnotationLayers()
        let controller = AnnotationController()
        let size = CGSize(width: 1000, height: 600)
        func show(_ source: CGRect, zooming: Bool = false) {
            layers.update(controller.visibleAnnotations, source: source, destination: size, contentsScale: 2, zooming: zooming)
        }
        let whole = CGRect(origin: .zero, size: size)
        for i in 0..<20 {
            controller.begin(at: CGPoint(x: 10, y: i * 20))
            controller.end(at: CGPoint(x: 500, y: i * 20))
        }
        show(whole)
        try expect(layers.drawCount == 20, "Each stroke is drawn once, got \(layers.drawCount)")
        controller.begin(at: CGPoint(x: 0, y: 0))
        for i in 1...10 {
            controller.update(at: CGPoint(x: i * 10, y: i * 7))
            show(whole)
        }
        try expect(layers.drawCount == 30, "Drawing should only redraw the stroke in progress, got \(layers.drawCount)")
        let zoomed = CGRect(x: 100, y: 100, width: 500, height: 300)
        show(zoomed)
        let settled = layers.drawCount
        try expect(settled == 51, "A new zoom level redraws everything once, got \(settled)")
        for i in 0..<50 { show(zoomed.offsetBy(dx: CGFloat(i), dy: 0)) }
        try expect(layers.drawCount == settled, "Panning should draw nothing")
        show(CGRect(x: 0, y: 0, width: 400, height: 240), zooming: true)
        try expect(layers.drawCount == settled, "A zoom animation only scales")
        controller.clear()
        show(zoomed)
        try expect(layers.root.sublayers?.allSatisfy { ($0.sublayers ?? []).isEmpty } == true, "Clearing should remove every layer")
    }

    private static func testAnnotationShapes() throws {
        let style = AnnotationStyle(color: .red, rootWidth: 5, alpha: 1)
        let dot = AnnotationController.shapes(for: Annotation(tool: .pen, points: [CGPoint(x: 5, y: 5), CGPoint(x: 5, y: 5)], style: style))
        try expect(dot.count == 1 && dot[0].lineWidth == nil && abs(dot[0].path.boundingBox.width - 5) < 0.01, "A click leaves a dot as wide as the pen")
        let arrow = AnnotationController.shapes(for: Annotation(tool: .arrow, points: [.zero, CGPoint(x: 100, y: 0)], style: style))
        try expect(arrow.count == 2 && abs(arrow[1].path.boundingBox.minX) < 0.01, "An arrow has a shaft and a head at the start point")
        var highlight = style
        highlight.alpha = AnnotationStyle.highlightAlpha
        let box = AnnotationController.shapes(for: Annotation(tool: .rectangle, points: [CGPoint(x: 9, y: 9), .zero], style: highlight))
        try expect(box.count == 1 && box[0].lineWidth == nil, "A highlighted box is filled")
    }

    private static func testWhiteboardAddsStrokesInPlace() throws {
        func stroke(_ y: Double, _ color: Int, highlighter: Bool = false) -> WhiteboardStroke {
            WhiteboardStroke(points: [CGPoint(x: 100, y: y), CGPoint(x: 700, y: y + 60), CGPoint(x: 1500, y: y)],
                             color: WhiteboardColor.palette[color], width: 12, isHighlighter: highlighter)
        }
        let size = CGSize(width: 800, height: 500)
        func bytes(_ image: CGImage?) -> [UInt8]? {
            guard let image else { return nil }
            return Pixels(width: 800, height: 500) { $0.draw(image, in: CGRect(origin: .zero, size: size)) }?.bytes
        }
        var page = WhiteboardPage(background: .grid)
        let canvas = WhiteboardCanvasView(frame: .zero)
        _ = canvas.pageImage(page, pixelSize: size)
        for (y, color, highlighter) in [(200.0, 1, false), (210.0, 2, true), (600.0, 3, false)] {
            page.strokes.append(stroke(y, color, highlighter: highlighter))
            _ = canvas.pageImage(page, pixelSize: size)
        }
        try expect(canvas.fullPageDraws == 1, "Adding strokes should not start the page over, got \(canvas.fullPageDraws)")
        let added = bytes(canvas.pageImage(page, pixelSize: size))
        let whole = bytes(WhiteboardCanvasView(frame: .zero).pageImage(page, pixelSize: size))
        try expect(added != nil && added == whole, "Adding strokes should look the same as drawing the whole page")
        page.strokes.removeFirst()
        let erased = bytes(canvas.pageImage(page, pixelSize: size))
        try expect(canvas.fullPageDraws == 2 && erased == bytes(WhiteboardCanvasView(frame: .zero).pageImage(page, pixelSize: size)),
                   "Erasing should redraw the page")
    }

    private static func testCaptionLinesFitTheirFont() throws {
        let text = "今天我們要學習 how to record a lesson with TeachLens，並且加上字幕，讓所有學生都看得到最新的一句話。"
        for size in [16.0, 30, 72] {
            let measure = CaptionTextMeasure(fontSize: size)
            for screen in [800.0, 1280, 3840] {
                let width = CaptionOverlayView.textWidth(screenWidth: screen)
                let lines = CaptionLines(maximumWidth: width, width: measure.width).lines(text)
                try expect(lines.joined().filter { $0 != " " } == text.filter { $0 != " " }, "Captions should keep every word")
                // 2% of the real width is kept free for kerning.
                try expect(lines.allSatisfy { CaptionTextMeasure(fontSize: size).width($0) <= width / 0.98 },
                           "Caption lines should fit at \(size) pt on a \(screen) pt screen")
            }
        }
    }

    private static func testWhiteboardEraserMiss() throws {
        var document = WhiteboardDocument()
        document.currentPage.strokes = [WhiteboardStroke(points: [CGPoint(x: 100, y: 100), CGPoint(x: 300, y: 100)],
                                                         color: WhiteboardColor.palette[0], width: 4, isHighlighter: false)]
        let model = WhiteboardModel(document: document)
        var changes = 0
        let watch = model.objectWillChange.sink { changes += 1 }
        defer { watch.cancel() }
        try expect(!model.erase(at: CGPoint(x: 200, y: 300), radius: 14) && changes == 0, "Missing every stroke should publish nothing")
        try expect(model.erase(at: CGPoint(x: 200, y: 105), radius: 14) && changes == 1 && model.document.currentPage.strokes.isEmpty,
                   "Touching a stroke should remove it")
    }
}
#endif
