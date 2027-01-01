import SwiftUI

/// The devices and linked devices to switch to, without anything to set up.
public struct AudioSwitcherView: View {
    @ObservedObject private var audio: AudioDevices
    @ObservedObject private var switcher: AudioSwitcher

    public init(_ audio: AudioDevices, _ switcher: AudioSwitcher) {
        self.audio = audio
        self.switcher = switcher
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let message = switcher.failure ?? audio.error {
                Text(message).foregroundStyle(.red).font(.callout)
            }
            HStack(alignment: .top, spacing: 16) {
                column(.output)
                Divider()
                column(.input)
            }
            if !audio.pairs.isEmpty { pairs }
            if !switcher.pending.isEmpty {
                Button("Select Devices  ↩", action: switcher.accept).buttonStyle(.borderedProminent)
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
        .disabled(audio.busy)
    }

    private func column(_ direction: AudioDirection) -> some View {
        let devices = audio.listed(direction)
        return VStack(alignment: .leading, spacing: 6) {
            Label(direction.label, systemImage: direction.symbol).font(.headline)
            if devices.isEmpty { Text("No devices connected").foregroundStyle(.secondary) }
            ForEach(Array(devices.enumerated()), id: \.element.uid) { index, device in
                AudioDeviceButton(switcher: switcher, device: device, key: AudioSwitcher.key(direction, index))
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private var pairs: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label("Linked Devices", systemImage: "link").font(.headline)
            ForEach(Array(audio.pairs.enumerated()), id: \.element.id) { index, pair in
                AudioPairButton(audio: audio, switcher: switcher, pair: pair, index: index).padding(6)
            }
        }
    }
}

struct AudioDeviceButton: View {
    @ObservedObject var switcher: AudioSwitcher
    let device: AudioRoute
    let key: String?

    var body: some View {
        let chosen = switcher.selected(device.direction)?.uid == device.uid
        Button {
            switcher.choose([device.direction: device.uid])
        } label: {
            HStack(spacing: 6) {
                if let key { Text(key).font(.callout.monospaced()).foregroundStyle(.secondary) }
                Text(device.name).lineLimit(2).multilineTextAlignment(.leading)
                Spacer(minLength: 0)
                if device.current { Image(systemName: "checkmark").font(.caption.bold()) }
            }
            .padding(6).background(chosen ? Color.accentColor.opacity(0.16) : .clear, in: .rect(cornerRadius: 6))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).help(device.name + " · " + device.transport)
        .accessibilityValue(device.current ? "Current" : chosen ? "Selected" : "")
    }
}

struct AudioPairButton: View {
    @ObservedObject var audio: AudioDevices
    @ObservedObject var switcher: AudioSwitcher
    let pair: AudioLink
    let index: Int

    var body: some View {
        let connected = pair.available(in: audio.routes)
        Button {
            switcher.choose(pair)
        } label: {
            HStack {
                if index < 9 { Text("⌘" + String(index + 1)).monospacedDigit().foregroundStyle(.secondary) }
                Text(pair.title).multilineTextAlignment(.leading)
                if !connected { Text("Disconnected").font(.callout).foregroundStyle(.secondary) }
                Spacer()
                if switcher.selected(.output)?.uid == pair.output && switcher.selected(.input)?.uid == pair.input {
                    Image(systemName: "checkmark").foregroundStyle(Color.accentColor)
                }
            }.contentShape(Rectangle())
        }
        .buttonStyle(.plain).disabled(!connected)
    }
}
