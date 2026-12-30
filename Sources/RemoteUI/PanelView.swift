import RemoteCore
import SwiftUI

/// SwiftUI's `@State`. Since macOS 27 that name is a macro which only the full Xcode can expand; this is the type behind it.
typealias Local = State

/// The colours of Salon.
enum Palette {
    static let night = Color(red: 0x10 / 255, green: 0x12 / 255, blue: 0x18 / 255)
    static let key = Color(red: 0x24 / 255, green: 0x28 / 255, blue: 0x33 / 255)
    static let amber = Color(red: 1, green: 0xB3 / 255, blue: 0x47 / 255)
    static let light = Color(red: 0xF0 / 255, green: 0xF2 / 255, blue: 0xF7 / 255)
    static let quiet = Color(red: 0xA0 / 255, green: 0xA8 / 255, blue: 0xB8 / 255)
}

struct PanelView: View {
    @Bindable var model: Model

    var body: some View {
        VStack(spacing: 14) {
            Header(model: model)
            switch model.screen {
            case .remote: RemoteScreen(model: model)
            case .pairing: PairingScreen(model: model)
            case .shortcuts: ShortcutsScreen(model: model)
            case .help: HelpScreen(model: model)
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 2) // in line with the close button
        .padding(.bottom, 16)
        .frame(width: 300)
        .fixedSize(horizontal: false, vertical: true)
        .background(Palette.night)
        .foregroundStyle(Palette.light)
        .tint(Palette.amber)
    }
}

/// In the title bar: which TV, and whether it answers.
private struct Header: View {
    @Bindable var model: Model

    private var state: (Color, LocalizedStringKey) {
        switch model.session.status {
        case .connected: model.session.isOn ? (.green, "Connected") : (Palette.quiet, "The TV is asleep")
        case .connecting: (.yellow, "Connecting…")
        case .failed: (.red, "Not connected")
        case .off: (Palette.quiet, "No TV")
        }
    }

    var body: some View {
        HStack(spacing: 8) {
            Spacer().frame(width: 18) // the close button
            Menu {
                ForEach(model.tvs) { tv in
                    Toggle(tv.name, isOn: Binding(get: { tv.id == model.session.tv?.id }, set: { _ in model.choose(tv) }))
                }
                Divider()
                Button("Add a TV…") { model.addTV() }
                if let tv = model.session.tv { Button("Forget “\(tv.name)”") { model.forget(tv) } }
            } label: {
                HStack(spacing: 7) {
                    Circle().fill(state.0).frame(width: 8, height: 8)
                    Text(verbatim: model.session.tv?.name ?? "Salon Remote").font(.system(size: 13, weight: .semibold)).lineLimit(1)
                    Image(systemName: "chevron.down").font(.system(size: 9, weight: .bold)).foregroundStyle(Palette.quiet)
                }
            }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
            .help(Text(state.1))
            .accessibilityValue(Text(state.1))
            Spacer()
            Menu {
                Button("User guide") { Guide.show() }
                Button("Keyboard and trackpad") { model.screen = .help }
                Button("Edit shortcuts…") { model.screen = .shortcuts }
                Divider()
                Toggle("Reverse up and down with two fingers", isOn: $model.reversesUpDown)
                Toggle("Always on top", isOn: $model.staysOnTop)
                Toggle("Open with ⌃⌥R", isOn: $model.usesHotKey)
                Toggle("Open at login", isOn: Binding(get: { model.opensAtLogin }, set: { model.setOpensAtLogin($0) }))
                Divider()
                Button("Quit Salon Remote") { NSApp.terminate(nil) }
            } label: {
                Image(systemName: "ellipsis").font(.system(size: 13, weight: .bold)).frame(width: 24, height: 24).contentShape(.rect)
            }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
            .help("Settings").accessibilityLabel("Settings")
            if model.screen == .remote {
                Button { model.session.press(.power) } label: {
                    Image(systemName: "power").font(.system(size: 13, weight: .bold)).frame(width: 24, height: 24).contentShape(.rect)
                }
                .buttonStyle(.plain).foregroundStyle(Palette.amber)
                .help("Turn the TV on or off (⌘P)").accessibilityLabel("Turn the TV on or off")
            } else if !model.tvs.isEmpty {
                Button("Done") { model.stopPairing(); model.screen = .remote }
                    .buttonStyle(.plain).font(.system(size: 13, weight: .semibold)).foregroundStyle(Palette.amber)
            }
        }
        .frame(height: 24)
    }
}

/// A key that can be held down.
struct RemoteKey<Label: View>: View {
    let model: Model
    let key: Key
    let name: LocalizedStringKey
    var hint: LocalizedStringKey?
    @ViewBuilder let label: Label
    @Local private var isDown = false

