import SwiftUI

extension HotKeyPreset {
    var keyEquivalent: KeyEquivalent {
        switch self {
        case .commandShiftC:
            return KeyEquivalent("c")
        case .commandOptionV, .controlOptionV:
            return KeyEquivalent("v")
        }
    }

    var eventModifiers: EventModifiers {
        switch self {
        case .commandShiftC:
            return [.command, .shift]
        case .commandOptionV:
            return [.command, .option]
        case .controlOptionV:
            return [.control, .option]
        }
    }
}
