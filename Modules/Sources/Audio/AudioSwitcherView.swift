import SwiftUI

/// The linked devices to switch to, and below them each device. There is nothing to set up here.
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
            if !audio.pairs.isEmpty {
                pairs
                Divider()
            }
            HStack(alignment: .top, spacing: 16) {
                column(.output)
                Divider()
                column(.input)
            }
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
            Label(direction.label, systemImage: direction.symbol).font(.callout).foregroundStyle(.secondary)
            if devices.isEmpty { Text("No devices connected").foregroundStyle(.secondary) }
            ForEach(Array(devices.enumerated()), id: \.element.uid) { index, device in
                AudioDeviceButton(switcher: switcher, device: device, key: AudioSwitcher.key(direction, index))
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private var pairs: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(audio.pairs.enumerated()), id: \.element.id) { index, pair in
                AudioPairButton(audio: audio, switcher: switcher, pair: pair, index: index, prominent: true)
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
    /// A large row, for the panel.
    var prominent = false

    var body: some View {
        let connected = pair.available(in: audio.routes)
        let chosen = switcher.selected(.output)?.uid == pair.output && switcher.selected(.input)?.uid == pair.input
        Button {
            switcher.choose(pair)
        } label: {
            if prominent {
                label(connected, chosen).font(.system(size: 16, weight: .medium))
                    .padding(.horizontal, 14).frame(minHeight: 44)
                    .background(
                        chosen ? Color.accentColor.opacity(0.22) : .primary.opacity(0.06), in: .rect(cornerRadius: 10))
                    .contentShape(Rectangle())
            } else {
                label(connected, chosen).contentShape(Rectangle())
            }
        }
        .buttonStyle(.plain).disabled(!connected)
    }

    private func label(_ connected: Bool, _ chosen: Bool) -> some View {
        HStack {
            if index < 9 {
                Text("⌘" + String(index + 1)).monospacedDigit().foregroundStyle(prominent ? .primary : .secondary)
                    .padding(.trailing, prominent ? 6 : 0)
            }
            Text(pair.title).multilineTextAlignment(.leading)
            if !connected { Text("Disconnected").font(.callout).foregroundStyle(.secondary) }
            Spacer()
            if chosen { Image(systemName: "checkmark").foregroundStyle(Color.accentColor) }
        }
    }
}
