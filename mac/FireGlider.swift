// FireGlider: Mac settings app for the Sharkoon FireGlider, on top of the fg driver (fg.h).
import SwiftUI

@main
struct FireGliderApp: App {
    var body: some Scene {
        WindowGroup("FireGlider") { ContentView() }
            .windowResizability(.contentSize)
    }
}

enum ButtonAction: String, CaseIterable, Identifiable {
    case passThrough, back, forward, middleClick, missionControl, shortcut, none
    var id: Self { self }
    var title: String {
        switch self {
        case .passThrough: "Default"
        case .back: "Back (⌘[)"
        case .forward: "Forward (⌘])"
        case .middleClick: "Middle click"
        case .missionControl: "Mission Control"
        case .shortcut: "Keyboard shortcut…"
        case .none: "Do nothing"
        }
    }
}

// A recorded key press: virtual key code, modifier flags (including fn/keypad, which arrow keys need) and a display label.
struct Shortcut: Codable {
    var code: UInt16
    var flags: UInt64
    var label: String

    static let keptFlags: CGEventFlags = [.maskShift, .maskControl, .maskAlternate, .maskCommand, .maskSecondaryFn, .maskNumericPad]
    private static let names: [UInt16: String] = [
        0x24: "Return", 0x4C: "Enter", 0x30: "Tab", 0x31: "Space", 0x33: "Delete", 0x75: "Forward Delete", 0x35: "Esc",
        0x73: "Home", 0x77: "End", 0x74: "Page Up", 0x79: "Page Down", 0x72: "Help",
        0x7B: "←", 0x7C: "→", 0x7D: "↓", 0x7E: "↑",
        0x7A: "F1", 0x78: "F2", 0x63: "F3", 0x76: "F4", 0x60: "F5", 0x61: "F6", 0x62: "F7", 0x64: "F8", 0x65: "F9",
        0x6D: "F10", 0x67: "F11", 0x6F: "F12", 0x69: "F13", 0x6B: "F14", 0x71: "F15", 0x6A: "F16", 0x40: "F17",
        0x4F: "F18", 0x50: "F19", 0x5A: "F20",
    ]

    init(_ e: CGEvent) {
        code = UInt16(e.getIntegerValueField(.keyboardEventKeycode))
        let f = e.flags.intersection(Shortcut.keptFlags)
        flags = f.rawValue
        let mods = [(CGEventFlags.maskControl, "⌃"), (.maskAlternate, "⌥"), (.maskShift, "⇧"), (.maskCommand, "⌘")]
            .filter { f.contains($0.0) }.map(\.1).joined()
        let key = Shortcut.names[code] ?? NSEvent(cgEvent: e)?.charactersIgnoringModifiers?.uppercased() ?? ""
        label = mods + (key.isEmpty ? "Key \(code)" : key)
    }
}

enum RecordTarget: Equatable { case mac(Int), flash(Int) }  // a macOS button number, or a slot in the mouse's program

// Remaps extra mouse buttons with a session event tap; nothing is written to the mouse.
// shortcut: applies to every mouse (an event tap can't tell devices apart), filter via IOHIDManager if a second mouse matters.
@MainActor
final class Remapper: ObservableObject {
    static let shared = Remapper()
    @Published var trusted = AXIsProcessTrusted()
    @Published var tapError = ""
    @Published var lastButton: Int?
    @Published var buttons: [Int]  // CGEvent button numbers: 3 and 4 are usually back and forward
    @Published var actions: [Int: ButtonAction] {
        didSet {
            let saved = Dictionary(uniqueKeysWithValues: actions.map { (String($0.key), $0.value.rawValue) })
            UserDefaults.standard.set(saved, forKey: "buttonActions")
        }
    }
    @Published var shortcuts: [Int: Shortcut] {
        didSet {
            let saved = Dictionary(uniqueKeysWithValues: shortcuts.map { (String($0.key), $0.value) })
            UserDefaults.standard.set(try? JSONEncoder().encode(saved), forKey: "buttonShortcuts")
        }
    }
    @Published var recording: RecordTarget?  // what the next key press sets
    var onFlashKey: ((Int, Shortcut) -> Void)?
    private var tap: CFMachPort?

