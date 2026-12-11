// The mouse's button program ("script") in flash: decode it into per-button actions and encode them back.
// Opcodes from MouseEditor.exe's macro compiler (0x442b6c, 0x442de2, 0x40b5c8); layout in PROTOCOL.md.
import CoreGraphics

enum FlashAction: Equatable {
    case button(UInt8)                            // mouse button mask: 01 left … 10 forward, 20/40/80 buttons 6–8
    case doubleClick, tripleClick
    case dpiCycle
    case key(usage: UInt8, mods: UInt8, label: String)  // HID keyboard usage; mods = HID modifier bits (bit 0 ⌃, 1 ⇧, 2 ⌥, 3 ⌘)
    case media(UInt16)                            // HID consumer usage
    case raw(UInt16, UInt16)                      // anything this app doesn't know; written back unchanged

    static func == (a: FlashAction, b: FlashAction) -> Bool {  // labels are display only
        switch (a, b) {
        case let (.key(u1, m1, _), .key(u2, m2, _)): u1 == u2 && m1 == m2
        case let (.button(x), .button(y)): x == y
        case let (.media(x), .media(y)): x == y
        case let (.raw(p1, r1), .raw(p2, r2)): p1 == p2 && r1 == r2
        case (.doubleClick, .doubleClick), (.tripleClick, .tripleClick), (.dpiCycle, .dpiCycle): true
        default: false
        }
    }
}

struct ButtonProgram: Equatable {
    static let words = 0x180  // FG_SCRIPT_WORDS
    // Physical buttons and their slot in the mode tables. Slot 0 (left) is left alone so a mistake can't lose the left click.
    static let slots: [(slot: Int, name: String)] = [
        (1, "Right button"), (2, "Middle button"), (4, "Back (side)"), (3, "Forward (side)"),
        (5, "DPI button"), (6, "Special button (next to left)"),
    ]
    static let buttons: [(mask: UInt8, name: String)] = [
        (0x01, "Left click"), (0x02, "Right click"), (0x04, "Middle click"), (0x08, "Back"), (0x10, "Forward"),
        (0x20, "Button 6"), (0x40, "Button 7"), (0x80, "Button 8"),
    ]
    static let media: [(usage: UInt16, name: String)] = [
        (0xCD, "Play / Pause"), (0xB5, "Next track"), (0xB6, "Previous track"),
        (0xE2, "Mute"), (0xE9, "Volume up"), (0xEA, "Volume down"),
    ]
    // Mode 0 is the one in use (verified on 0x9090 with a HID log). Edits go to all 5, so a mode switch changes nothing.
    static let modeTables = [0x50, 0x70, 0x90, 0xB0, 0xD0]
    static let macroStart = 0xF0
    static let dpiTable = 0x41  // 6 words, one per level: X and Y bytes, units of 90 CPI

    static let tripleMacro: [UInt16] = [0x2501, 0x2840, 0x2401, 0x2840, 0x2501, 0x2840, 0x2401, 0x2840,
                                        0x2501, 0x2840, 0x2401, 0x280A, 0x2BFD]  // as the Windows app wrote it
    static let doubleMacro: [UInt16] = [0x2501, 0x2840, 0x2401, 0x2840, 0x2501, 0x2840, 0x2401, 0x280A, 0x2BFD]

    var image: [UInt16]
    var actions: [Int: FlashAction]  // by slot
    var dpi: [Int]                   // nominal DPI per level

    init(image: [UInt16]) {
        precondition(image.count == Self.words)
        self.image = image
        actions = [:]
        for (s, _) in Self.slots {
            let at = Self.modeTables[0] + 2 * s
            actions[s] = Self.decode(image[at], image[at + 1], image)
        }
        dpi = (0..<6).map { (Int(image[Self.dpiTable + $0] & 0xFF) * 90 + 50) / 100 * 100 }  // 18 × 90 = 1620 → 1600
    }

    private static func macro(at addr: Int, _ img: [UInt16]) -> [UInt16]? {
        guard addr >= macroStart else { return nil }
        var out: [UInt16] = []
        for w in img[addr..<min(addr + 40, img.count)] {
            out.append(w)
            if w == 0x2BFD || w == 0x2BFF { return out }
        }
        return nil
    }

