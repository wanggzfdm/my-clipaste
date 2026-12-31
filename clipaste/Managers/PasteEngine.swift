import AppKit
import ApplicationServices
import Foundation
import ImageIO
import UniformTypeIdentifiers

@MainActor
final class PasteEngine {
    static let shared = PasteEngine()
    static let postHidePasteDelay: Duration = .milliseconds(60)

    private let pasteboard = NSPasteboard.general
    private let vKeyCode: CGKeyCode = 0x09

    private init() {}

    func checkAccessibilityPermissions() -> Bool {
        let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
        return AXIsProcessTrustedWithOptions(options)
    }

    func writeToPasteboard(record: ClipboardPasteRecord, preferPlainText: Bool = false) async -> Bool {
        guard let payload = await Self.makePastePayload(
            recordID: record.id,
            typeRawValue: record.typeRawValue,
            plainText: record.plainText,
            rtfData: record.rtfData,
            richTextArchiveData: record.richTextArchiveData,
            preferPlainText: preferPlainText
        ) else { return false }

        ClipboardMonitor.shared.isIgnoredNextChange = true
        pasteboard.clearContents()
        return write(payload: payload)
    }

    /// 仅将纯文本写入系统剪贴板（抹除一切格式）
    func writePlainTextToPasteboard(text: String) {
        ClipboardMonitor.shared.isIgnoredNextChange = true
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
    }

    func simulateCommandV() {
        postPasteKeystroke()
    }

    func paste(record: ClipboardPasteRecord) async {
        guard checkAccessibilityPermissions() else { return }
        guard await writeToPasteboard(record: record) else { return }
        ClipboardPanelManager.shared.hidePanel()
        try? await Task.sleep(for: Self.postHidePasteDelay)
        simulateCommandV()
    }

    private func write(payload: PastePayload) -> Bool {
        switch payload {
        case let .text(text, richTextArchive):
            return writeTextPayload(text: text, richTextArchive: richTextArchive)
        case let .fileURL(url):
            return pasteboard.writeObjects([url as NSURL])
        case let .image(data, format):
            return pasteboard.setData(data, forType: format.pasteboardType)
        }
    }

    private func postPasteKeystroke() {
        let source = CGEventSource(stateID: .hidSystemState)
        let keyDown = CGEvent(keyboardEventSource: source, virtualKey: vKeyCode, keyDown: true)
        keyDown?.flags = .maskCommand
        let keyUp = CGEvent(keyboardEventSource: source, virtualKey: vKeyCode, keyDown: false)
        keyUp?.flags = .maskCommand

        keyDown?.post(tap: .cghidEventTap)
        keyUp?.post(tap: .cghidEventTap)
    }

    nonisolated
    private static func makePastePayload(
        recordID: UUID,
        typeRawValue: String,
        plainText: String?,
        rtfData: Data?,
        richTextArchiveData: Data?,
        preferPlainText: Bool
    ) async -> PastePayload? {
        guard let contentType = ClipboardContentType(rawValue: typeRawValue) else { return nil }

        switch contentType {
        case .text, .color, .link, .code:
            guard let plainText, !plainText.isEmpty else { return nil }
            let richTextArchive: ClipboardRichTextArchive? = {
                guard preferPlainText == false else {
                    return nil
                }

                if let decodedArchive = ClipboardRichTextArchive.decode(from: richTextArchiveData) {
                    return decodedArchive
                }

                guard let rtfData else {
                    return nil
                }

                return ClipboardRichTextArchive.fromRTFData(rtfData)
            }()
            return .text(plainText, richTextArchive)
        case .fileURL:
            guard let plainText, !plainText.isEmpty else { return nil }

            if let url = URL(string: plainText), url.isFileURL {
                return .fileURL(url)
            }

            return .fileURL(URL(fileURLWithPath: plainText))
        case .image:
            let imageData = await StorageManager.shared.loadImageData(id: recordID)
            let resolvedData: Data?
            if let imageData {
                resolvedData = imageData
            } else {
                resolvedData = await StorageManager.shared.loadPreviewImageData(id: recordID)
            }

            guard let data = resolvedData else {
                return nil
            }

            return makeImagePastePayload(from: data)
        }
    }