    init() {
        let saved = UserDefaults.standard.dictionary(forKey: "buttonActions") as? [String: String] ?? [:]
        let restored = Dictionary(uniqueKeysWithValues: saved.compactMap { k, v in
            Int(k).flatMap { b in ButtonAction(rawValue: v).map { (b, $0) } }
        })
        actions = restored
        let data = UserDefaults.standard.data(forKey: "buttonShortcuts") ?? Data()
        let keys = (try? JSONDecoder().decode([String: Shortcut].self, from: data)) ?? [:]
        shortcuts = Dictionary(uniqueKeysWithValues: keys.compactMap { k, v in Int(k).map { ($0, v) } })
        buttons = Set([2, 3, 4, 5]).union(restored.keys).sorted()
        start()
    }

    func requestAccess() {
        AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue(): true] as CFDictionary)
        // The grant happens in System Settings while the app keeps running, so poll for it.
        Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { timer in
            MainActor.assumeIsolated {
                guard AXIsProcessTrusted() else { return }
                timer.invalidate()
                self.start()
            }
        }
    }

    private func start() {
        guard tap == nil, AXIsProcessTrusted() else { return }
        // Key presses are watched too, so recording sees shortcuts the system would otherwise take (⌘Tab, ⌘Q).
        let mask = CGEventMask(1 << CGEventType.otherMouseDown.rawValue | 1 << CGEventType.otherMouseUp.rawValue
                               | 1 << CGEventType.keyDown.rawValue)
        guard let t = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                                        eventsOfInterest: mask, callback: tapCallback, userInfo: nil) else {
            tapError = "Could not install the event tap."
            return
        }
        CFRunLoopAddSource(CFRunLoopGetMain(), CFMachPortCreateRunLoopSource(nil, t, 0), .commonModes)
        tap = t
        trusted = true
    }

    fileprivate func handle(_ type: CGEventType, _ event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return Unmanaged.passUnretained(event)
        }
        if type == .keyDown {
            guard let target = recording else { return Unmanaged.passUnretained(event) }
            switch target {
            case .mac(let b): shortcuts[b] = Shortcut(event)
            case .flash(let slot): onFlashKey?(slot, Shortcut(event))
            }
            recording = nil
            return nil
        }
        let button = Int(event.getIntegerValueField(.mouseEventButtonNumber))
        let down = type == .otherMouseDown
        if down {
            lastButton = button
            if !buttons.contains(button) { buttons = (buttons + [button]).sorted() }
        }
        switch actions[button] ?? .passThrough {
        case .passThrough:
            return Unmanaged.passUnretained(event)
        case .middleClick:
            event.setIntegerValueField(.mouseEventButtonNumber, value: 2)
            return Unmanaged.passUnretained(event)
        case .none:
            return nil
        case .back:
            if down { key(0x21, .maskCommand) }  // ⌘[
            return nil
        case .forward:
            if down { key(0x1E, .maskCommand) }  // ⌘]
            return nil
        case .missionControl:
            // Synthetic ⌃↑ doesn't trigger the system hotkey; opening the app works regardless of shortcut settings.
            if down { NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Mission Control.app")) }
            return nil
        case .shortcut:
            // Key down and up follow the button, so holding the button holds the keys.
            if let s = shortcuts[button] { post(s.code, CGEventFlags(rawValue: s.flags), down) }
            return nil
        }
    }

    private func key(_ code: CGKeyCode, _ flags: CGEventFlags) {
        for isDown in [true, false] { post(code, flags, isDown) }
    }

    private func post(_ code: CGKeyCode, _ flags: CGEventFlags, _ down: Bool) {
        let e = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: down)
        e?.flags = flags
        e?.post(tap: .cghidEventTap)
    }
}

// The tap's run-loop source is on the main run loop, so the callback runs on the main thread.
private let tapCallback: CGEventTapCallBack = { _, type, event, _ in
    MainActor.assumeIsolated { Remapper.shared.handle(type, event) }
}

