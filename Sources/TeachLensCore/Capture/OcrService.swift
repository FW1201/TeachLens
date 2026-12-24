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
                let text = VNRecognizeTextRequest()
                text.recognitionLevel = .accurate
                text.usesLanguageCorrection = true
                if languages.isEmpty {
                    text.automaticallyDetectsLanguage = true
                } else {
                    text.recognitionLanguages = languages
                }
                let codes = VNDetectBarcodesRequest()
                let handler = VNImageRequestHandler(cgImage: image, options: [:])
                // One failing must not lose what the other found.
                try? handler.perform([text])
                try? handler.perform([codes])

                var recognized = (text.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
                if joinsLines { recognized = RecognizedText.joined(recognized) }
                let payloads = (codes.results ?? []).compactMap(\.payloadStringValue)
                continuation.resume(returning: ([recognized] + payloads).filter { !$0.isEmpty }.joined(separator: "\n"))
            }
        }
    }
}