    nonisolated
    private static func makeImagePastePayload(from data: Data) -> PastePayload? {
        let detectedType: UTType? = {
            guard let source = CGImageSourceCreateWithData(data as CFData, nil),
                  let typeIdentifier = CGImageSourceGetType(source) as String? else {
                return nil
            }
            return UTType(typeIdentifier)
        }()

        if let detectedType {
            if detectedType.conforms(to: .png) {
                return .image(data, .png)
            }
            if detectedType.conforms(to: .jpeg) {
                return .image(data, .jpeg)
            }
            if detectedType.conforms(to: .tiff) {
                return .image(data, .tiff)
            }
            if detectedType.conforms(to: .gif) {
                return .image(data, .gif)
            }
        } else if data.starts(with: [0x89, 0x50, 0x4E, 0x47]) {
            return .image(data, .png)
        }

        // HEIC/WebP/BMP 等格式转码为标准 PNG，避免错误标记为 public.tiff 导致目标应用无法粘贴。
        if let source = CGImageSourceCreateWithData(data as CFData, nil),
           let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil) {
            let outputData = NSMutableData()
            if let destination = CGImageDestinationCreateWithData(outputData, UTType.png.identifier as CFString, 1, nil) {
                CGImageDestinationAddImage(destination, cgImage, nil)
                if CGImageDestinationFinalize(destination) {
                    return .image(outputData as Data, .png)
                }
            }
        }

        return .image(data, .tiff)
    }

    private func writeTextPayload(text: String, richTextArchive: ClipboardRichTextArchive?) -> Bool {
        let declaredTypes = (richTextArchive?.orderedPasteboardTypes ?? []) + [.string]
        pasteboard.declareTypes(declaredTypes, owner: nil)

        var didWrite = false

        if let richTextArchive {
            for representation in richTextArchive.representations {
                didWrite = pasteboard.setData(
                    representation.data,
                    forType: representation.pasteboardType
                ) || didWrite
            }
        }

        didWrite = pasteboard.setString(text, forType: .string) || didWrite
        return didWrite
    }

    /// 将图片格式转换后写入系统剪贴板（PNG / TIFF / JPG）
    func convertImageAndCopyToClipboard(item: ClipboardItem, targetFormat: String) {
        guard item.contentType == .image else { return }
        let itemID = item.id

        Task { @MainActor in
            let converted: (data: Data, typeIdentifier: String)? = await Task.detached(priority: .userInitiated) {
                let imageData = await StorageManager.shared.loadImageData(id: itemID)
                let sourceData: Data?
                if let imageData {
                    sourceData = imageData
                } else {
                    sourceData = await StorageManager.shared.loadPreviewImageData(id: itemID)
                }

                guard let sourceData,
                      let source = CGImageSourceCreateWithData(sourceData as CFData, nil),
                      let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
                    return nil
                }

                let outputData = NSMutableData()
                let utType: UTType
                let options: CFDictionary
                switch targetFormat {
                case "TIFF":
                    utType = .tiff
                    options = [:] as CFDictionary
                case "JPG":
                    utType = .jpeg
                    options = [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary
                default:
                    utType = .png
                    options = [:] as CFDictionary
                }

                guard let destination = CGImageDestinationCreateWithData(
                    outputData,
                    utType.identifier as CFString,
                    1,
                    nil
                ) else {
                    return nil
                }
                CGImageDestinationAddImage(destination, cgImage, options)
                guard CGImageDestinationFinalize(destination) else {
                    return nil
                }

                return (outputData as Data, utType.identifier)
            }.value

            guard let converted else { return }
            ClipboardMonitor.shared.isIgnoredNextChange = true
            pasteboard.clearContents()
            pasteboard.setData(converted.data, forType: NSPasteboard.PasteboardType(converted.typeIdentifier))
        }
    }
}

private enum PastePayload: Sendable {
    case text(String, ClipboardRichTextArchive?)
    case fileURL(URL)
    case image(Data, ImageFormat)
}

private enum ImageFormat: Sendable {
    case png
    case jpeg
    case tiff
    case gif

    var pasteboardType: NSPasteboard.PasteboardType {
        switch self {
        case .png:
            return .png
        case .jpeg:
            return NSPasteboard.PasteboardType("public.jpeg")
        case .tiff:
            return .tiff
        case .gif:
            return NSPasteboard.PasteboardType("com.compuserve.gif")
        }
    }
}
