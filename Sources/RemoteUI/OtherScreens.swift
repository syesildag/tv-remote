import RemoteCore
import SwiftUI

private struct Title: View {
    let text: LocalizedStringKey
    var body: some View {
        Text(text).font(.system(size: 17, weight: .bold)).frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct PairingScreen: View {
    let model: Model
    @Local private var host = ""
    @Local private var code = ""
    @FocusState private var typesCode: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            switch model.pairingStep {
            case .choose: choose
            case .starting(let name):
                Title(text: "Connecting to \(name)…")
                ProgressView().controlSize(.small)
                Button("Cancel") { model.addTV() }
            case .code(let name, let wrong): enter(name, wrong)
            case .failed(let message):
                Title(text: "That did not work")
                Text(verbatim: message).fixedSize(horizontal: false, vertical: true)
                Button("Back") { model.addTV() }
            }
        }
        .font(.system(size: 13)).frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private var choose: some View {
        Title(text: "Choose your TV")
        if !model.discovery.isAllowed {
            Text(verbatim: Model.explain(LinkError.notAllowed)).fixedSize(horizontal: false, vertical: true)
        } else if model.discovery.names.isEmpty {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Looking for Android TVs and Google TVs…").foregroundStyle(Palette.quiet)
            }
        }
        ForEach(model.discovery.names, id: \.self) { name in
            Button { model.pair(service: name) } label: {
                HStack {
                    Image(systemName: "tv").foregroundStyle(Palette.amber)
                    Text(verbatim: name).fontWeight(.semibold).lineLimit(1)
                    Spacer()
                    Image(systemName: "chevron.right").font(.system(size: 11, weight: .bold)).foregroundStyle(Palette.quiet)
                }
                .padding(.horizontal, 12).frame(height: 44).background(Palette.key, in: .rect(cornerRadius: 12)).contentShape(.rect)
            }
            .buttonStyle(.plain)
        }
        Text("Not in the list? Turn the TV on, connect it to the same network, or enter its IP address:")
            .font(.system(size: 12)).foregroundStyle(Palette.quiet).fixedSize(horizontal: false, vertical: true)
        HStack(spacing: 8) {
            TextField(text: $host, prompt: Text(verbatim: "192.168.1.20")) { Text("IP address") }
                .textFieldStyle(.roundedBorder).onSubmit { model.pair(host: host) }
            Button("Connect") { model.pair(host: host) }.disabled(host.trimmingCharacters(in: .whitespaces).isEmpty)
        }
    }

    @ViewBuilder private func enter(_ name: String, _ wrong: Bool) -> some View {
        Title(text: "Enter the code")
        Text("\(name) shows a code with 6 characters.").fixedSize(horizontal: false, vertical: true)
        TextField(text: $code, prompt: Text(verbatim: "A1B2C3")) { Text("Code") }
            .textFieldStyle(.plain).font(.system(size: 28, weight: .bold, design: .monospaced)).multilineTextAlignment(.center)
            .padding(.vertical, 8).background(Palette.key, in: .rect(cornerRadius: 12))
            .focused($typesCode)
            .onAppear { code = ""; typesCode = true }
            .onChange(of: code) { _, new in
                let clean = String(new.uppercased().filter(\.isHexDigit).prefix(6))
                if clean != new { code = clean } else if clean.count == 6 { model.enter(code: clean) }
            }
            .onChange(of: wrong) { _, _ in typesCode = true }
        if wrong { Text("This code is not right. Please check it and try again.").foregroundStyle(Palette.amber).fixedSize(horizontal: false, vertical: true) }
        Button("Cancel") { model.addTV() }
    }
}

struct ShortcutsScreen: View {
    @Bindable var model: Model

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Title(text: "Shortcuts")
            Text("A web address opens in its app on the TV if it has one. To open an app by its package, write app: before the name, such as app:fr.salon.tv.")
                .font(.system(size: 12)).foregroundStyle(Palette.quiet).fixedSize(horizontal: false, vertical: true)
            ScrollView {
                VStack(spacing: 8) {
                    ForEach($model.shortcuts) { $shortcut in
                        HStack(spacing: 8) {
                            VStack(spacing: 4) {
                                TextField(text: $shortcut.name, prompt: Text("Name")) { Text("Name") }.fontWeight(.semibold)
                                TextField(text: $shortcut.link, prompt: Text("Address")) { Text("Address") }
                                    .font(.system(size: 12))
                                    .foregroundStyle(TVLink.make(shortcut.link) == nil ? .red : Palette.quiet)
                            }
                            .textFieldStyle(.plain)
                            Button { model.shortcuts.removeAll { $0.id == shortcut.id } } label: {
                                Image(systemName: "minus.circle.fill").foregroundStyle(Palette.quiet)
                            }
                            .buttonStyle(.plain).help("Remove").accessibilityLabel("Remove")
                        }
                        .padding(10).background(Palette.key, in: .rect(cornerRadius: 12))
                    }
                }
            }
            .frame(height: 330)
            Button("Add") { model.shortcuts.append(Shortcut(name: "", link: "")) }
        }
    }
}

struct HelpScreen: View {
    let model: Model
    private let keys: [(String, LocalizedStringKey)] = [
        ("← ↑ ↓ →", "Move"), ("↩", "OK (hold: long press)"), ("esc  ⌫", "Back"), ("space", "Play or pause"),
        ("J  L", "Rewind, forward"), ("+  −  M", "Louder, quieter, sound off"), ("H", "Start screen"), ("O", "Menu"),
        ("S", "Settings of the TV"), ("T", "Type a text"), ("⌘V", "Open a link on the TV"), ("P", "Trackpad on or off"), ("⌘P", "Turn the TV on or off"),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Title(text: "Keyboard")
            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 6) {
                ForEach(keys, id: \.0) { key, what in
                    GridRow {
                        Text(verbatim: key).fontWeight(.semibold).foregroundStyle(Palette.amber).gridColumnAlignment(.trailing)
                        Text(what)
                    }
                }
            }
            Title(text: "Trackpad")
            Text("Two fingers over the touchpad move on the TV. A click gives the whole trackpad to the TV: slide to move, click for OK, right-click for Back. Press ⌘ to get the pointer back.")
                .fixedSize(horizontal: false, vertical: true)
        }
        .font(.system(size: 12))
    }
}
