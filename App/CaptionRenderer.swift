import CoreVideo
import UIKit

private func isWide(_ ch: Character) -> Bool {
    guard let v = ch.unicodeScalars.first?.value else { return false }
    return (0x1100...0x11FF).contains(v) || (0x2E80...0xA4CF).contains(v) || (0xAC00...0xD7AF).contains(v)
        || (0xF900...0xFAFF).contains(v) || (0xFE30...0xFE4F).contains(v) || (0xFF00...0xFFEF).contains(v)
        || (0x20000...0x3FFFF).contains(v)
}

private func width(_ s: String) -> Int {
    s.reduce(0) { $0 + (isWide($1) ? 2 : 1) }
}

/// Wraps caption text and keeps only the last `maxLines` lines.
/// `maxCharsPerLine` is in width units: a CJK/full-width character counts as 2.
func wrapCaption(_ text: String, maxLines: Int, maxCharsPerLine: Int) -> [String] {
    guard maxLines > 0, maxCharsPerLine >= 2 else { return [] }

    // Tokens: each wide character alone, runs of other non-space characters together.
    var tokens: [(text: String, wide: Bool, spaceBefore: Bool)] = []
    var current = ""
    var pendingSpace = false
    var currentSpace = false
    func flush() {
        if !current.isEmpty {
            tokens.append((current, false, currentSpace))
            current = ""
        }
    }
    for ch in text {
        if ch.isWhitespace || ch.isNewline {
            flush()
            pendingSpace = true
        } else if isWide(ch) {
            flush()
            tokens.append((String(ch), true, false))
            pendingSpace = false
        } else {
            if current.isEmpty { currentSpace = pendingSpace; pendingSpace = false }
            current.append(ch)
        }
    }
    flush()

    var lines: [String] = []
    var line = ""
    for token in tokens {
        var piece = token.text
        // A single token wider than a line is hard-split.
        while width(piece) > maxCharsPerLine {
            if !line.isEmpty { lines.append(line); line = "" }
            var head = ""
            while let c = piece.first, width(head) + (isWide(c) ? 2 : 1) <= maxCharsPerLine {
                head.append(c)
                piece.removeFirst()
            }
            lines.append(head)
        }
        if piece.isEmpty { continue }
        let sep = (!line.isEmpty && token.spaceBefore) ? " " : ""
        if width(line) + width(sep) + width(piece) <= maxCharsPerLine {
            line += sep + piece
        } else {
            lines.append(line)
            line = piece
        }
    }
    if !line.isEmpty { lines.append(line) }
    return Array(lines.suffix(maxLines))
}

struct CaptionRenderer {
    static let size = CGSize(width: 640, height: 360)

    func render(original: String, translated: String) -> CVPixelBuffer? {
        let w = Int(Self.size.width), h = Int(Self.size.height)
        var pb: CVPixelBuffer?
        let attrs: [CFString: Any] = [
            kCVPixelBufferCGBitmapContextCompatibilityKey: true,
            kCVPixelBufferCGImageCompatibilityKey: true,
            kCVPixelBufferIOSurfacePropertiesKey: [:] as [String: Any],
        ]
        CVPixelBufferCreate(nil, w, h, kCVPixelFormatType_32BGRA, attrs as CFDictionary, &pb)
        guard let buffer = pb else { return nil }
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let ctx = CGContext(
            data: CVPixelBufferGetBaseAddress(buffer), width: w, height: h, bitsPerComponent: 8,
            bytesPerRow: CVPixelBufferGetBytesPerRow(buffer), space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        ) else { return nil }
        ctx.translateBy(x: 0, y: CGFloat(h))
        ctx.scaleBy(x: 1, y: -1)
        UIGraphicsPushContext(ctx)
        defer { UIGraphicsPopContext() }

        UIColor.black.setFill()
        UIRectFill(CGRect(origin: .zero, size: Self.size))

        let origFont = UIFont.systemFont(ofSize: 24)
        let transFont = UIFont.boldSystemFont(ofSize: 38)
        let origLines = wrapCaption(original, maxLines: 2, maxCharsPerLine: 46)
        let transLines = wrapCaption(translated, maxLines: 4, maxCharsPerLine: 28)
        var y: CGFloat = 16
        for l in origLines {
            (l as NSString).draw(at: CGPoint(x: 20, y: y), withAttributes: [.font: origFont, .foregroundColor: UIColor.lightGray])
            y += 32
        }
        y += 12
        for l in transLines {
            (l as NSString).draw(at: CGPoint(x: 20, y: y), withAttributes: [.font: transFont, .foregroundColor: UIColor.white])
            y += 48
        }
        return buffer
    }
}
