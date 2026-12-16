import AppKit
import SwiftUI

enum CaptureBackgroundColor: CaseIterable, Identifiable {
    case cloud, sand, mistBlue, aqua, rose, graphite

    var id: Self { self }
    var label: String {
        switch self {
        case .cloud: return "云白"
        case .sand: return "暖砂"
        case .mistBlue: return "雾蓝"
        case .aqua: return "浅水青"
        case .rose: return "灰粉"
        case .graphite: return "深石墨"
        }
    }

    var rgb: (Int, Int, Int) {
        switch self {
        case .cloud: return (241, 240, 235)
        case .sand: return (237, 227, 214)
        case .mistBlue: return (226, 235, 243)
        case .aqua: return (213, 236, 234)
        case .rose: return (241, 226, 226)
        case .graphite: return (49, 56, 64)
        }
    }

    var color: CGColor {
        let (r, g, b) = rgb
        return CGColor(srgbRed: CGFloat(r) / 255, green: CGFloat(g) / 255, blue: CGFloat(b) / 255, alpha: 1)
    }
}

struct CaptureBackgroundStyle: Equatable {
    var padding = 24
    var cornerRadius = 12
    var shadow = true
    var widescreen = false
    var palette: CaptureBackgroundColor = .cloud
}

struct CaptureBackgroundLayout {
    let width: Int
    let height: Int
    let content: CGRect

    init(source: CGImage, style: CaptureBackgroundStyle) throws {
        let padding = max(style.shadow ? 24 : 0, min(256, max(0, style.padding)))
        var width = source.width + padding * 2
        var height = source.height + padding * 2
        if style.widescreen {
            let units = max((width + 15) / 16, (height + 8) / 9)
            width = units * 16
            height = units * 9
        }
        guard width > 0, height > 0, width <= CaptureRaster.maxPixels / height else {
            throw AreaCaptureError.largeImage
        }
        self.width = width
        self.height = height
        content = CGRect(x: (width - source.width) / 2, y: (height - source.height) / 2,
                         width: source.width, height: source.height)
    }

    func compose(_ image: CGImage, style: CaptureBackgroundStyle, maxSide: Int? = nil) throws -> CGImage {
        let scale = min(1, Double(maxSide ?? max(width, height)) / Double(max(width, height)))
        let rasterWidth = max(1, Int((Double(width) * scale).rounded()))
        let rasterHeight = max(1, Int((Double(height) * scale).rounded()))
        let ctx = try CaptureRaster.context(width: rasterWidth, height: rasterHeight)
        ctx.setFillColor(style.palette.color)
        ctx.fill(CGRect(x: 0, y: 0, width: rasterWidth, height: rasterHeight))
        ctx.scaleBy(x: scale, y: scale)
        ctx.interpolationQuality = .high
        let corner = min(CGFloat(max(0, style.cornerRadius)), content.width / 2, content.height / 2)
        let outline = CGPath(roundedRect: content, cornerWidth: corner, cornerHeight: corner, transform: nil)
        if style.shadow {
            ctx.saveGState()
            ctx.setShadow(offset: CGSize(width: 0, height: -6 * scale), blur: 12 * scale,
                          color: CGColor(gray: 0, alpha: 0.24))
            ctx.addPath(outline)
            ctx.fillPath()
            ctx.restoreGState()
        }
        ctx.addPath(outline)
        ctx.clip()
        ctx.draw(image, in: content)
        guard let result = ctx.makeImage() else { throw AreaCaptureError.image }
        return result
    }
}

@MainActor final class CaptureBackgroundSource: ObservableObject {
    let id: UUID
    @Published var image: CGImage

    init(result: CaptureResult) {
        id = result.id
        image = result.image
    }
}

struct CaptureBackgroundView: View {
    @ObservedObject var source: CaptureBackgroundSource
    let deliver: (CGImage, CaptureDestination) async throws -> Void
    @State private var rendering: Task<Void, Never>?
    @State private var exporting: Task<Void, Never>?
    @State private var documentStyle = true
    @State private var style = CaptureBackgroundStyle()
    @State private var preview: (source: CGImage, output: CGImage)?
    @State private var status = ""