@MainActor
final class Mouse: ObservableObject {
    @Published var device: fg_device?
    @Published var status: fg_status?
    @Published var typeOverride: Int32 = 0  // 0 = use the type the product ID implies
    @Published var message = ""
    @Published var busy = false
    @Published var program: ButtonProgram?  // as last read from the mouse
    @Published var draft: ButtonProgram?    // what the Mouse Memory tab edits
    @Published var flashMessage = ""
    private var base: Int32 = 0
    // One USB job at a time: a status read during a flash write upsets the mouse, and each job opens its own handle.
    private static let usb = DispatchQueue(label: "fireglider.usb")

    var type: Int32 { typeOverride != 0 ? typeOverride : (device?.type ?? 0) }
    var supportsFlash: Bool { type == 3 || type == 4 }
    static let factory: [UInt16]? = Bundle.main.url(forResource: "script-1d00-original", withExtension: "bin")
        .flatMap { try? Data(contentsOf: $0) }.map { d in d.withUnsafeBytes { Array($0.bindMemory(to: UInt16.self)) } }
    nonisolated static let backups = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("FireGlider")

    func refresh() {
        let override = typeOverride
        run {
            var devs = [fg_device](repeating: fg_device(), count: 1)
            guard fg_list(&devs, 1) > 0 else { return (nil, nil, String(cString: fg_last_error())) }
            let dev = devs[0]
            let t = override != 0 ? override : dev.type
            guard t != 0 else { return (dev, nil, String(format: "Product ID %04x is not a known model. Pick a protocol type to try.", dev.pid)) }
            var s = fg_status()
            guard fg_read_status(t, &s) == 1 else { return (dev, nil, String(cString: fg_last_error())) }
            return (dev, s, "")
        }
    }

    func setRate(_ hz: Int32) {
        let t = type, dev = device
        run {
            guard fg_set_rate(t, hz) == 1 else { return (dev, nil, String(cString: fg_last_error())) }
            var s = fg_status()
            guard fg_read_status(t, &s) == 1 else { return (dev, nil, String(cString: fg_last_error())) }
            return (dev, s, s.rate_hz == hz ? "Report rate set to \(hz) Hz." : "Sent, but the mouse reports \(s.rate_hz) Hz.")
        }
    }

    func setDPILevel(_ level: Int32) {
        let t = type, dev = device
        run {
            guard fg_set_dpi_level(t, level) == 1 else { return (dev, nil, String(cString: fg_last_error())) }
            var s = fg_status()
            guard fg_read_status(t, &s) == 1 else { return (dev, nil, String(cString: fg_last_error())) }
            return (dev, s, s.dpi_level == level ? "DPI level \(level + 1) selected." : "Sent, but the mouse reports level \(s.dpi_level + 1).")
        }
    }

    // USB calls block (1 s timeout each), so they run off the main thread.
    private func run(_ work: @escaping @Sendable () -> (fg_device?, fg_status?, String)) {
        busy = true
        Self.usb.async {
            let (d, s, m) = work()
            DispatchQueue.main.async {
                self.device = d
                self.status = s
                self.message = m
                self.busy = false
            }
        }
    }

    nonisolated private static func readProgram() -> (Int32, [UInt16]?, String) {
        var base: Int32 = 0
        var img = [UInt16](repeating: 0, count: ButtonProgram.words)
        guard fg_script_base(&base) == 1, fg_read_words(base, Int32(ButtonProgram.words), &img) == 1 else {
            return (0, nil, String(cString: fg_last_error()))
        }
        return (base, img, "")
    }

    // Reads the button program; drops unsaved edits.
    func loadProgram() {
        guard supportsFlash else { return }
        busy = true
        Self.usb.async {
            let r = Self.readProgram()
            DispatchQueue.main.async { self.programLoaded(r) }
        }
    }

    // A failed read keeps what was loaded, so one timeout doesn't empty the editor.
    private func programLoaded(_ r: (Int32, [UInt16]?, String), done: String = "") {
        busy = false
        guard let img = r.1 else { flashMessage = done.isEmpty ? r.2 : done + " Reading it back failed: \(r.2)"; return }
        base = r.0
        program = ButtonProgram(image: img)
        draft = program
        flashMessage = done
    }

