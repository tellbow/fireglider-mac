// Self-check for FlashProgram.swift against the saved factory image. Run by build.sh.
import Foundation

@main
enum FlashTest {
    static func main() throws {
        let data = try Data(contentsOf: URL(fileURLWithPath: "backup/script-1d00-original.bin"))
        let original = data.withUnsafeBytes { Array($0.bindMemory(to: UInt16.self)) }
        let p = ButtonProgram(image: original)

        assert(p.actions[1] == .button(0x02) && p.actions[3] == .button(0x10) && p.actions[4] == .button(0x08))
        assert(p.actions[5] == .dpiCycle && p.actions[6] == .raw(0x2302, 0x2202), "factory mode 0")
        assert(p.dpi == [600, 800, 1200, 1600, 2000, 3600], "\(p.dpi)")
        let same = try p.encoded()
        assert(same == original, "unchanged program must encode byte for byte")

        // Any button change lays the macros out again and writes all 5 mode tables.
        var relaid = p
        relaid.actions[6] = .tripleClick
        let img = try relaid.encoded()
        assert(Array(img[0xF0..<0xFD]) == ButtonProgram.tripleMacro)
        assert(ButtonProgram.modeTables.allSatisfy { img[$0 + 12] == 0xE0F0 && img[$0 + 2] == 0x2502 })

        // ⌘C on the special button, Volume up on the DPI button, F13 (holdable) on Back.
        var s = p
        s.actions[6] = .key(usage: 0x06, mods: 8, label: "⌘C")
        s.actions[5] = .media(0xE9)
        s.actions[3] = .key(usage: 0x68, mods: 0, label: "F13")
        s.dpi[0] = 400
        let e = try s.encoded()
        assert(Array(e[0x5C...0x5D]) == [0xE0F0, 0x2BFE] && Array(e[0x7C...0x7D]) == [0xE0F0, 0x2BFE])
        assert(Array(e[0xF0..<0xF7]) == [0x21E3, 0x2106, 0x2840, 0x2006, 0x20E3, 0x280A, 0x2BFD])
        assert(Array(e[0x7A...0x7B]) == [0x34E9, 0x30E9] && Array(e[0x76...0x77]) == [0x2168, 0x2068])
        assert(e[0x41] == 0x0404)
        let back = ButtonProgram(image: e)
        assert(back.actions == s.actions && back.dpi == s.dpi, "decode(encode(x)) == x")
        print("flash self-check passed")
    }
}