    private var image: CGImage { source.image }
    private var currentPreview: CGImage? {
        guard let preview, preview.source === image else { return nil }
        return preview.output
    }
    private var layout: CaptureBackgroundLayout? { try? CaptureBackgroundLayout(source: image, style: style) }
    private var pixels: String {
        if documentStyle, let layout { return "\(layout.width) × \(layout.height) px" }
        if documentStyle { return "画布尺寸超限" }
        return "\(image.width) × \(image.height) px"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack {
                Picker("截图样式", selection: $documentStyle) {
                    Text("原图").tag(false)
                    Text("文档样式").tag(true)
                }.pickerStyle(.segmented).fixedSize()
                Spacer()
                Text(pixels).font(.callout.monospacedDigit()).foregroundStyle(.secondary)
            }
            GeometryReader { geometry in
                ZStack {
                    RoundedRectangle(cornerRadius: 10).fill(.quaternary)
                    if let preview = currentPreview {
                        Image(decorative: preview, scale: 1).resizable().scaledToFit().padding(12)
                    } else if rendering != nil { ProgressView().controlSize(.small) } else { Text("无法生成此尺寸的预览").foregroundStyle(.secondary) }
                }.frame(width: geometry.size.width, height: geometry.size.height)
            }.frame(minHeight: 110).accessibilityLabel("截图背景预览")
            if documentStyle {
                palettePicker
                Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 8) {
                    GridRow {
                        Picker("画布", selection: $style.widescreen) {
                            Text("随图像").tag(false)
                            Text("16:9").tag(true)
                        }.fixedSize()
                        Toggle("阴影", isOn: $style.shadow)
                    }
                    GridRow {
                        Stepper("留白 \(style.shadow ? max(24, style.padding) : style.padding) px",
                                value: $style.padding, in: (style.shadow ? 24 : 0)...256, step: 4)
                        Stepper("圆角 \(style.cornerRadius) px", value: $style.cornerRadius, in: 0...48, step: 2)
                    }
                }
            }
            HStack {
                if !status.isEmpty { Text(status).font(.callout).foregroundStyle(.secondary) }
                Spacer()
                Button("另存") { output(.file) }.disabled(currentPreview == nil)
                Button("复制") { output(.clipboard) }.buttonStyle(.borderedProminent).disabled(currentPreview == nil)
            }
        }
        .padding(18)
        .disabled(exporting != nil)
        .onAppear { refreshPreview() }
        .onDisappear { rendering?.cancel(); exporting?.cancel() }
        .xtoolsOnChange(of: ObjectIdentifier(image)) { _, _ in exporting?.cancel(); exporting = nil; refreshPreview() }
        .xtoolsOnChange(of: style) { _, _ in refreshPreview() }
        .xtoolsOnChange(of: style.shadow) { _, enabled in
            if enabled { style.padding = max(24, style.padding) }
        }
        .xtoolsOnChange(of: documentStyle) { _, _ in refreshPreview() }
    }

    private var palettePicker: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("底色").font(.caption.weight(.medium)).foregroundStyle(.secondary)
            HStack(spacing: 6) {
                ForEach(CaptureBackgroundColor.allCases) { option in
                    let selected = option == style.palette
                    Button { style.palette = option } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            RoundedRectangle(cornerRadius: 6).fill(Color(cgColor: option.color))
                                .overlay {
                                    RoundedRectangle(cornerRadius: 6).strokeBorder(.primary.opacity(0.12))
                                }
                                .overlay(alignment: .topTrailing) {
                                    if selected {
                                        Image(systemName: "checkmark")
                                            .font(.system(size: 11, weight: .bold))
                                            .foregroundStyle(option == .graphite ? Color.white : .black)
                                            .padding(6)
                                    }
                                }
                                .frame(height: 25)
                            Text(option.label).font(.caption2).lineLimit(1)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(4)
                        .background(.primary.opacity(selected ? 0.07 : 0), in: RoundedRectangle(cornerRadius: 8))
                        .overlay {
                            RoundedRectangle(cornerRadius: 8)
                                .strokeBorder(selected ? Color.accentColor : .clear, lineWidth: 1.5)
                        }
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(option.label)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
        }
    }

    private func refreshPreview() {
        rendering?.cancel()
        status = ""
        rendering = Task { [image, style, layout, documentStyle] in
            let output = try? await CaptureWorker.shared.run {
                if documentStyle {
                    guard let layout else { throw AreaCaptureError.largeImage }
                    return try layout.compose(image, style: style, maxSide: 900)
                }
                return try CaptureRaster.preview(image, maxSide: 900)
            }
            guard !Task.isCancelled else { return }
            preview = output.map { (image, $0) }
            rendering = nil
        }
    }

    private func output(_ destination: CaptureDestination) {
        guard exporting == nil else { return }
        status = "正在生成…"
        exporting = Task { [image, style, layout, documentStyle] in
            defer { if !Task.isCancelled { exporting = nil } }
            do {
                let result = try await CaptureWorker.shared.run {
                    guard documentStyle else { return image }
                    guard let layout else { throw AreaCaptureError.largeImage }
                    return try layout.compose(image, style: style)
                }
                try Task.checkCancellation()
                guard source.image === image else { throw CancellationError() }
                try await deliver(result, destination)
                status = destination == .file ? "已存入截图目录" : "已复制到剪贴板"
            } catch { if !Task.isCancelled { status = error.localizedDescription } }
        }
    }
}