    var pendingWrite: Result<Int, FlashError> {
        guard let program, let draft else { return .success(0) }
        if let slot = draft.actions.first(where: { if case .key(0, _, _) = $0.value { true } else { false } })?.key {
            let name = ButtonProgram.slots.first { $0.slot == slot }!.name
            return .failure(FlashError("Record a key for \(name) first."))
        }
        do { return .success(zip(try draft.encoded(), program.image).filter { $0 != $1 }.count) }
        catch { return .failure(error as? FlashError ?? FlashError("\(error)")) }
    }

    // Saves the current program, writes the draft, and reads it back.
    func writeProgram() {
        guard let program, let img = try? draft?.encoded() else { return }
        let base = base, current = program.image
        busy = true
        Self.usb.async {
            let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "")
            let file = Self.backups.appendingPathComponent(String(format: "script-%04x-%@.bin", base, stamp))
            do {
                try FileManager.default.createDirectory(at: Self.backups, withIntermediateDirectories: true)
                try current.withUnsafeBytes { try Data($0).write(to: file) }
            } catch {
                DispatchQueue.main.async { self.busy = false; self.flashMessage = "Not written: could not save a backup (\(error.localizedDescription))." }
                return
            }
            let ok = fg_write_script(base, img) == 1
            let err = String(cString: fg_last_error())
            let r = Self.readProgram()
            let msg = !ok ? "Write failed: \(err). Backup: \(file.path)"
                : r.1 != img ? "Read-back does not match what was written. Backup: \(file.path)"
                : "Written and verified. The new buttons work right away."
            DispatchQueue.main.async {
                self.programLoaded(r, done: msg)
                self.refresh()
            }
        }
    }
}

// MARK: - Views

struct ContentView: View {
    @StateObject private var mouse = Mouse()
    @ObservedObject private var remapper = Remapper.shared
    @AppStorage("tab") private var tab = "mac"
    @State private var confirmWrite = false
    private let rates: [Int32] = [125, 250, 500, 1000]