    var body: some View {
        label
            .brightness(isDown ? 0.18 : 0)
            .scaleEffect(isDown ? 0.96 : 1)
            .animation(.easeOut(duration: 0.08), value: isDown)
            .contentShape(.rect)
            .gesture(DragGesture(minimumDistance: 0).onChanged { _ in
                guard !isDown else { return }
                isDown = true
                model.presser.press(key)
            }.onEnded { _ in up() })
            .onDisappear(perform: up)
            .help(Text(hint ?? name))
            .accessibilityElement()
            .accessibilityLabel(Text(name))
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { model.session.press(key) }
    }

    private func up() {
        guard isDown else { return }
        isDown = false
        model.presser.release(key)
    }
}

private struct RemoteScreen: View {
    @Bindable var model: Model

    var body: some View {
        VStack(spacing: 14) {
            Surface(model: model)
            HStack(spacing: 8) {
                key(.back, "Back", "Back (Esc)", "arrow.uturn.backward")
                key(.home, "Start screen", "Start screen (H)", "house.fill")
                key(.menu, "Menu", "Menu (O)", "line.3.horizontal")
                key(.playPause, "Play or pause", "Play or pause (Space)", "playpause.fill")
            }
            VolumeRow(model: model)
            if !model.shortcuts.isEmpty {
                LazyVGrid(columns: Array(repeating: GridItem(spacing: 8), count: 2), spacing: 8) {
                    ForEach(model.shortcuts) { shortcut in
                        Button { model.session.open(shortcut.link) } label: {
                            Text(verbatim: shortcut.name).font(.system(size: 12, weight: .semibold)).lineLimit(1)
                                .padding(.horizontal, 6).frame(maxWidth: .infinity).frame(height: 34)
                                .background(Palette.key, in: .rect(cornerRadius: 10)).contentShape(.rect)
                        }
                        .buttonStyle(.plain).help(Text(verbatim: shortcut.link))
                    }
                }
            }
            TypingBox(model: model)
        }
    }

    private func key(_ key: Key, _ name: LocalizedStringKey, _ hint: LocalizedStringKey, _ symbol: String) -> some View {
        RemoteKey(model: model, key: key, name: name, hint: hint) {
            Image(systemName: symbol).font(.system(size: 16, weight: .semibold))
                .frame(maxWidth: .infinity).frame(height: 44).background(Palette.key, in: .rect(cornerRadius: 12))
        }
    }
}

/// The touchpad or the arrow ring, or what is wrong.
private struct Surface: View {
    @Bindable var model: Model
    @Local private var flash: Direction?
    @Local private var flashes = 0

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Group {
                if case .failed(let error) = model.session.status { problem(error) } else if model.showsArrows { ArrowRing(model: model) } else { pad }
            }
            .frame(maxWidth: .infinity).frame(height: 236)
            if !model.hasTrackpad {
                Button { model.showsArrows.toggle() } label: {
                    Image(systemName: model.showsArrows ? "rectangle.and.hand.point.up.left.fill" : "dpad.fill")
                        .font(.system(size: 13)).foregroundStyle(Palette.quiet).frame(width: 32, height: 32).contentShape(.rect)
                }
                .buttonStyle(.plain)
                .help(model.showsArrows ? "Show the touchpad" : "Show the arrow keys")
                .accessibilityLabel(model.showsArrows ? "Show the touchpad" : "Show the arrow keys")
            }
        }
    }

    private var pad: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 22).fill(Palette.key.opacity(model.hasTrackpad ? 1 : 0.7))
            RoundedRectangle(cornerRadius: 22).strokeBorder(Palette.amber, lineWidth: 2).opacity(model.hasTrackpad ? 1 : 0)
            VStack(spacing: 6) {
                if model.hasTrackpad {
                    Text("Your trackpad moves on the TV").font(.system(size: 13, weight: .semibold))
                    Text("Click: OK · Right-click: Back").foregroundStyle(Palette.quiet)
                    Text("Press ⌘ to get the pointer back").foregroundStyle(Palette.amber)
                } else {
                    Text("Swipe with two fingers").font(.system(size: 13, weight: .semibold))
                    Text("or click to use the whole trackpad").foregroundStyle(Palette.quiet)
                }
            }
            .font(.system(size: 12)).multilineTextAlignment(.center).padding(.horizontal, 20)
            if let flash {
                Image(systemName: "chevron.compact.\(flash.name)").font(.system(size: 34, weight: .bold)).foregroundStyle(Palette.amber)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: flash.edge).padding(14)
            }
            Pad(model: model)
        }
        .onAppear {
            model.gestures.onMove = { flash = $0; flashes += 1 }
        }
        .task(id: flashes) {
            guard flash != nil, (try? await Task.sleep(for: .milliseconds(180))) != nil else { return }
            flash = nil
        }
    }

    private func problem(_ error: LinkError) -> some View {
        VStack(spacing: 12) {
            Image(systemName: "tv.slash").font(.system(size: 30)).foregroundStyle(Palette.quiet)
            Text(verbatim: Model.explain(error)).font(.system(size: 12)).multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            if error == .refused || error == .changed {
                Button("Pair again") { model.pairAgain() }
            } else {
                Button("Try again") { model.session.reconnect() }
            }
        }
        .padding(20).frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Palette.key.opacity(0.7), in: .rect(cornerRadius: 22))
    }
}

