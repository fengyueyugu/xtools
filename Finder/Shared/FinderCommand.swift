import Foundation

struct FinderDocumentTemplate {
    let name: String
    let ext: String
    let text: String?

    init(_ name: String, _ ext: String, _ text: String? = nil) {
        self.name = name
        self.ext = ext
        self.text = text
    }

    func contents(resources: URL? = Bundle.main.resourceURL?.appendingPathComponent("FinderTemplates")) throws -> Data {
        if let text { return Data(text.utf8) }
        guard let resources else { throw FinderError("未找到文档模板目录。") }
        return try Data(contentsOf: resources.appendingPathComponent("blank").appendingPathExtension(ext))
    }
}

enum FinderCommand: String, Codable, CaseIterable, Identifiable {
    case newText, newMarkdown, newRTF, newWord, newExcel, newSlides, newCSV, newJSON, newHTML, newXML, newYAML, newPython, newJavaScript, newSwift
    case copyPaths, copyNames, copyURLs, cut, paste, copyTo, moveTo, terminal, appleTerminal, openInCode, stageForShelf

    var id: String { rawValue }

    var template: FinderDocumentTemplate? {
        switch self {
        case .newText: return .init("纯文本", "txt", "")
        case .newMarkdown: return .init("Markdown", "md", "")
        case .newRTF: return .init("富文本", "rtf", #"{\rtf1\ansi }"#)
        case .newWord: return .init("Word 文档", "docx")
        case .newExcel: return .init("Excel 工作簿", "xlsx")
        case .newSlides: return .init("PowerPoint 演示", "pptx")
        case .newCSV: return .init("CSV 表格", "csv", "")
        case .newJSON: return .init("JSON", "json", "{}\n")
        case .newHTML: return .init("HTML 网页", "html", "<!doctype html>\n<html lang=\"zh-CN\">\n<head><meta charset=\"utf-8\"><title>未命名</title></head>\n<body></body>\n</html>\n")
        case .newXML: return .init("XML", "xml", "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<root/>\n")
        case .newYAML: return .init("YAML", "yaml", "---\n{}\n")
        case .newPython: return .init("Python", "py", "")
        case .newJavaScript: return .init("JavaScript", "js", "")
        case .newSwift: return .init("Swift", "swift", "")
        default: return nil
        }
    }

    var defaultVisible: Bool {
        switch self {
        case .newXML, .newJSON, .newHTML, .newYAML, .newPython, .newJavaScript, .newSwift,
             .copyNames, .copyURLs, .openInCode: return false
        default: return true
        }
    }

    var title: String {
        switch self {
        case .copyPaths: return "复制路径"
        case .copyNames: return "复制文件名"
        case .copyURLs: return "复制文件 URL"
        case .cut: return "剪切"
        case .paste: return "粘贴并移动到此处"
        case .terminal: return "在此打开 iTerm"
        case .appleTerminal: return "在此打开终端"
        case .openInCode: return "用 VS Code 打开"
        case .copyTo: return "复制到…"
        case .moveTo: return "移动到…"
        case .stageForShelf: return "放到暂存架"
        default:
            guard let template else { return rawValue }
            return "\(template.name) (.\(template.ext))"
        }
    }
}
