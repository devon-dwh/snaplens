import AppKit
import CoreGraphics
import Foundation
import Vision

/// Instant, fully offline OCR powered by Apple's native Vision framework.
enum VisionOCRService {
    enum OCRError: LocalizedError {
        case noTextDetected

        var errorDescription: String? {
            switch self {
            case .noTextDetected:
                return "截图中未识别到有效文字"
            }
        }
    }

    static func recognizeText(from cgImage: CGImage) async -> Result<String, Error> {
        let box = SendableCGImage(image: cgImage)
        return await Task.detached(priority: .userInitiated) {
            performOCR(on: box.image)
        }.value
    }

    private struct SendableCGImage: @unchecked Sendable {
        let image: CGImage
    }

    private static func performOCR(on cgImage: CGImage) -> Result<String, Error> {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages = ["zh-Hans", "zh-Hant", "en-US", "ja-JP"]
        request.usesLanguageCorrection = true

        let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
        do {
            try handler.perform([request])
            let observations = request.results ?? []
            let lines = observations.compactMap { $0.topCandidates(1).first?.string }
            let joined = lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            if joined.isEmpty {
                return .failure(OCRError.noTextDetected)
            }
            return .success(joined)
        } catch {
            return .failure(error)
        }
    }
}
