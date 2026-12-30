import AppKit
import RemoteCore

/// What the keys of the Mac do while no text is being typed.
enum Command: Equatable {
    case key(Key)
    case type, paste, touchpad, help
}

enum Keyboard {
    static func command(code: UInt16, characters: String, modifiers: NSEvent.ModifierFlags) -> Command? {
        let modifiers = modifiers.intersection([.command, .control, .option])
        if modifiers == .command {
            switch characters.lowercased() {
            case "v": return .paste
            case "p": return .key(.power)
            default: return nil
            }
        }
        guard modifiers.isEmpty else { return nil }
        switch code {
        case 123: return .key(.left)
        case 124: return .key(.right)
        case 125: return .key(.down)
        case 126: return .key(.up)
        case 36, 76: return .key(.ok)
        case 51, 53: return .key(.back)
        case 49: return .key(.playPause)
        default: break
        }
        switch characters.lowercased() {
        case "h": return .key(.home)
        case "o": return .key(.menu)
        case "s": return .key(.settings)
        case "m": return .key(.mute)
        case "+", "=": return .key(.volumeUp)
        case "-": return .key(.volumeDown)
        case "j": return .key(.rewind)
        case "l": return .key(.forward)
        case "t": return .type
        case "p": return .touchpad
        case "?": return .help
        default: return nil
        }
    }
}
