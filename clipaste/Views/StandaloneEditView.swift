import SwiftUI
import AppKit

/// 编辑器特权上下文：通信桥梁类。
/// NSTextView 内部的状态绝不实时回传给 SwiftUI，只有点击保存时才通过闭包一次性提取。
class EditorContext {
    var getRTFData: (() -> Data?)?
    var getPlainText: (() -> String)?
    var applyPlainText: (() -> Void)?
}

struct StandaloneEditView: View {
    let item: ClipboardItem
    var viewModel: ClipboardViewModel
    let windowId: String
    @AppStorage("appLanguage") private var appLanguage: AppLanguage = .auto

    // ⚠️ 物理隔离：不在 State 中持有 NSAttributedString，仅缓存原始 RTF 数据。
    private let fallbackInitialText: NSAttributedString
    @State private var loadedPlainText: String?
    @State private var initialRTFData: Data?
    @State private var didResolveInitialContent = false
    @State private var editorContext = EditorContext()

    init(item: ClipboardItem, viewModel: ClipboardViewModel, windowId: String) {
        self.item = item
        self.viewModel = viewModel
        self.windowId = windowId

        let baseString = item.rawText ?? item.textPreview
        self.fallbackInitialText = NSAttributedString(string: baseString, attributes: [
            .font: NSFont.systemFont(ofSize: 14),
            .foregroundColor: NSColor.textColor
        ])
    }

    var body: some View {
        VStack(spacing: 0) {
            // 顶部操作栏 (对标 PasteNow 右上角)
            HStack {
                Spacer()

                Button(action: {
                    // 转换为纯文本：通过上下文闭包在 NSTextView 内部操作，不回传 SwiftUI
                    editorContext.applyPlainText?()
                }) {
                    VStack(spacing: 4) {
                        Image(systemName: "doc.plaintext")
                            .font(.system(size: 16))
                        Text(LocalizedStringKey("Use Plain Text"))
                            .editActionLabelStyle()
                    }
                    .frame(width: 104)
                }
                .buttonStyle(.plain)
                .foregroundColor(.secondary)

                Button(action: saveAndClose) {
                    VStack(spacing: 4) {
                        Image(systemName: "square.and.arrow.down")
                            .font(.system(size: 16))
                        Text(LocalizedStringKey("Save"))
                            .editActionLabelStyle()
                    }
                    .frame(width: 72)
                }
                .buttonStyle(.plain)
                .foregroundColor(.secondary)
            }
            .padding(.horizontal, 16)
            .padding(.top, 12)
            .padding(.bottom, 8)
            .background(Color(nsColor: .windowBackgroundColor))

            Divider()

            // 富文本编辑器（带原生 Inspector Bar 格式工具栏）
            Group {
                if didResolveInitialContent == false {
                    ProgressView()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    NativeRichTextEditor(initialText: resolvedInitialText, context: editorContext)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
        .frame(minWidth: 500, minHeight: 400)
        .task(id: item.id) {
            await loadInitialContentIfNeeded()
        }
        .environment(\.locale, appLanguage.resolvedLocale)
        // 监听来自 WindowManager 的红绿灯拦截保存事件
        .onReceive(NotificationCenter.default.publisher(for: NSNotification.Name("SaveEdit-\(windowId)"))) { _ in
            saveData()
        }
    }

    private var resolvedInitialText: NSAttributedString {
        if let initialRTFData,
           let attrString = try? NSAttributedString(
               data: initialRTFData,
               options: [.documentType: NSAttributedString.DocumentType.rtf],
               documentAttributes: nil
           ) {
            return attrString
        }

        if let loadedPlainText {
            return NSAttributedString(string: loadedPlainText, attributes: [
                .font: NSFont.systemFont(ofSize: 14),
                .foregroundColor: NSColor.textColor
            ])
        }

        return fallbackInitialText
    }

    private func saveAndClose() {
        saveData()
        EditWindowManager.shared.forceClose(windowId: windowId)
    }

    private func saveData() {
        guard didResolveInitialContent else { return }

        let plainText = editorContext.getPlainText?() ?? ""
        let rtfData = editorContext.getRTFData?()

        // 单次保存调用：同时更新 ViewModel 内存态、失效渲染缓存并串行写入数据库，避免双写竞态。
        viewModel.saveEditedItem(item, newText: plainText, newRTFData: rtfData)
    }

    @MainActor
    private func loadInitialContentIfNeeded() async {
        guard didResolveInitialContent == false else { return }

        defer { didResolveInitialContent = true }

        let fullPlainText = await StorageManager.shared.loadPlainText(id: item.id)
        loadedPlainText = fullPlainText

        guard item.hasRTF,
              let pasteRecord = await StorageManager.shared.loadPasteRecord(id: item.id),
              let rtfData = pasteRecord.rtfData else {
            return
        }

        // 若 RTF 为语法高亮截断预览（长度短于完整纯文本），则优先加载完整纯文本避免保存时截断丢数据。
        let decodedCharacterCount: Int? = await Task.detached(priority: .userInitiated) {
            let decodedRTF = try? NSAttributedString(
                data: rtfData,
                options: [.documentType: NSAttributedString.DocumentType.rtf],
                documentAttributes: nil
            )
            return decodedRTF?.string.count
        }.value
        let fullCount = fullPlainText?.count ?? 0
        if let decodedCharacterCount, decodedCharacterCount >= fullCount {
            initialRTFData = rtfData
        } else if pasteRecord.richTextArchiveData != nil, fullCount == 0 {
            initialRTFData = rtfData
        }
    }
}

private extension Text {
    func editActionLabelStyle() -> some View {
        self
            .font(.system(size: 11))
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            .allowsTightening(true)
    }
}
