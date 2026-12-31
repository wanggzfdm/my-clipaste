import AppKit
import Foundation

/// 管理图片编辑流程：拷贝原图到临时目录 → 系统 Preview.app Markup → 监听保存 → 回调 ViewModel 创建新记录。
/// ⚠️ 架构红线：绝不修改原图，编辑结果作为全新剪贴板记录入库。
@MainActor
final class ImageEditWindowManager {
    static let shared = ImageEditWindowManager()

    /// 当前正在编辑的会话 [originalItem.id: EditSession]
    private var activeSessions: [UUID: EditSession] = [:]

    private init() {}

    struct EditSession {
        let tempURL: URL
        let originalItem: ClipboardItem
        let fileDescriptor: Int32
        let dispatchSource: DispatchSourceFileSystemObject
        /// 原始文件大小与修改时间，用于判断是否真正修改过
        let originalFileSize: UInt64
        let originalModificationDate: Date?
    }

    // MARK: - Public API

    /// 由 ViewModel 调用：准备临时文件并打开系统编辑器
    func openEditor(tempURL: URL, originalItem: ClipboardItem, viewModel: ClipboardViewModel) {
        if let existing = activeSessions.removeValue(forKey: originalItem.id) {
            existing.dispatchSource.cancel()
            try? FileManager.default.removeItem(at: existing.tempURL)
        }

        let attrs = try? FileManager.default.attributesOfItem(atPath: tempURL.path)
        let originalFileSize = (attrs?[.size] as? UInt64) ?? 0
        let originalModificationDate = attrs?[.modificationDate] as? Date

        // 启动文件监控（监听 Preview.app 写入/原子替换）
        let fd = open(tempURL.path, O_EVTONLY)
        guard fd >= 0 else {
            try? FileManager.default.removeItem(at: tempURL)
            print("❌ [ImageEditWindowManager] 无法打开文件描述符: \(tempURL.path)")
            return
        }

        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd,
            eventMask: [.write, .rename, .delete, .attrib],
            queue: .main
        )

        let itemID = originalItem.id
        let session = EditSession(
            tempURL: tempURL,
            originalItem: originalItem,
            fileDescriptor: fd,
            dispatchSource: source,
            originalFileSize: originalFileSize,
            originalModificationDate: originalModificationDate
        )
        activeSessions[itemID] = session

        source.setEventHandler { [weak self, weak viewModel] in
            guard let self, let viewModel else {
                self?.cancelSession(itemID: itemID)
                return
            }
            self.handleFileChanged(itemID: itemID, viewModel: viewModel)
        }

        source.setCancelHandler {
            close(fd)
        }

        source.resume()

        // 用系统 Preview.app 打开（自带 Markup 编辑）
        NSWorkspace.shared.open(tempURL)
    }

    // MARK: - Private

    private func handleFileChanged(itemID: UUID, viewModel: ClipboardViewModel) {
        guard let session = activeSessions[itemID] else { return }

        guard let attrs = try? FileManager.default.attributesOfItem(atPath: session.tempURL.path),
              let newSize = attrs[.size] as? UInt64,
              newSize > 0 else {
            return
        }
        let newModDate = attrs[.modificationDate] as? Date
        let sizeChanged = newSize != session.originalFileSize
        let modDateChanged = newModDate != nil && newModDate != session.originalModificationDate
        guard sizeChanged || modDateChanged else {
            return
        }

        // 防止重复触发：文件写入可能产生多次事件，取消监听后再处理
        session.dispatchSource.cancel()
        activeSessions.removeValue(forKey: itemID)

        let tempURL = session.tempURL
        let originalItem = session.originalItem
        // 延迟读取，等 Preview.app 完成写入
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak viewModel] in
            guard let viewModel else {
                try? FileManager.default.removeItem(at: tempURL)
                return
            }
            viewModel.saveEditedImage(tempURL: tempURL, originalItem: originalItem)
        }
    }

    private func cancelSession(itemID: UUID) {
        guard let session = activeSessions.removeValue(forKey: itemID) else { return }
        session.dispatchSource.cancel()
        try? FileManager.default.removeItem(at: session.tempURL)
    }

    /// 清理超过 24 小时的遗留临时编辑/分享图片文件
    nonisolated static func cleanupStaleTemporaryFiles(olderThan maxAge: TimeInterval = 24 * 60 * 60) {
        let fileManager = FileManager.default
        let tempRoot = fileManager.temporaryDirectory
        let directories = [
            tempRoot.appendingPathComponent("clipaste_image_edit", isDirectory: true),
            tempRoot.appendingPathComponent("clipaste-share", isDirectory: true)
        ]
        let cutoff = Date().addingTimeInterval(-maxAge)

        for directory in directories {
            guard let entries = try? fileManager.contentsOfDirectory(
                at: directory,
                includingPropertiesForKeys: [.contentModificationDateKey],
                options: [.skipsHiddenFiles]
            ) else {
                continue
            }
            for fileURL in entries {
                let modifiedAt = (try? fileURL.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
                if let modifiedAt, modifiedAt < cutoff {
                    try? fileManager.removeItem(at: fileURL)
                }
            }
        }
    }

    /// 清理所有活跃会话与临时文件（App 退出时调用）
    func cleanup() {
        for (_, session) in activeSessions {
            session.dispatchSource.cancel()
            try? FileManager.default.removeItem(at: session.tempURL)
        }
        activeSessions.removeAll()
    }
}
