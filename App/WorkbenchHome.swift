import SwiftUI

struct WorkbenchHome: View {
    @ObservedObject var model: ToolModel
    @ObservedObject private var rules = GestureBindingStore.shared
    @Environment(\.accessibilityReduceTransparency) private var opaque
    private static let photograph = Bundle.main.url(forResource: "CaptureStudy", withExtension: "jpg").flatMap(NSImage.init(contentsOf:))

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            // Hero Quick-Action Banner
            ZStack(alignment: .leading) {
                GeometryReader { geometry in
                    ZStack {
                        Color(red: 0.19, green: 0.20, blue: 0.18)
                        if let photo = Self.photograph {
                            Image(nsImage: photo).resizable().scaledToFill()
                                .frame(width: geometry.size.width, height: geometry.size.height).clipped()
                        }
                        Canvas { context, size in
                            let target = CGRect(x: size.width * 0.62, y: size.height * 0.16,
                                                width: size.width * 0.30, height: size.height * 0.62)
                            context.stroke(Path(roundedRect: target, cornerRadius: 2), with: .color(.white.opacity(0.85)),
                                           style: StrokeStyle(lineWidth: 1.15, dash: [4, 3]))
                            for x in [target.minX, target.maxX] {
                                for y in [target.minY, target.maxY] {
                                    context.fill(Path(roundedRect: CGRect(x: x - 3, y: y - 3, width: 6, height: 6), cornerRadius: 1), with: .color(.white))
                                }
                            }
                        }.accessibilityHidden(true)
                    }
                }
                VStack(alignment: .leading, spacing: 10) {
                    Label("截图、OCR 与录制视频", systemImage: "viewfinder")
                        .font(.system(size: 21, weight: .semibold, design: .rounded))
                        .shadow(color: .black.opacity(0.32), radius: 2, y: 1)
                    Text("框选标注、屏幕取字、区域录制视频与剪辑，或拖入临时架集中整理。")
                        .font(.callout)
                        .foregroundStyle(.white.opacity(0.95))
                        .fixedSize(horizontal: false, vertical: true)
                        .shadow(color: .black.opacity(0.28), radius: 1.5, y: 1)
                    HStack(spacing: 8) {
                        Button(action: model.screenshots.captureArea) {
                            Label("框选截图", systemImage: "plus.viewfinder")
                                .font(.callout.weight(.semibold))
                                .foregroundStyle(Color.black.opacity(0.92))
                        }.workbenchGlassButton(prominent: true).tint(.white)

                        Button(action: model.screenshots.captureTextArea) {
                            Label("屏幕 OCR", systemImage: "text.viewfinder")
                                .font(.callout.weight(.medium))
                                .foregroundStyle(.white)
                        }.workbenchGlassButton()

                        Button(action: model.screenshots.startShortRecording) {
                            Label("录制视频", systemImage: "record.circle")
                                .font(.callout.weight(.medium))
                                .foregroundStyle(.white)
                        }.workbenchGlassButton()

                        Button { model.onOpenShelf?() } label: {
                            Label("临时架", systemImage: "tray.full")
                                .font(.callout.weight(.medium))
                                .foregroundStyle(.white)
                        }.workbenchGlassButton()
                    }.padding(.top, 4)
                }
                .foregroundStyle(.white)
                .padding(18)
                .frame(maxWidth: 480, alignment: .leading)
                .background {
                    if opaque { RoundedRectangle(cornerRadius: 14).fill(Color(white: 0.14)) }
                    else if #available(macOS 26.0, *) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 14).fill(.clear)
                                .glassEffect(.clear.tint(.black.opacity(0.24)), in: RoundedRectangle(cornerRadius: 14))
                            RoundedRectangle(cornerRadius: 14).fill(.black.opacity(0.52))
                        }
                    } else {
                        RoundedRectangle(cornerRadius: 14).fill(.ultraThinMaterial).environment(\.colorScheme, .dark)
                        RoundedRectangle(cornerRadius: 14).fill(.black.opacity(0.38))
                    }
                }
                .overlay { RoundedRectangle(cornerRadius: 14).strokeBorder(.white.opacity(0.28)) }
                .padding(17)
            }
            .frame(height: 192)
            .clipShape(RoundedRectangle(cornerRadius: 19))

            // Two-column Primary Cards
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Label("快捷键与速查", systemImage: "keyboard").font(.headline)
                        Spacer()
                    }
                    HStack(spacing: 6) {
                        key("⌃ A", 0, .control); key("⌘ W", 13, .command); key("⌃ ⌘ A", 0, [.control, .command])
                    }
                    HStack(spacing: 8) {
                        Button { model.query(nil) } label: {
                            Label("全局查询", systemImage: "magnifyingglass").font(.callout.weight(.medium))
                        }.workbenchGlassButton()
                        Button { model.onShowFrontAppShortcuts?() } label: {
                            Label("当前应用速查", systemImage: "command.square").font(.callout.weight(.medium))
                        }.workbenchGlassButton()
                    }
                }
                .padding(16)
                .frame(maxWidth: .infinity, minHeight: 132, alignment: .topLeading)
                .modifier(WorkbenchSurface())

                VStack(alignment: .leading, spacing: 12) {
                    Label("手势与全局热键", systemImage: "hand.tap").font(.headline)
                    Text("\(rules.bindings.filter(\.enabled).count) 条手势规则 · \(model.toolCommandHotKeys.bindings.count) 个内置动作热键")
                        .font(.callout)
                        .workbenchSecondaryText()
                    HStack(spacing: 8) {
                        Button { model.page = .gestures } label: {
                            Label("配置手势与热键", systemImage: "slider.horizontal.3").font(.callout.weight(.medium))
                        }.workbenchGlassButton()
                        Button("测试手势", action: model.showTest)
                            .workbenchGlassButton()
                    }
                }
                .padding(16)
                .frame(maxWidth: .infinity, minHeight: 132, alignment: .topLeading)
                .modifier(WorkbenchSurface())
            }

            // Quick Navigation List
            VStack(alignment: .leading, spacing: 0) {
                Button { model.toggleMenuBar?() } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "menubar.rectangle").frame(width: 22)
                        Text("菜单栏图标").font(.body.weight(.medium))
                        Spacer()
                        Text("一键展开").font(.caption).workbenchSecondaryText()
                        Image(systemName: "chevron.right").font(.caption2).workbenchTertiaryText()
                    }.padding(.horizontal, 16).padding(.vertical, 11).contentShape(Rectangle())
                }.buttonStyle(WorkbenchPress()).accessibilityLabel("展开菜单栏图标")

                Divider().padding(.leading, 50)

                ForEach([ToolPage.ocr, .screenshots, .windowGather, .finder, .selection, .fans]) { item in
                    Button { model.page = item } label: {
                        HStack(spacing: 12) {
                            Image(systemName: item.icon).frame(width: 22)
                            Text(item.title).font(.body.weight(.medium))
                            Spacer()
                            Text(rowHint(for: item))
                                .font(.caption).workbenchSecondaryText()
                            Image(systemName: "chevron.right").font(.caption2).workbenchTertiaryText()
                        }.padding(.horizontal, 16).padding(.vertical, 11).contentShape(Rectangle())
                    }.buttonStyle(WorkbenchPress())
                    if item != .fans { Divider().padding(.leading, 50) }
                }
            }
            .modifier(WorkbenchSurface())
        }
    }

    private func rowHint(for item: ToolPage) -> String {
        switch item {
        case .ocr:
            if let hk = model.toolCommandHotKeys.bindings.first(where: { $0.command == .recognizeRegion }) {
                return "快捷键 \(hk.chord.displayName)"
            }
            return "框选离线取字"
        case .screenshots:
            return "截图与区域录制视频"
        case .fans:
            return "查看温度与转速"
        default:
            return model.status(for: item)
        }
    }

    private func key(_ name: String, _ code: UInt16, _ modifiers: NSEvent.ModifierFlags) -> some View {
        Button { model.query(ShortcutChord(keyCode: code, modifiers: modifiers)) } label: {
            Text(name).font(.system(size: 12, weight: .medium, design: .monospaced))
                .padding(.horizontal, 8).padding(.vertical, 5)
                .background(.background, in: RoundedRectangle(cornerRadius: 5))
                .overlay { RoundedRectangle(cornerRadius: 5).strokeBorder(.primary.opacity(0.15)) }
        }.buttonStyle(WorkbenchPress()).accessibilityLabel("查询 " + name)
    }
}