    var body: some View {
        VStack(spacing: 0) {
            header
            TabView(selection: $tab) {
                macTab.tabItem { Label("Buttons on this Mac", systemImage: "desktopcomputer") }.tag("mac")
                sensorTab.tabItem { Label("DPI & Report Rate", systemImage: "scope") }.tag("sensor")
                memoryTab.tabItem { Label("Mouse Memory", systemImage: "memorychip") }.tag("memory")
            }
            .padding([.horizontal, .bottom])
        }
        .frame(width: 780, height: 830)  // Mouse Memory fits without scrolling; smallest screen here is 950 pt
        .onAppear {
            mouse.refresh()
            remapper.onFlashKey = { slot, s in
                guard let usage = KeyMap.hid[s.code] else { mouse.flashMessage = "The mouse can't send \(s.label)."; return }
                mouse.draft?.actions[slot] = .key(usage: usage, mods: KeyMap.mods(CGEventFlags(rawValue: s.flags)), label: s.label)
            }
        }
        .onChange(of: mouse.device?.pid) { mouse.loadProgram() }
        .onChange(of: tab) { remapper.recording = nil }
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 14) {
            Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 52, height: 52)
            VStack(alignment: .leading, spacing: 2) {
                Text("Sharkoon FireGlider").font(.title2.weight(.semibold))
                if let d = mouse.device {
                    Label(String(format: "Connected · 09da:%04x · protocol %@", d.pid, d.type == 0 ? "unknown" : "type \(d.type)"),
                          systemImage: "circle.fill")
                        .labelStyle(StatusLabel(color: .green))
                } else {
                    Label("Not connected", systemImage: "circle.fill").labelStyle(StatusLabel(color: .secondary))
                }
            }
            Spacer()
            if let d = mouse.device, d.type == 0 || mouse.typeOverride != 0 {
                Picker("Try as type", selection: $mouse.typeOverride) {
                    Text("Choose…").tag(Int32(0))
                    ForEach([Int32(3), 4, 5], id: \.self) { Text("Type \($0)").tag($0) }
                }
                .frame(width: 180)
                .onChange(of: mouse.typeOverride) { mouse.refresh() }
            }
            Button { mouse.refresh(); mouse.loadProgram() } label: { Label("Reload", systemImage: "arrow.clockwise") }
                .disabled(mouse.busy)
        }
        .padding()
    }

    // MARK: Buttons on this Mac

    private var macTab: some View {
        Form {
            Section {
                Banner(icon: "desktopcomputer", title: "Handled by this app on this Mac",
                       text: "Works while FireGlider is running. Nothing is written to the mouse. Press a mouse button to highlight its row.")
            }
            Section("Button actions") {
                if remapper.trusted {
                    ForEach(remapper.buttons, id: \.self) { b in
                        ButtonRowView(title: macTitle(b), subtitle: sentBy(b), highlighted: remapper.lastButton == b) {
                            Picker("Action", selection: Binding(get: { remapper.actions[b] ?? .passThrough },
                                                                set: { remapper.actions[b] = $0 })) {
                                ForEach(ButtonAction.allCases) { Text($0.title).tag($0) }
                            }
                            .labelsHidden()
                            .fixedSize()
                            .frame(width: 210, alignment: .leading)
                        } extra: {
                            if remapper.actions[b] == .shortcut {
                                KeyField(text: remapper.shortcuts[b]?.label, recording: remapper.recording == .mac(b)) {
                                    remapper.recording = remapper.recording == .mac(b) ? nil : .mac(b)
                                }
                            }
                        }
                    }
                } else {
                    HStack {
                        Text("Remapping buttons needs Accessibility access.")
                        Spacer()
                        Button("Grant Access…") { remapper.requestAccess() }
                    }
                }
                if !remapper.tapError.isEmpty { Text(remapper.tapError).foregroundStyle(.red) }
            }
        }
        .formStyle(.grouped)
    }

    private func macTitle(_ b: Int) -> String {
        switch b {
        case 2: "Middle button (button 3)"
        case 3: "Back (button 4)"
        case 4: "Forward (button 5)"
        default: "Button \(b + 1)"
        }
    }

    // Which physical buttons the mouse's program makes send this macOS button.
    private func sentBy(_ b: Int) -> String {
        guard let p = mouse.program, b < 8 else { return "" }
        let names = ButtonProgram.slots.filter { p.actions[$0.slot] == .button(UInt8(1 << b)) }.map(\.name)
        return names.isEmpty ? "Not sent by any button right now" : "Pressed with: " + names.joined(separator: ", ")
    }

    // MARK: DPI & report rate

    private var sensorTab: some View {
        Form {
            Section {
                Banner(icon: "scope", title: "Saved in the mouse right away",
                       text: "These switch immediately and the mouse keeps them. The DPI value of each level is set under Mouse Memory.")
            }
            if let s = mouse.status {
                if s.dpi_level >= 0 {
                    Section("DPI level") {
                        Picker("DPI level", selection: Binding(get: { s.dpi_level }, set: { if $0 != s.dpi_level { mouse.setDPILevel($0) } })) {
                            ForEach(Int32(0)...5, id: \.self) { i in
                                Text(mouse.program.map { "\($0.dpi[Int(i)])" } ?? "\(i + 1)").tag(i)
                            }
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        .disabled(mouse.busy)
                    }
                }
                Section("Report rate") {
                    Picker("Report rate", selection: Binding(get: { s.rate_hz }, set: { if $0 != s.rate_hz { mouse.setRate($0) } })) {
                        ForEach(rates, id: \.self) { Text("\($0) Hz").tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .disabled(mouse.busy)
                }
                Section {
                    DisclosureGroup("Diagnostics") {
                        Text(rawHex(s)).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                    }
                }
            }
            if !mouse.message.isEmpty {
                Text(mouse.message).foregroundStyle(mouse.status == nil ? .red : .secondary)
            }
        }
        .formStyle(.grouped)
    }

    private func rawHex(_ s: fg_status) -> String {
        let bytes = withUnsafeBytes(of: s.raw) { Array($0) }
        if mouse.type == 5 { return "reg 0x3d: " + bytes[0..<2].map { String(format: "%02x", $0) }.joined(separator: " ") }
        return ["block 1", "block 2", "block 7"].enumerated().map { i, name in
            name + ": " + bytes[(8 * i)..<(8 * i + 8)].map { String(format: "%02x", $0) }.joined(separator: " ")
        }.joined(separator: "\n")
    }

    // MARK: Mouse memory

    @ViewBuilder private var memoryTab: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    Banner(icon: "memorychip", title: "Programmed into the mouse",
                           text: "Works without this app and on any computer. Nothing changes until you click Write to Mouse.")
                }
                if !mouse.supportsFlash {
                    Text("Not available for this model.").foregroundStyle(.secondary)
                } else if let draft = mouse.draft, let program = mouse.program {
                    Section("Buttons") {
                        ButtonRowView(title: "Left button", subtitle: "Always left click, so you can't lock yourself out", highlighted: false) {
                            Text("Left click").foregroundStyle(.secondary).padding(.leading, 17).frame(width: 210, alignment: .leading)  // menu label inset
                        } extra: { EmptyView() }
                        ForEach(ButtonProgram.slots, id: \.slot) { slot, name in
                            let changed = draft.actions[slot] != program.actions[slot]
                            ButtonRowView(title: name, subtitle: changed ? "Changed, not written yet" : "", highlighted: false) {
                                flashPicker(slot, draft.actions[slot]!)
                            } extra: {
                                if case let .key(usage, _, label) = draft.actions[slot]! {
                                    KeyField(text: usage == 0 ? nil : label, recording: remapper.recording == .flash(slot),
                                             disabled: !remapper.trusted) {
                                        remapper.recording = remapper.recording == .flash(slot) ? nil : .flash(slot)
                                    }
                                }
                            }
                        }
                        if !remapper.trusted {
                            Text("Recording a key needs Accessibility access (see Buttons on this Mac).").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    Section("DPI value of each level") {
                        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 16), count: 3), spacing: 10) {
                            ForEach(0..<6, id: \.self) { i in
                                Picker("Level \(i + 1)", selection: Binding(get: { draft.dpi[i] }, set: { mouse.draft?.dpi[i] = $0 })) {
                                    ForEach(Array(stride(from: 100, through: 3600, by: 100)), id: \.self) { Text("\($0)").tag($0) }
                                }
                            }
                        }
                    }
                } else {
                    Text(mouse.busy ? "Reading the mouse…" : "No button program read.").foregroundStyle(.secondary)
                }
                if !mouse.flashMessage.isEmpty {
                    Text(mouse.flashMessage).foregroundStyle(mouse.flashMessage.hasPrefix("Written") ? Color.secondary : .red)
                        .textSelection(.enabled)
                }
            }
            .formStyle(.grouped)
            .scrollBounceBehavior(.basedOnSize)  // no scroll bar while everything fits
            if mouse.draft != nil { memoryBar }
        }
    }

    private var memoryBar: some View {
        let pending = mouse.pendingWrite
        let count = (try? pending.get()) ?? 0
        return HStack {
            Button("Load Factory Program") {
                mouse.draft = Mouse.factory.map(ButtonProgram.init)
            }
            .disabled(Mouse.factory == nil || mouse.busy)
            .help("Puts the program the mouse came with into the editor. Click Write to Mouse to apply it.")
            Button("Discard Changes") { mouse.draft = mouse.program }
                .disabled(mouse.draft == mouse.program || mouse.busy)
            Spacer()
            switch pending {
            case .failure(let e): Text(e.description).foregroundStyle(.orange)
            case .success(0): Text("No changes").foregroundStyle(.secondary)
            case .success(let n): Text("\(n) word\(n == 1 ? "" : "s") to write").foregroundStyle(.secondary)
            }
            Button("Write to Mouse…") { confirmWrite = true }
                .buttonStyle(.borderedProminent)
                .disabled(count == 0 || mouse.busy)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
        .alert("Write the button program to the mouse?", isPresented: $confirmWrite) {
            Button("Write") { mouse.writeProgram() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This reprograms the mouse's button memory (\(count) words change). The current program is saved first to \(Mouse.backups.path).")
        }
    }

    private enum Kind: Hashable { case button(UInt8), double, triple, dpi, key, media(UInt16), raw }

    private func flashPicker(_ slot: Int, _ action: FlashAction) -> some View {
        let kind: Kind = switch action {
        case .button(let b): .button(b)
        case .doubleClick: .double
        case .tripleClick: .triple
        case .dpiCycle: .dpi
        case .key: .key
        case .media(let u): .media(u)
        case .raw: .raw
        }
        return Picker("Action", selection: Binding(get: { kind }, set: { k in
            let original = mouse.program?.actions[slot]
            mouse.draft?.actions[slot] = switch k {
            case .button(let b): .button(b)
            case .double: .doubleClick
            case .triple: .tripleClick
            case .dpi: .dpiCycle
            case .key: if case .key = original { original! } else { .key(usage: 0, mods: 0, label: "") }
            case .media(let u): .media(u)
            case .raw: original!
            }
            if k == .key, case .key(0, _, _) = mouse.draft!.actions[slot]!, remapper.trusted { remapper.recording = .flash(slot) }
        })) {
            Section("Mouse button") { ForEach(ButtonProgram.buttons, id: \.mask) { Text($0.name).tag(Kind.button($0.mask)) } }
            Section("Clicks") {
                Text("Double click").tag(Kind.double)
                Text("Triple click").tag(Kind.triple)
            }
            Section("Keyboard") { Text("Key or shortcut…").tag(Kind.key) }
            Section("Media") { ForEach(ButtonProgram.media, id: \.usage) { Text($0.name).tag(Kind.media($0.usage)) } }
            Section("Mouse") { Text("Cycle DPI level").tag(Kind.dpi) }
            if case let .raw(p, r) = mouse.program?.actions[slot] {
                Text(String(format: "Unknown (%04x/%04x)", p, r)).tag(Kind.raw)
            }
        }
        .labelsHidden()
        .fixedSize()
        .frame(width: 210, alignment: .leading)
    }
}

// MARK: - Building blocks

struct StatusLabel: LabelStyle {
    let color: Color
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 5) {
            configuration.icon.font(.system(size: 7)).foregroundStyle(color)
            configuration.title.foregroundStyle(.secondary)
        }
    }
}

