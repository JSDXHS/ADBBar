import AppKit
import CoreImage
import Foundation

public enum ClipboardQRScanResult: Equatable, Sendable {
    case qrText(String)
    case plainTextURL(String)
    case noQRCodeFound
    case noImageInClipboard
}

public enum QRCodeScannerService {
    private static let supportedImageExtensions: Set<String> = [
        "png", "jpg", "jpeg", "webp", "heic", "tiff", "tif", "bmp"
    ]

    public static func decodeQRCode(from imageData: Data) -> String? {
        guard let ciImage = CIImage(data: imageData) else { return nil }
        return detectFirstQRMessage(in: ciImage)
    }

    public static func decodeQRCode(from image: NSImage) -> String? {
        var proposedRect = CGRect(origin: .zero, size: image.size)
        if let cgImage = image.cgImage(forProposedRect: &proposedRect, context: nil, hints: nil) {
            return detectFirstQRMessage(in: CIImage(cgImage: cgImage))
        }
        if let tiffData = image.tiffRepresentation {
            return decodeQRCode(from: tiffData)
        }
        return nil
    }

    @MainActor
    public static func scanClipboard() -> ClipboardQRScanResult {
        let pasteboard = NSPasteboard.general
        var sawImage = false

        if let pngData = pasteboard.data(forType: .png) {
            sawImage = true
            if let text = decodeQRCode(from: pngData) {
                return .qrText(text)
            }
        }

        if let tiffData = pasteboard.data(forType: .tiff) {
            sawImage = true
            if let text = decodeQRCode(from: tiffData) {
                return .qrText(text)
            }
        }

        if let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
           urls.count == 1,
           let fileURL = urls.first,
           supportedImageExtensions.contains(fileURL.pathExtension.lowercased()),
           let data = try? Data(contentsOf: fileURL) {
            sawImage = true
            if let text = decodeQRCode(from: data) {
                return .qrText(text)
            }
        }

        if !sawImage,
           let images = pasteboard.readObjects(forClasses: [NSImage.self], options: nil) as? [NSImage],
           let image = images.first {
            sawImage = true
            if let text = decodeQRCode(from: image) {
                return .qrText(text)
            }
        }

        if sawImage {
            return .noQRCodeFound
        }

        if let rawText = pasteboard.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines),
           rawText.contains("://") {
            return .plainTextURL(rawText)
        }

        return .noImageInClipboard
    }

    private static func detectFirstQRMessage(in ciImage: CIImage) -> String? {
        guard let detector = CIDetector(
            ofType: CIDetectorTypeQRCode,
            context: nil,
            options: [CIDetectorAccuracy: CIDetectorAccuracyHigh]
        ) else {
            return nil
        }

        let features = detector.features(in: ciImage)
        for feature in features {
            if let qr = feature as? CIQRCodeFeature,
               let message = qr.messageString?.trimmingCharacters(in: .whitespacesAndNewlines),
               !message.isEmpty {
                return message
            }
        }
        return nil
    }
}
