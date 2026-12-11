import AppKit
import SwiftUI

struct WindowGatherLayoutEditor: View {
    @ObservedObject var controller: WindowGatherController
    @Environment(\.colorScheme) private var scheme
    @State private var receivingRegion: Int?
    private let coordinateSpace = "windowGatherLayout"

    private var accent: Color { WorkbenchColors.accent(for: scheme) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("平铺模式").font(.headline)
                Spacer()
                Picker("平铺模式", selection: Binding(get: { controller.draftMode }, set: controller.setDraftMode)) {
                    ForEach(WindowGatherMode.allCases, id: \.self) { mode in
                        Text(mode.rawValue).tag(mode)
                    }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .frame(maxWidth: 252)
            }
            if controller.draftMode == .tiled {
                HStack(spacing: 8) {
                    ForEach(WindowGatherPreset.allCases) { preset in presetButton(preset) }
                }
                layoutCanvas
                Text("拖动分割线调整大小，拖动应用换区，点 × 移除。")
                    .font(.caption)
                    .workbenchSecondaryText()
            } else {
                Text("每个应用的窗口填满汇聚区域，用顶部浮动栏切换。")
                    .font(.caption)
                    .workbenchSecondaryText()
            }
        }
        .disabled(controller.isBusy)
    }

    private func presetButton(_ preset: WindowGatherPreset) -> some View {
        let selected = controller.draftLayout.preset == preset
        return Button { controller.choosePreset(preset) } label: {
            HStack(spacing: 7) {
                presetIcon(preset)
                Text(preset.rawValue).font(.callout.weight(selected ? .semibold : .medium))
                    .lineLimit(1)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(selected ? accent.opacity(0.13) : .primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 9))
            .overlay {
                RoundedRectangle(cornerRadius: 9).strokeBorder(selected ? accent.opacity(0.55) : .primary.opacity(0.08))
            }
        }
        .buttonStyle(WorkbenchPress())
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func presetIcon(_ preset: WindowGatherPreset) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: 2).strokeBorder(accent, lineWidth: 1)
            GeometryReader { proxy in
                ForEach(preset.defaultColumnDividers.indices, id: \.self) { index in
                    Rectangle()
                        .frame(width: 1, height: proxy.size.height - 2)
                        .position(x: proxy.size.width * preset.defaultColumnDividers[index], y: proxy.size.height / 2)
                }
            }
            if preset.hasRowDivider { Rectangle().frame(height: 1).padding(.horizontal, 1) }
        }
        .frame(width: 19, height: 14)
        .foregroundStyle(accent)
        .accessibilityHidden(true)
    }

    private var layoutCanvas: some View {
        GeometryReader { proxy in
            let size = proxy.size
            let layout = controller.draftLayout
            let frames = layout.frames(in: CGRect(origin: .zero, size: size))
            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 13).fill(.primary.opacity(0.045))
                ForEach(frames.indices, id: \.self) { index in
                    let frame = frames[index]
                    region(index)
                        .frame(width: max(0, frame.width - 8), height: max(0, frame.height - 8))
                        .position(x: frame.midX, y: frame.midY)
                }
                ForEach(layout.columnDividers.indices, id: \.self) { index in
                    let ratio = layout.columnDividers[index]
                    let label = layout.columnDividers.count == 1 ? "左右分割线" : (index == 0 ? "左分割线" : "右分割线")
                    divider(vertical: true, index: index, ratio: ratio, label: label, size: size)
                        .position(x: (size.width * ratio).rounded(), y: size.height / 2)
                }
                if layout.preset.hasRowDivider {
                    divider(vertical: false, index: 0, ratio: layout.rows, label: "上下分割线", size: size)
                        .position(x: size.width / 2, y: (size.height * layout.rows).rounded())
                }
            }
            .coordinateSpace(name: coordinateSpace)
            .clipShape(RoundedRectangle(cornerRadius: 13))
        }
        .frame(height: 236)
    }

    private func region(_ index: Int) -> some View {
        let members = controller.draftApps.filter { controller.draftLayout.region(for: $0.pid) == index }
        let active = receivingRegion == index
        return VStack(alignment: .leading, spacing: 7) {
            Text(controller.draftLayout.preset.regions[index])
                .font(.caption.weight(.semibold))
                .workbenchSecondaryText()
            if members.isEmpty {
                Text("拖入应用").font(.caption2).workbenchTertiaryText()
                Spacer(minLength: 0)
            } else {
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 126), spacing: 5)], alignment: .leading, spacing: 5) {
                        ForEach(members) { app in chip(app, in: index) }
                    }
                }
                .scrollIndicators(.automatic)
            }
        }
        .padding(9)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(active ? accent.opacity(0.17) : .primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 9))
        .overlay {
            RoundedRectangle(cornerRadius: 9).strokeBorder(active ? accent : .primary.opacity(0.08), lineWidth: 1)
        }
        .contentShape(Rectangle())
        .dropDestination(for: String.self) { items, _ in
            controller.acceptLayoutDrop(items, in: index)
        } isTargeted: { targeted in
            if targeted { receivingRegion = index }
            else if receivingRegion == index { receivingRegion = nil }
        }
    }

    private func chip(_ app: GatherableApp, in index: Int) -> some View {
        HStack(spacing: 3) {
            HStack(spacing: 5) {
                Image(nsImage: app.icon).resizable().scaledToFit().frame(width: 15, height: 15)
                Text(app.name).font(.caption.weight(.medium)).lineLimit(1)
                Spacer(minLength: 0)
            }
            .frame(minHeight: 22)
            .contentShape(Rectangle())
            .draggable(controller.layoutDragPayload(for: app.pid))
            .contextMenu {
                let names = controller.draftLayout.preset.regions
                ForEach(names.indices, id: \.self) { target in
                    if target != index {
                        Button("移到" + names[target]) { controller.assignRegion(target, to: app.pid) }
                    }
                }
            }
            .accessibilityLabel(app.name + "，" + controller.draftLayout.preset.regions[index])
            Button { controller.removeDraftApp(app.pid) } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 8, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 20, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(WorkbenchPress())
            .help("从本次汇聚移除" + app.name)
            .accessibilityLabel("移除 " + app.name)
        }
        .padding(.leading, 6).padding(.trailing, 2).padding(.vertical, 2)
        .background(.primary.opacity(0.09), in: RoundedRectangle(cornerRadius: 6))
    }

    private func divider(vertical: Bool, index: Int, ratio: CGFloat, label: String, size: CGSize) -> some View {
        ZStack {
            Rectangle()
                .fill(accent.opacity(0.54))
                .frame(width: vertical ? 1 : size.width, height: vertical ? size.height : 1)
            Capsule()
                .fill(accent)
                .frame(width: vertical ? 4 : 24, height: vertical ? 24 : 4)
        }
        .frame(width: vertical ? 16 : size.width, height: vertical ? size.height : 16)
        .contentShape(Rectangle())
        .onHover { over in
            if over { (vertical ? NSCursor.resizeLeftRight : NSCursor.resizeUpDown).set() }
            else { NSCursor.arrow.set() }
        }
        .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named(coordinateSpace)).onChanged { drag in
            let fraction = vertical ? drag.location.x / max(1, size.width) : drag.location.y / max(1, size.height)
            controller.moveDivider(vertical: vertical, index: index, fraction: fraction)
        })
        .accessibilityLabel(label)
        .accessibilityValue("\(Int((ratio * 100).rounded()))%")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: controller.moveDivider(vertical: vertical, index: index, fraction: ratio + 0.05)
            case .decrement: controller.moveDivider(vertical: vertical, index: index, fraction: ratio - 0.05)
            @unknown default: break
            }
        }
    }
}
