import AppKit
import SwiftUI

struct GatherSwitcherBarView: View {
    @ObservedObject var controller: WindowGatherController
    @Environment(\.colorScheme) private var scheme
    @State private var hoveredPID: pid_t?
    let groupID: UUID

    private var accent: Color { WorkbenchColors.accent(for: scheme) }

    var body: some View {
        if let group = controller.group(id: groupID) {
            HStack(spacing: 6) {
                ScrollView(.horizontal) {
                    HStack(spacing: 4) {
                        ForEach(group.apps) { item in appButton(item, in: group) }
                    }
                }
                .scrollIndicators(.hidden)

                Divider().frame(height: 22).padding(.horizontal, 2)

                HStack(spacing: 4) {
                    GatherModeControl(mode: group.mode, enabled: !controller.isBusy,
                                      tint: group.mode == .tiled ? NSColor(accent) : .labelColor) {
                        controller.setMode(group.mode == .tiled ? .maximized : .tiled, in: groupID)
                    }
                    .frame(width: 28, height: 28)

                    Button { controller.beginEditing(groupID, openWorkbench: true) } label: {
                        Image(systemName: "slider.horizontal.3")
                            .font(.system(size: 13, weight: .medium))
                            .frame(width: 28, height: 28)
                    }
                    .buttonStyle(WorkbenchPress())
                    .help("编辑" + group.name)
                    .accessibilityLabel("打开汇聚设置")

                    Menu {
                        Button("解散当前分组", role: .destructive) { controller.dissolve(groupID) }
                        Button("解散所有分组", role: .destructive) { controller.dissolveAll() }
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(.red)
                            .frame(width: 28, height: 28)
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .help("解散分组")
                    .accessibilityLabel("解散分组")
                }
                .fixedSize(horizontal: true, vertical: false)
            }
            .disabled(controller.isBusy)
            .padding(.horizontal, 12)
            .frame(height: 48)
            .modifier(WorkbenchSurface(radius: 22, tint: accent.opacity(0.05), prominence: .floating))
            .clipShape(RoundedRectangle(cornerRadius: 22))
            .tint(WorkbenchColors.controlTint(for: scheme))
        }
    }

    private func appButton(_ item: GatheredAppItem, in group: WindowGatherGroup) -> some View {
        let active = group.activePID == item.pid
        let region = group.layout.region(for: item.pid)
        let front = group.mode == .tiled && group.front(in: region) == item.pid
        let hovered = hoveredPID == item.pid
        let regionName = group.mode == .tiled ? group.layout.preset.regions[region] : nil
        return Button { controller.focusApp(item.pid, in: groupID) } label: {
            VStack(spacing: 2) {
                Image(nsImage: controller.icon(for: item.pid))
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
                    .frame(width: 26, height: 26)
                Circle()
                    .fill(active || front ? accent : .clear)
                    .frame(width: 4, height: 4)
            }
            .frame(width: 38, height: 38)
            .background {
                RoundedRectangle(cornerRadius: 10)
                    .fill(active ? accent.opacity(scheme == .dark ? 0.24 : 0.16) : .primary.opacity(hovered ? 0.09 : 0))
            }
            .overlay {
                RoundedRectangle(cornerRadius: 10)
                    .strokeBorder(active ? accent.opacity(0.55) : .clear, lineWidth: 1)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { over in hoveredPID = over ? item.pid : (hoveredPID == item.pid ? nil : hoveredPID) }
        .help(regionName.map { item.name + " · " + $0 } ?? item.name)
        .accessibilityLabel("切换到 " + item.name)
        .accessibilityValue(regionName ?? (active ? "当前应用" : ""))
    }
}

private struct GatherModeControl: NSViewRepresentable {
    let mode: WindowGatherMode
    let enabled: Bool
    let tint: NSColor
    let activate: () -> Void

    func makeNSView(context: Context) -> GatherModeButton {
        let button = GatherModeButton()
        button.target = button
        button.action = #selector(GatherModeButton.performSwitch)
        button.isBordered = false
        button.setButtonType(.momentaryPushIn)
        button.imagePosition = .imageOnly
        button.imageScaling = .scaleNone
        button.refusesFirstResponder = true
        button.wantsLayer = true
        button.layer?.cornerRadius = 6
        button.setAccessibilityLabel("切换平铺模式")
        return button
    }

    func updateNSView(_ button: GatherModeButton, context: Context) {
        button.activate = activate
        button.isEnabled = enabled
        button.image = NSImage(systemSymbolName: mode.symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 14, weight: .medium))
        button.contentTintColor = tint
        // A transparent image alone can leave gaps in a floating panel's click area.
        button.layer?.backgroundColor = tint.withAlphaComponent(mode == .tiled ? 0.18 : 0.08).cgColor
        button.toolTip = mode.rawValue + " · 点击切换平铺模式"
        button.setAccessibilityValue(mode.rawValue)
    }
}

private final class GatherModeButton: NSButton {
    var activate: (() -> Void)?

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    @objc func performSwitch() {
        activate?()
    }
}