    static func decode(_ p: UInt16, _ r: UInt16, _ img: [UInt16]) -> FlashAction {
        if p >> 8 == 0x25, r == 0x2400 | p & 0xFF { return .button(UInt8(p & 0xFF)) }
        if p == 0x2BF6 { return .dpiCycle }
        if p >> 8 == 0x21, r == 0x2000 | p & 0xFF { return .key(usage: UInt8(p & 0xFF), mods: 0, label: KeyMap.label(UInt8(p & 0xFF), 0)) }
        if (0x3400...0x37FF).contains(p), r == p - 0x400 { return .media(p - 0x3400) }
        if p & 0xE000 == 0xE000, p != 0xFFFF, let m = macro(at: Int(p & 0x1FFF), img) {
            if m == tripleMacro { return .tripleClick }
            if m == doubleMacro { return .doubleClick }
            if let (u, mods) = parseKeyMacro(m) { return .key(usage: u, mods: mods, label: KeyMap.label(u, mods)) }
        }
        return .raw(p, r)
    }

    // Shortcut macro: press modifiers, press key, 16 ms, release key, release modifiers, end.
    static func keyMacro(_ usage: UInt8, _ mods: UInt8) -> [UInt16] {
        let m = (0..<8).filter { mods & (1 << $0) != 0 }.map { UInt16(0xE0 + $0) }
        return m.map { 0x2100 | $0 } + [0x2100 | UInt16(usage), 0x2840, 0x2000 | UInt16(usage)]
            + m.reversed().map { 0x2000 | $0 } + [0x280A, 0x2BFD]
    }

    private static func parseKeyMacro(_ m: [UInt16]) -> (UInt8, UInt8)? {
        guard let k = m.first(where: { $0 >> 8 == 0x21 && $0 & 0xFF < 0xE0 }) else { return nil }
        let mods = m.filter { $0 >> 8 == 0x21 && $0 & 0xFF >= 0xE0 }.reduce(UInt8(0)) { $0 | 1 << ($1 & 7) }
        let u = UInt8(k & 0xFF)
        return keyMacro(u, mods) == m ? (u, mods) : nil
    }

    // The image to write. Unchanged buttons keep their words; macros are laid out again only if a button changed.
    func encoded() throws -> [UInt16] {
        var img = image
        for (i, d) in dpi.enumerated() {
            let v = UInt16(max(1, min(40, Int((Double(d) / 90).rounded()))))
            img[Self.dpiTable + i] = v << 8 | v
        }
        let original = ButtonProgram(image: image)
        guard actions != original.actions else { return img }

        // Every macro reference must come from the mode tables we rewrite; otherwise clearing the macro area would break it.
        let ours = Set(Self.modeTables.flatMap { t in Self.slots.map { t + 2 * $0.slot } })
        for (i, w) in img[0..<Self.macroStart].enumerated() where w & 0xE000 == 0xE000 && w != 0xFFFF && !ours.contains(i) {
            throw FlashError("word \(String(format: "%02x", i)) (\(String(format: "%04x", w))) also uses a macro; not changing buttons")
        }
        for i in Self.macroStart..<Self.words { img[i] = 0xFFFF }
        var next = Self.macroStart
        var placed: [[UInt16]: UInt16] = [:]
        func place(_ m: [UInt16]) throws -> UInt16 {
            if let a = placed[m] { return a }
            guard next + m.count <= Self.words else { throw FlashError("macros don't fit in the button program") }
            img.replaceSubrange(next..<next + m.count, with: m)
            placed[m] = 0xE000 | UInt16(next)
            next += m.count
            return placed[m]!
        }
        for (s, _) in Self.slots {
            let pair: (UInt16, UInt16)
            switch actions[s]! {
            case .button(let b): pair = (0x2500 | UInt16(b), 0x2400 | UInt16(b))
            case .dpiCycle: pair = (0x2BF6, 0x2BFE)
            case .doubleClick: pair = (try place(Self.doubleMacro), 0x2BFE)
            case .tripleClick: pair = (try place(Self.tripleMacro), 0x2BFE)
            case let .key(u, 0, _): pair = (0x2100 | UInt16(u), 0x2000 | UInt16(u))  // a single key can be held
            case let .key(u, mods, _): pair = (try place(Self.keyMacro(u, mods)), 0x2BFE)
            case .media(let u): pair = (0x3400 + u, 0x3000 + u)
            case let .raw(p, r):
                let at = Self.modeTables[0] + 2 * s
                if p & 0xE000 == 0xE000, p != 0xFFFF, let m = Self.macro(at: Int(p & 0x1FFF), image) {
                    pair = (try place(m), r)
                } else {
                    pair = (image[at], image[at + 1])
                }
            }
            for t in Self.modeTables { img[t + 2 * s] = pair.0; img[t + 2 * s + 1] = pair.1 }
        }
        return img
    }
}

struct FlashError: Error, CustomStringConvertible {
    let description: String
    init(_ d: String) { description = d }
}

