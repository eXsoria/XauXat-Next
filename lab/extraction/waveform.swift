import SwiftUI
import AppKit

@MainActor
func pixels(_ levels: [CGFloat]) -> [UInt8] {
    let view = VoiceRecordingWaveform(levels: levels)
        .frame(width: 50, height: 26)
        .environment(\.colorScheme, .light)
    let renderer = ImageRenderer(content: view)
    renderer.scale = 1
    guard let image = renderer.cgImage else {
        fatalError("Missing waveform")
    }
    precondition(image.width == 50 && image.height == 26)
    // Normalize row padding and color space before comparing the frames.
    var bytes = [UInt8](repeating: 0, count: 50 * 26 * 4)
    bytes.withUnsafeMutableBytes { (buffer: UnsafeMutableRawBufferPointer) in
        let context = CGContext(data: buffer.baseAddress, width: 50, height: 26,
            bitsPerComponent: 8, bytesPerRow: 200, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.draw(image, in: CGRect(x: 0, y: 0, width: 50, height: 26))
    }
    return bytes
}

MainActor.assumeIsolated {
    let silent = pixels([])
    let full = pixels(Array(repeating: 1, count: 10))
    precondition(silent != full)
    precondition(pixels(Array(repeating: -1, count: 10)) == silent)
    precondition(pixels([0] + Array(repeating: 2, count: 10)) == full)
}
