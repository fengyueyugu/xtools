import SwiftUI

struct FinderTransferHistoryView: View {
    @ObservedObject private var model = FinderIntegration.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Divider()
            Text("本次运行的文件传输").font(.headline)
            if model.receipts.isEmpty {
                Text("使用 Finder 菜单复制或移动文件后，可在这里查看结果。")
                    .foregroundStyle(.secondary).font(.callout)
            }
            ForEach(model.receipts) { receipt in
                Button { model.show(receipt) } label: {
                    HStack {
                        Text(receipt.title)
                        Text(receipt.folder.lastPathComponent).foregroundStyle(.secondary).lineLimit(1)
                        Spacer()
                        Text(model.activeID == receipt.id ? "处理中" : "\(receipt.completedCount)/\(receipt.items.count) 已完成")
                            .foregroundStyle(.secondary)
                        Image(systemName: receipt.issue == nil ? "chevron.right" : "exclamationmark.circle")
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain)
            }
        }
    }
}

struct FinderTransferDetail: View {
    @ObservedObject var model: FinderIntegration
    let receiptID: UUID

    var body: some View {
        if let receipt = model.receipts.first(where: { $0.id == receiptID }) {
            VStack(alignment: .leading, spacing: 12) {
                Text(receipt.title).font(.title2.weight(.semibold))
                Text(receipt.folder.path).textSelection(.enabled).font(.callout).foregroundStyle(.secondary)
                Text(model.activeID == receiptID ? "正在处理文件…" :
                     "已完成 \(receipt.completedCount) 项，未完成 \(receipt.items.count - receipt.completedCount) 项")
                if let issue = receipt.issue, model.activeID != receiptID {
                    Label(issue, systemImage: "exclamationmark.triangle").font(.callout)
                }
                Divider()
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 10) {
                        ForEach(Array(receipt.items.enumerated()), id: \.offset) { _, item in
                            HStack(alignment: .firstTextBaseline) {
                                Text(item.file.url.path).textSelection(.enabled).lineLimit(2)
                                    .truncationMode(.middle).help(item.file.url.path)
                                Spacer()
                                Text(item.status.rawValue).font(.caption)
                            }
                        }
                    }
                }
                if receipt.issue != nil {
                    Button("重试未完成的 \(receipt.remaining.count) 项") { model.retry(receiptID) }
                        .workbenchGlassButton()
                        .disabled(model.activeID != nil)
                }
            }.padding(20).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        } else {
            Text("这次传输已移出最近记录。").padding()
        }
    }
}