// macOS virtual key codes → HID keyboard usages. Both name key positions, so the keyboard layout applies on the Mac as usual.
enum KeyMap {
    static let hid: [UInt16: UInt8] = [
        0x00: 0x04, 0x0B: 0x05, 0x08: 0x06, 0x02: 0x07, 0x0E: 0x08, 0x03: 0x09, 0x05: 0x0A, 0x04: 0x0B, 0x22: 0x0C,
        0x26: 0x0D, 0x28: 0x0E, 0x25: 0x0F, 0x2E: 0x10, 0x2D: 0x11, 0x1F: 0x12, 0x23: 0x13, 0x0C: 0x14, 0x0F: 0x15,
        0x01: 0x16, 0x11: 0x17, 0x20: 0x18, 0x09: 0x19, 0x0D: 0x1A, 0x07: 0x1B, 0x10: 0x1C, 0x06: 0x1D,
        0x12: 0x1E, 0x13: 0x1F, 0x14: 0x20, 0x15: 0x21, 0x17: 0x22, 0x16: 0x23, 0x1A: 0x24, 0x1C: 0x25, 0x19: 0x26, 0x1D: 0x27,
        0x24: 0x28, 0x35: 0x29, 0x33: 0x2A, 0x30: 0x2B, 0x31: 0x2C, 0x1B: 0x2D, 0x18: 0x2E, 0x21: 0x2F, 0x1E: 0x30,
        0x2A: 0x31, 0x29: 0x33, 0x27: 0x34, 0x32: 0x35, 0x2B: 0x36, 0x2F: 0x37, 0x2C: 0x38, 0x39: 0x39, 0x0A: 0x64,
        0x7A: 0x3A, 0x78: 0x3B, 0x63: 0x3C, 0x76: 0x3D, 0x60: 0x3E, 0x61: 0x3F, 0x62: 0x40, 0x64: 0x41, 0x65: 0x42,
        0x6D: 0x43, 0x67: 0x44, 0x6F: 0x45, 0x69: 0x68, 0x6B: 0x69, 0x71: 0x6A, 0x6A: 0x6B, 0x40: 0x6C, 0x4F: 0x6D,
        0x50: 0x6E, 0x5A: 0x6F,
        0x72: 0x49, 0x73: 0x4A, 0x74: 0x4B, 0x75: 0x4C, 0x77: 0x4D, 0x79: 0x4E,
        0x7C: 0x4F, 0x7B: 0x50, 0x7D: 0x51, 0x7E: 0x52,
        0x47: 0x53, 0x4B: 0x54, 0x43: 0x55, 0x4E: 0x56, 0x45: 0x57, 0x4C: 0x58, 0x53: 0x59, 0x54: 0x5A, 0x55: 0x5B,
        0x56: 0x5C, 0x57: 0x5D, 0x58: 0x5E, 0x59: 0x5F, 0x5B: 0x60, 0x5C: 0x61, 0x52: 0x62, 0x41: 0x63, 0x51: 0x67,
        0x5D: 0x89, 0x5E: 0x87, 0x5F: 0x85, 0x66: 0x91, 0x68: 0x90,
    ]

    // HID modifier bits from recorded event flags.
    static func mods(_ flags: CGEventFlags) -> UInt8 {
        (flags.contains(.maskControl) ? 1 : 0) | (flags.contains(.maskShift) ? 2 : 0)
            | (flags.contains(.maskAlternate) ? 4 : 0) | (flags.contains(.maskCommand) ? 8 : 0)
    }

    // Label for a key read back from flash, where only the HID usage is known.
    static func label(_ usage: UInt8, _ mods: UInt8) -> String {
        let m = [(1, "⌃"), (4, "⌥"), (2, "⇧"), (8, "⌘")].filter { mods & UInt8($0.0) != 0 }.map(\.1).joined()
        let name: String
        switch usage {
        case 0x04...0x1D: name = String(UnicodeScalar(UInt8(0x41) + usage - 0x04))
        case 0x1E...0x26: name = String(usage - 0x1D)
        case 0x27: name = "0"
        case 0x3A...0x45: name = "F\(usage - 0x39)"
        case 0x68...0x6F: name = "F\(usage - 0x68 + 13)"
        default:
            name = [0x28: "Return", 0x29: "Esc", 0x2A: "Delete", 0x2B: "Tab", 0x2C: "Space", 0x4A: "Home", 0x4B: "Page Up",
                    0x4C: "Forward Delete", 0x4D: "End", 0x4E: "Page Down", 0x4F: "→", 0x50: "←", 0x51: "↓", 0x52: "↑"][usage]
                ?? String(format: "Key 0x%02X", usage)
        }
        return m + name
    }
}