private extension Direction {
    var name: String {
        switch self { case .up: "up"; case .down: "down"; case .left: "left"; case .right: "right" }
    }
    var edge: Alignment {
        switch self { case .up: .top; case .down: .bottom; case .left: .leading; case .right: .trailing }
    }
}

private struct ArrowRing: View {
    let model: Model

    var body: some View {
        ZStack {
            Circle().fill(Palette.key).frame(width: 224, height: 224)
            arrow(.up, "Up", "chevron.up").offset(y: -78)
            arrow(.down, "Down", "chevron.down").offset(y: 78)
            arrow(.left, "Left", "chevron.left").offset(x: -78)
            arrow(.right, "Right", "chevron.right").offset(x: 78)
            RemoteKey(model: model, key: .ok, name: "OK", hint: "OK (Return)") {
                Text("OK").font(.system(size: 17, weight: .bold)).foregroundStyle(Palette.night)
                    .frame(width: 84, height: 84).background(Palette.amber, in: .circle)
            }
        }
    }

    private func arrow(_ key: Key, _ name: LocalizedStringKey, _ symbol: String) -> some View {
        RemoteKey(model: model, key: key, name: name) {
            Image(systemName: symbol).font(.system(size: 20, weight: .bold)).frame(width: 66, height: 62)
        }
    }
}

private struct VolumeRow: View {
    let model: Model

    var body: some View {
        let volume = model.session.volume
        HStack(spacing: 8) {
            key(.volumeDown, "Quieter", "Quieter (−)", "speaker.minus.fill")
            RemoteKey(model: model, key: .mute, name: "Sound on or off", hint: "Sound on or off (M)") {
                VStack(spacing: 6) {
                    HStack(spacing: 5) {
                        Image(systemName: volume?.muted == true ? "speaker.slash.fill" : "speaker.wave.2.fill").font(.system(size: 11))
                        if let volume, volume.max > 0 { Text(verbatim: "\(volume.level)").font(.system(size: 12, weight: .semibold)).monospacedDigit() }
                    }
                    Capsule().fill(Palette.night).frame(height: 4).overlay(alignment: .leading) {
                        GeometryReader { space in
                            Capsule().fill(volume?.muted == true ? Palette.quiet : Palette.amber)
                                .frame(width: space.size.width * (volume?.fraction ?? 0))
                        }
                    }
                }
                .padding(.horizontal, 12).frame(maxWidth: .infinity).frame(height: 44)
                .background(Palette.key, in: .rect(cornerRadius: 12))
            }
            .accessibilityValue(Text(verbatim: volume.map { "\($0.level)" } ?? ""))
            key(.volumeUp, "Louder", "Louder (+)", "speaker.plus.fill")
        }
    }

    private func key(_ key: Key, _ name: LocalizedStringKey, _ hint: LocalizedStringKey, _ symbol: String) -> some View {
        RemoteKey(model: model, key: key, name: name, hint: hint) {
            Image(systemName: symbol).font(.system(size: 15, weight: .semibold))
                .frame(width: 61, height: 44).background(Palette.key, in: .rect(cornerRadius: 12))
        }
    }
}

private struct TypingBox: View {
    @Bindable var model: Model
    @FocusState private var isFocused: Bool

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "keyboard").font(.system(size: 13)).foregroundStyle(isFocused ? Palette.amber : Palette.quiet)
            TextField(text: $model.text, prompt: prompt) { Text("Text for the TV") }
                .textFieldStyle(.plain).font(.system(size: 13)).focused($isFocused)
                .onSubmit { model.sendText(); isFocused = true }
            if !model.text.isEmpty {
                Button(model.textIsLink ? "Open" : "Send") { model.sendText() }
                    .buttonStyle(.plain).font(.system(size: 12, weight: .semibold)).foregroundStyle(Palette.amber)
            }
        }
        .padding(.horizontal, 12).frame(height: 38)
        .background(Palette.key, in: .rect(cornerRadius: 12))
        .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(Palette.amber, lineWidth: 1.5).opacity(isFocused ? 1 : 0) }
        .onChange(of: model.isTyping, initial: true) { _, new in isFocused = new }
        .onChange(of: isFocused) { _, new in model.isTyping = new }
    }

    private var prompt: Text {
        if let label = model.session.field?.label, !label.isEmpty { Text(verbatim: label) } else { Text("Type or paste a link (T)") }
    }
}
