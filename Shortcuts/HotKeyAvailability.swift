import SwiftUI
import Carbon

enum CarbonSlot: Equatable {
    case occupied, available, unsupported, failed(OSStatus)

    /// A test registration lives only for this synchronous call. No event is posted.
    @MainActor static func inspect(_ chord: ShortcutChord) -> Self {
        guard chord.isUsable, !chord.modifiers.isEmpty else { return .unsupported }
        var mods: UInt32 = 0
        for (flag, value) in [(NSEvent.ModifierFlags.control, controlKey), (.option, optionKey), (.command, cmdKey), (.shift, shiftKey)] where chord.modifiers.contains(flag) {
            mods |= UInt32(value)
        }
        var ref: EventHotKeyRef?
        let id = EventHotKeyID(signature: 0x58545052, id: 1)
        let code = RegisterEventHotKey(UInt32(chord.keyCode), mods, id, GetApplicationEventTarget(), OptionBits(kEventHotKeyExclusive), &ref)
        if code == eventHotKeyExistsErr { return .occupied }
        guard code == noErr, let ref else { return .failed(code) }
        let cleanup = UnregisterEventHotKey(ref)
        return cleanup == noErr ? .available : .failed(cleanup)
    }

    var text: String {
        switch self {
        case .occupied: "系统热键已被占用，归属未知。点候选记录的“核对”可查看依据。"
        case .available: "当前可在 Carbon 注册。事件监听器、应用内命令仍可能响应。"
        case .unsupported: "请选择带修饰键的组合。"
        case .failed(let code): "系统未能确认注册状态（\(code)）。"
        }
    }
}

struct HotKeyMeasurement {
    let chord: ShortcutChord
    let slot: CarbonSlot
    let at: Date

    @MainActor init(_ chord: ShortcutChord) {
        self.chord = chord
        slot = CarbonSlot.inspect(chord)
        at = Date()
    }
}

struct HotKeyAvailabilityView: View {
    let chord: ShortcutChord?
    @Binding var measurement: HotKeyMeasurement?

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 14) {
            if let measurement, measurement.chord == chord {
                VStack(alignment: .leading, spacing: 3) {
                    Text(measurement.slot.text).font(.callout).fixedSize(horizontal: false, vertical: true)
                    Text("检测于 " + measurement.at.formatted(date: .omitted, time: .standard)).font(.caption).foregroundStyle(.secondary)
                }
            } else {
                Text("可检测当前组合是否已被注册为系统热键。").font(.callout).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            Button(measurement == nil ? "检测当前占用" : "重新检测占用") {
                if let chord { measurement = HotKeyMeasurement(chord) }
            }.disabled(chord == nil || chord?.modifiers.isEmpty == true)
                .help("短暂尝试独占注册并立即释放；系统不会提供注册者名称。")
        }
    }
}
