import AppKit
import Foundation
import EmiraCore

public enum GuideTypeface {

    /// Monospaced by choice: a row of names reads as a row rather than as a sentence. Floored at a
    /// point, the smallest the text system makes.
    public static func font(size: Double) -> NSFont {
        NSFont.monospacedSystemFont(ofSize: CGFloat(max(size, 1)), weight: .medium)
    }

    public static let face = GuideFace(width: { Measured.shared.width(of: $0, at: $1) },
                                       lineHeight: { Measured.shared.lineHeight(at: $0) })

    final class Measured: @unchecked Sendable {
        static let shared = Measured()

        private struct Key: Hashable {
            let text: String
            let size: Double
        }

        private let lock = NSLock()
        private var widths: [Key: Double] = [:]
        private var lines: [Double: Double] = [:]

        /// Rounded up to a half point: a cell a fraction short of its word hands it to the truncator.
        func width(of text: String, at size: Double) -> Double {
            guard !text.isEmpty else { return 0 }
            let key = Key(text: text, size: size)
            if let known = lock.withLock({ widths[key] }) { return known }
            let font = GuideTypeface.font(size: size)
            let measured = Double((text as NSString).size(withAttributes: [.font: font]).width)
            let rounded = (measured * 2).rounded(.up) / 2
            lock.withLock { widths[key] = rounded }
            return rounded
        }

        func lineHeight(at size: Double) -> Double {
            if let known = lock.withLock({ lines[size] }) { return known }
            let font = GuideTypeface.font(size: size)
            let measured = Double(font.ascender - font.descender)
            lock.withLock { lines[size] = measured }
            return measured
        }
    }
}
