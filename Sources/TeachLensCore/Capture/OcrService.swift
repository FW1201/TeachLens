import CoreGraphics
import Foundation
import Vision

/// Reads the text and QR codes in a captured region with the Vision framework.
enum OcrService {
    static let joinLinesKey = "ocrJoinLines"

    /// Whether recognised lines are put back into paragraphs.
    static var joinsLines: Bool {
        get { UserDefaults.standard.bool(forKey: joinLinesKey) }
        set { UserDefaults.standard.set(newValue, forKey: joinLinesKey) }
    }

    /// The text in `image`, top to bottom, followed by what its QR codes say.
    /// Empty when there is nothing to read. Runs off the main thread.
    static func recognize(_ image: CGImage) async -> String {
        let joinsLines = Self.joinsLines
        // Vision reads Chinese well only when it is named, Traditional first;
        // English is recognised along with it.
        let languages = L10n.isChinese ? ["zh-Hant", "zh-Hans", "en-US"] : []
        return await withCheckedContinuation { (continuation: CheckedContinuation<String, Never>) in
            DispatchQueue.global(qos: .userInitiated).async {
                let codes = VNDetectBarcodesRequest()
                // One failing must not lose what the other found.
                let lines = readLines(image, languages: languages)
                try? VNImageRequestHandler(cgImage: image, options: [:]).perform([codes])

                var recognized = lines.map(\.text).joined(separator: "\n")
                if joinsLines { recognized = RecognizedText.joined(recognized) }
                let payloads = (codes.results ?? []).compactMap(\.payloadStringValue)
                continuation.resume(returning: ([recognized] + payloads).filter { !$0.isEmpty }.joined(separator: "\n"))
            }
        }
    }

    private struct Line {
        var text: String
        let box: CGRect
    }

    /// The sizes a picture with Chinese text is read at again: across, down.
    private static let otherSizes: [(CGFloat, CGFloat)] = [(1.5, 1.5), (0.75, 0.75), (0.5, 0.5), (2, 2), (0.8, 1)]
    /// Larger copies than this take too much memory and time.
    private static let maximumPixels: CGFloat = 16_000_000

    /// Vision often leaves a Chinese character out, most of all 「的」, and is
    /// still sure of the line. Which ones it misses changes with the size of
    /// the picture, so Chinese text is read at several sizes, and a line only
    /// ever gains the characters it lacks.
    private static func readLines(_ image: CGImage, languages: [String]) -> [Line] {
        // Vision can fail for a moment while the Mac is busy; try once more.
        guard var lines = readOnce(image, languages: languages) ?? readOnce(image, languages: languages) else { return [] }
        guard lines.contains(where: { RecognizedText.hasChinese($0.text) }) else { return lines }
        for (across, down) in otherSizes {
            let size = CGSize(width: CGFloat(image.width) * across, height: CGFloat(image.height) * down)
            guard size.width * size.height <= maximumPixels, let copy = resized(image, to: size),
                  let others = readOnce(copy, languages: languages) else { continue }
            for index in lines.indices {
                let box = lines[index].box
                for other in others where abs(other.box.midY - box.midY) < box.height / 2
                    && other.box.minX < box.maxX && other.box.maxX > box.minX {
                    lines[index].text = RecognizedText.completed(lines[index].text, from: other.text)
                }
            }
        }
        return lines
    }

    /// Nil when Vision fails; empty when there is no text.
    private static func readOnce(_ image: CGImage, languages: [String]) -> [Line]? {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        if languages.isEmpty {
            request.automaticallyDetectsLanguage = true
        } else {
            request.recognitionLanguages = languages
        }
        guard (try? VNImageRequestHandler(cgImage: image, options: [:]).perform([request])) != nil else { return nil }
        return (request.results ?? []).compactMap { result in
            result.topCandidates(1).first.map { Line(text: $0.string, box: result.boundingBox) }
        }
    }

    private static func resized(_ image: CGImage, to size: CGSize) -> CGImage? {
        guard size.width >= 1, size.height >= 1,
              let context = CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8,
                                      bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: Int(size.width), height: Int(size.height)))
        return context.makeImage()
    }
}
