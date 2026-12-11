import SwiftUI

enum NotchMotion {
    static let conversion = Animation.easeOut(duration: 0.22)
    static let reduced = Animation.easeOut(duration: 0.12)

    static func conversion(reduceMotion: Bool) -> Animation {
        reduceMotion ? reduced : conversion
    }

    /// Scroll animation for answer follow; nil (instant) under Reduce Motion.
    static func scroll(reduceMotion: Bool) -> Animation? {
        reduceMotion ? nil : .easeOut(duration: 0.18)
    }
}

struct NotchRadii: Equatable {
    var top: CGFloat
    var bottom: CGFloat

    static let compact = NotchRadii(top: 6, bottom: 14)
    static let expanded = NotchRadii(top: 12, bottom: 18)
}
