import AppKit
import SwiftUI

struct CaptureBackgroundStyle: Equatable {
    var padding = 24
    var cornerRadius = 12
    var shadow = true
    var widescreen = false
    var color = CGColor(srgbRed: 0.91, green: 0.93, blue: 0.97, alpha: 1)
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
        ctx.setFillColor(style.color)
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

struct CaptureBackgroundView: View {
    let image: CGImage
    let deliver: (CGImage, CaptureDestination) throws -> Void
    @State private var documentStyle = true
    @State private var style = CaptureBackgroundStyle()
    @State private var fill = Color(red: 0.91, green: 0.93, blue: 0.97)
    @State private var preview: CGImage?
    @State private var status = ""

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
                    if let preview {
                        Image(decorative: preview, scale: 1).resizable().scaledToFit().padding(12)
                    } else { Text("无法生成此尺寸的预览").foregroundStyle(.secondary) }
                }.frame(width: geometry.size.width, height: geometry.size.height)
            }.frame(minHeight: 110).accessibilityLabel("截图背景预览")
            if documentStyle {
                Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 8) {
                    GridRow {
                        ColorPicker("底色", selection: $fill, supportsOpacity: false)
                        Picker("画布", selection: $style.widescreen) {
                            Text("随图像").tag(false)
                            Text("16:9").tag(true)
                        }.fixedSize()
                    }
                    GridRow {
                        Stepper("留白 \(style.shadow ? max(24, style.padding) : style.padding) px",
                                value: $style.padding, in: (style.shadow ? 24 : 0)...256, step: 4)
                        Stepper("圆角 \(style.cornerRadius) px", value: $style.cornerRadius, in: 0...48, step: 2)
                    }
                    GridRow { Toggle("阴影", isOn: $style.shadow) }
                }
            }
            HStack {
                if !status.isEmpty { Text(status).font(.callout).foregroundStyle(.secondary) }
                Spacer()
                Button("另存") { output(.file) }.disabled(preview == nil)
                Button("复制") { output(.clipboard) }.buttonStyle(.borderedProminent).disabled(preview == nil)
            }
        }
        .padding(18)
        .onAppear { refreshPreview() }
        .onChange(of: fill) { _, color in
            if let color = NSColor(color).usingColorSpace(.sRGB) { style.color = color.cgColor }
        }
        .onChange(of: style) { _, _ in refreshPreview() }
        .onChange(of: style.shadow) { _, enabled in
            if enabled { style.padding = max(24, style.padding) }
        }
        .onChange(of: documentStyle) { _, _ in refreshPreview() }
    }

    private func refreshPreview() {
        if documentStyle { preview = try? layout?.compose(image, style: style, maxSide: 900) }
        else { preview = try? CaptureRaster.preview(image, maxSide: 900) }
        status = ""
    }

    private func output(_ destination: CaptureDestination) {
        do {
            let result: CGImage
            if documentStyle {
                guard let layout else { throw AreaCaptureError.largeImage }
                result = try layout.compose(image, style: style)
            } else { result = image }
            try deliver(result, destination)
            status = destination == .file ? "已存入截图目录" : "已复制到剪贴板"
        } catch { status = error.localizedDescription }
    }
}