struct Banner: View {
    let icon: String, title: String, text: String
    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: icon).font(.title2).foregroundStyle(.tint).frame(width: 28)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.headline)
                Text(text).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, 4)
    }
}

// One button per row: name and note on the left, the action picker, then the action's details (a shortcut) beside it.
struct ButtonRowView<Control: View, Extra: View>: View {
    let title: String, subtitle: String, highlighted: Bool
    @ViewBuilder let control: Control
    @ViewBuilder let extra: Extra
    var body: some View {
        HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).fontWeight(.medium)
                if !subtitle.isEmpty { Text(subtitle).font(.caption).foregroundStyle(.secondary) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            control
            HStack { extra }.frame(width: 190, alignment: .leading)
        }
        .padding(.vertical, 3)
        .padding(.horizontal, 6)
        .background(RoundedRectangle(cornerRadius: 6).fill(highlighted ? Color.accentColor.opacity(0.15) : .clear))
    }
}

struct KeyField: View {
    let text: String?
    let recording: Bool
    var disabled = false
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: recording ? "record.circle" : "keyboard").foregroundStyle(recording ? .red : .secondary)
                Text(recording ? "Type the shortcut…" : text ?? "Click to record")
                    .foregroundStyle(text == nil && !recording ? .secondary : .primary)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .frame(width: 180)
            .background(RoundedRectangle(cornerRadius: 6).fill(recording ? Color.accentColor.opacity(0.15) : Color.secondary.opacity(0.12)))
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(recording ? Color.accentColor : .clear, lineWidth: 1.5))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .help(recording ? "Press the keys now, or click again to cancel" : "Click, then press the key or combination")
    }
}
