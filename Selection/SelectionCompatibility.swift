import AppKit
import SwiftUI

enum SelectionSurface: String, CaseIterable, Codable, Identifiable {
    case textEdit, safariPage, safariForm, chromePage, code
    var id: Self { self }
    var title: String {
        switch self {
        case .textEdit: "TextEdit 文稿"
        case .safariPage: "Safari 网页正文"
        case .safariForm: "Safari 网页输入框"
        case .chromePage: "Chrome 网页正文"
        case .code: "Visual Studio Code 编辑器"
        }
    }
    var bundleID: String {
        switch self {
        case .textEdit: "com.apple.TextEdit"
        case .safariPage, .safariForm: "com.apple.Safari"
        case .chromePage: "com.google.Chrome"
        case .code: "com.microsoft.VSCode"
        }
    }
    var isWeb: Bool { self == .safariPage || self == .safariForm || self == .chromePage }
}

/// Maintains only synthetic test values. The result record contains counts and versions.
final class SelectionCompatibility: ObservableObject {
    static let shared = SelectionCompatibility()
    struct Sample {
        var id = UUID()
        let surface: SelectionSurface
        let appVersion: String
        private(set) var seen = Set<Int>()
        private(set) var copied = Set<Int>()
        var copyRejections = 0
        func token(_ n: Int) -> String { "XTools" + String(id.uuidString.prefix(8)) + String(format: "%02d", n) }
        func index(_ text: String) -> Int? {
            guard text.utf8.count == 16, let i = Int(text.suffix(2)), (1...20).contains(i), token(i) == text else { return nil }
            return i
        }
        mutating func mark(_ index: Int, copied validCopy: Bool) {
            seen.insert(index)
            if validCopy { copied.insert(index) }
        }
        var content: String {
            let rows = (1...20).map(token)
            guard surface.isWeb else { return rows.joined(separator: "\n\n") }
            let body = rows.map {
                surface == .safariForm ? "<p><textarea readonly>\($0)</textarea></p>" : "<p>\($0)</p>"
            }.joined()
            return "<!doctype html><html lang=\"zh-CN\"><meta charset=\"utf-8\"><title>XTools 划词测试</title><style>body{font:18px/1.4 system-ui;margin:2em auto;width:24em}textarea{font:inherit}</style><h1>XTools 划词测试</h1>\(body)</html>"
        }
    }
    struct Record: Codable {
        let date: Date
        let seen: Int
        let copied: Int
        let copyRejections: Int?
        let targetVersion: String
        let systemVersion: String
        let build: String
    }

    @Published private(set) var active: Sample?
    @Published private(set) var records: [String: Record]
    @Published private(set) var message = ""
    private let prefs: UserDefaults
    private var expiry: Timer?
    private var board: NSPasteboard?
    private var directory: URL?
    private static let key = "selection.compatibility.v1"

    init(prefs: UserDefaults = .standard) {
        self.prefs = prefs
        records = prefs.data(forKey: Self.key).flatMap { try? JSONDecoder().decode([String: Record].self, from: $0) } ?? [:]
    }

