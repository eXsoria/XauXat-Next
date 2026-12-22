// XauXat 2.0. QR constraints and layout adapted from XauXat 141caa446,
// apps/ios/Shared/Views/NewChat/QRCode.swift (© 2022 SimpleX Chat).
// 2026-12-22 · Independent image processing for the Next invitation UI.
import Foundation

/// Decoding a symbol never grants permission to contact its destination.
/// The caller verifies the signed envelope, invitation and server directory.
enum XauInviteQR {
    enum Failure: Error, Equatable {
        case noCode, multipleCodes, invalid, camera
    }

    static func single(_ strings: [String]) throws -> String {
        let codes = Set(strings.filter { !$0.isEmpty })
        guard let value = codes.first else { throw Failure.noCode }
        guard codes.count == 1 else { throw Failure.multipleCodes }
        // Keep all signed bytes intact. Accept outer paste whitespace only.
        let text = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.utf8.count <= 16_384, text.utf8.allSatisfy({ (33...126).contains($0) }),
              text.hasPrefix("https://") || text.hasPrefix("simplex:/") || text.hasPrefix("xauxat:") else {
            throw Failure.invalid
        }
        return text
    }
}

#if canImport(CoreImage)
import CoreImage
import ImageIO

extension XauInviteQR {
    static func render(_ link: String) -> CGImage? {
        // Byte mode, QR version 40-L. Never truncate or cover data with a logo.
        guard (1...2953).contains(link.utf8.count),
              let symbol = CIFilter(name: "CIQRCodeGenerator", parameters: [
                "inputMessage": Data(link.utf8), "inputCorrectionLevel": "L"
              ])?.outputImage else { return nil }
        let modules = symbol.extent.width + 8
        let scale = floor(1280 / modules)
        let bounds = CGRect(x: 0, y: 0, width: modules * scale, height: modules * scale)
        let framed = symbol
            .samplingNearest()
            .transformed(by: CGAffineTransform(translationX: 4 - symbol.extent.minX, y: 4 - symbol.extent.minY))
            .transformed(by: CGAffineTransform(scaleX: scale, y: scale))
            .composited(over: CIImage(color: .white))
        return CIContext().createCGImage(framed, from: bounds)
    }

    static func readImage(at file: URL) throws -> String {
        // PHPicker gives the app access to this one temporary file only.
        guard let source = CGImageSourceCreateWithURL(file as CFURL, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 4096
              ] as CFDictionary) else { throw Failure.noCode }
        return try read(image)
    }

    static func read(_ image: CGImage) throws -> String {
        guard let detector = CIDetector(ofType: CIDetectorTypeQRCode, context: nil,
                                        options: [CIDetectorAccuracy: CIDetectorAccuracyHigh]) else {
            throw Failure.noCode
        }
        let symbols = detector.features(in: CIImage(cgImage: image)).compactMap {
            ($0 as? CIQRCodeFeature)?.messageString
        }
        return try single(symbols)
    }
}
#endif