    func start(_ surface: SelectionSurface) {
        guard active == nil else { return }
        guard prefs.bool(forKey: "selection.enabled"), AXIsProcessTrusted() else {
            message = "先启用划词复制并允许辅助功能，再开始验证。"; return
        }
        guard let application = NSWorkspace.shared.urlForApplication(withBundleIdentifier: surface.bundleID) else {
            message = "这台 Mac 上未找到 \(surface.title)。"; return
        }
        let appVersion = Bundle(url: application)?.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "版本未知"
        let run = Sample(surface: surface, appVersion: appVersion)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("xtools-selection-" + run.id.uuidString)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions:0o700])
            let url = folder.appendingPathComponent("XTools-划词验证." + (surface.isWeb ? "html" : "txt"))
            try run.content.write(to: url, atomically: true, encoding: .utf8)
            directory = folder
            active = run
            board = NSPasteboard.withUniqueName()
            message = ""
            expiry = Timer.scheduledTimer(withTimeInterval: 900, repeats: false) { [weak self] _ in
                self?.cancel(); self?.message = "验证已超时，可以重新开始。"
            }
            NSWorkspace.shared.open([url], withApplicationAt: application, configuration: .init()) { [weak self] _, error in
                guard let error else { return }
                DispatchQueue.main.async {
                    guard self?.active?.id == run.id else { return }
                    self?.cancel(); self?.message = error.localizedDescription
                }
            }
        } catch {
            try? FileManager.default.removeItem(at: folder)
            message = error.localizedDescription
        }
    }

    /// The ordinary AX reader still verifies source, focus and selection before this method.
    func receive(_ text: String, bundle: String?, copy: ((NSPasteboard) -> Void)? = nil) -> Bool {
        guard var run = active, run.surface.bundleID == bundle, let i = run.index(text), let board else { return false }
        var matched = false
        if let copy {
            board.clearContents()
            copy(board)
            matched = board.string(forType: .string) == text
        }
        let rejected = copy != nil && !matched
        if !run.seen.contains(i) || (matched && !run.copied.contains(i)) || rejected {
            run.mark(i, copied: matched)
            if rejected { run.copyRejections += 1 }
            active = run
        }
        return true
    }

    func recheckFailed(in id: UUID) {
        if active?.id == id { active?.copyRejections += 1 }
    }

    func finish() {
        guard let run = active else { return }
        records[run.surface.rawValue] = Record(date: Date(), seen: run.seen.count, copied: run.copied.count,
            copyRejections: run.copyRejections, targetVersion: run.appVersion, systemVersion: ProcessInfo.processInfo.operatingSystemVersionString,
            build: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "开发版")
        if let data = try? JSONEncoder().encode(records) { prefs.set(data, forKey: Self.key) }
        cancel()
        message = "本轮结果已保存。"
    }

    func cancel() {
        expiry?.invalidate()
        expiry = nil
        board?.releaseGlobally()
        board = nil
        active = nil
        if let directory { try? FileManager.default.removeItem(at: directory) }
        directory = nil
    }
}

struct SelectionCompatibilityView: View {
    @ObservedObject private var check = SelectionCompatibility.shared
    @State private var surface: SelectionSurface = .textEdit
    var body: some View {
        DisclosureGroup("真实应用兼容性验证") {
            VStack(alignment: .leading, spacing: 9) {
                ForEach(SelectionSurface.allCases) { target in
                    HStack {
                        Text(target.title); Spacer()
                        if let record = check.records[target.rawValue] {
                            Text("最近验证 \(record.copied)/20").monospacedDigit()
                                .help("\(record.targetVersion) · \(record.systemVersion) · XTools \(record.build) · \(record.date.formatted())；观察到选区 \(record.seen)/20，复核失败 \(record.copyRejections ?? 0) 次")
                        } else { Text("待本机验证").foregroundStyle(.secondary) }
                    }.font(.callout)
                }
                Divider()
                if let run = check.active {
                    Text("\(run.surface.title) · 已识别 \(run.seen.count)/20 · 复制匹配 \(run.copied.count)/20 · 复核失败 \(run.copyRejections)").monospacedDigit()
                    Text("在测试文档中选中一个完整编号，点「验证复制」。验证板会检查复制结果。记录或放弃本轮后，即可恢复日常划词复制。")
                        .font(.caption).foregroundStyle(.secondary)
                    HStack {
                        Button("记录本轮结果") { check.finish() }
                        Button("放弃本轮") { check.cancel() }
                    }
                } else {
                    Picker("测试位置", selection: $surface) {
                        ForEach(SelectionSurface.allCases) { Text($0.title).tag($0) }
                    }
                    Text("所选应用会打开含 20 条样本的临时文档。验证结果写入专用剪贴板，每个编号计一次。")
                        .font(.caption).foregroundStyle(.secondary)
                    Button("打开测试文档并验证") { check.start(surface) }
                }
                if !check.message.isEmpty { Text(check.message).font(.callout).foregroundStyle(.secondary) }
            }.padding(.top, 10)
        }
    }
}
