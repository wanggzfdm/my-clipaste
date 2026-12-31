import AppKit
import SwiftUI

struct ClipboardPasteCardView: View, Equatable {
    let item: ClipboardItem
    /// 不用 @ObservedObject：由父列表观察 VM 并传入渲染 props，避免任意 @Published 打满可见卡。
    var viewModel: ClipboardViewModel
    var isSelected: Bool = false
    var searchHighlight: String = ""
    var isQuickPasteModifierHeld: Bool = false
    var isAIEnabled: Bool = false
    var quickPasteIndex: Int? = nil
    /// 横滑 fling 时由列表传入，用于抑制 RTF 新任务与次要装饰。
    var isListScrolling: Bool = false
    /// Popover 绑定依赖此 prop：.equatable() 时若不纳入比较，空格预览会卡住直到其它 props 变化。
    var isQuickLookPresented: Bool = false
    var linkDisplayMode: ClipboardLinkDisplayMode = .rich

    static func == (lhs: ClipboardPasteCardView, rhs: ClipboardPasteCardView) -> Bool {
        lhs.item.id == rhs.item.id
            && lhs.item.contentHash == rhs.item.contentHash
            && lhs.item.textPreview == rhs.item.textPreview
            && lhs.item.rawText == rhs.item.rawText
            && lhs.item.linkTitle == rhs.item.linkTitle
            && lhs.item.timestamp == rhs.item.timestamp
            && lhs.item.groupIDs == rhs.item.groupIDs
            && lhs.item.isPinned == rhs.item.isPinned
            && lhs.item.customTitle == rhs.item.customTitle
            && lhs.item.hasRTF == rhs.item.hasRTF
            && lhs.isSelected == rhs.isSelected
            && lhs.searchHighlight == rhs.searchHighlight
            && lhs.isQuickPasteModifierHeld == rhs.isQuickPasteModifierHeld
            && lhs.isAIEnabled == rhs.isAIEnabled
            && lhs.quickPasteIndex == rhs.quickPasteIndex
            && lhs.isListScrolling == rhs.isListScrolling
            && lhs.isQuickLookPresented == rhs.isQuickLookPresented
            && lhs.linkDisplayMode == rhs.linkDisplayMode
    }
    
    @Environment(ScreenPinViewModel.self) private var screenPinViewModel
    @Environment(\.shouldDisableAnimations) private var shouldDisableAnimations
    @Environment(\.colorScheme) private var colorScheme

    @State private var isHovered = false
    @State private var isMenuTracking = false
    @State private var richPreviewText: AttributedString?
    @AppStorage("appAccentColor") private var appAccentColor: AppAccentColor = .defaultValue

    private var isScreenPinDragActive: Bool {
        screenPinViewModel.isEnabled && item.isScreenPinEligible
    }

    private var previewText: String {
        if let preview = item.previewText, !preview.isEmpty { return preview }
        return item.textPreview.isEmpty ? String(localized: "(Empty)") : item.textPreview
    }

    private var quickPasteNumber: Int? {
        quickPasteIndex.map { $0 + 1 }
    }

    private var showsQuickPasteBadge: Bool {
        quickPasteNumber != nil && isQuickPasteModifierHeld
    }

    private var shouldTriggerPreview: Bool {
        false
    }

    private var richTextTaskKey: String {
        "\(item.id.uuidString)-\(item.contentHash)-\(item.hasRTF)-scroll:\(isListScrolling)-search:\(searchHighlight.isEmpty == false)"
    }

    private var headerTextColor: Color {
        // 标题文字与图标块同色系（header 亮色向白混合），更融合。
        item.typeIconChipColor
    }

    private var headerTimestampText: String {
        "\(item.timestamp.dateString) \(item.timestamp.timeString)"
    }

    private var timestampHelpText: String {
        item.timestamp.formatted(
            .dateTime
                .year()
                .month(.wide)
                .day()
                .weekday(.wide)
                .hour()
                .minute()
                .second()
        )
    }

    private var headerHeight: CGFloat {
        Layout.headerHeight
    }

    private enum Layout {
        static let baseCardSize: CGFloat = 224
        static let cardSize = baseCardSize
        static let cardHeight: CGFloat = 248
        /// Match on-screen card content; 2x retina headroom without over-decoding.
        static let thumbnailMaxPixelSize: Int = 320
        static let headerHeight: CGFloat = 44
        static let appIconSize: CGFloat = 42
    }


    private var chrome: PanelChromeTokens {
        PanelChromeTokens(.paste)
    }

    private var cardCornerRadius: CGFloat {
        chrome.cardCornerRadius
    }

    private var sourceAccentColor: Color {
        ClipboardCardSourcePalette.color(
            storedHex: nil,
            image: resolvedAppIcon,
            fallback: appAccentColor.color
        )
    }

    private var cardSurfaceColor: Color {
        Color(.sRGB, white: 0.075, opacity: 0.96)
    }

    private var headerSurfaceColor: Color {
        item.typeHeaderColor
    }

    private var headerGradientTop: Color {
        item.typeHeaderGradient.top
    }

    private var headerGradientBottom: Color {
        item.typeHeaderGradient.bottom
    }

    private var headerHighlightColor: Color {
        Color.white.opacity(colorScheme == .dark ? 0.08 : 0.12)
    }

    private var headerDepthColor: Color {
        Color.black.opacity(colorScheme == .dark ? 0.04 : 0.035)
    }

    private var primaryContentTextColor: Color {
        colorScheme == .dark ? Color.white.opacity(0.94) : Color.primary.opacity(0.9)
    }

    private var cardBorderColor: Color {
        if isSelected {
            return Color(nsColor: .systemBlue).opacity(chrome.cardSelectedBorderOpacity)
        }
        return Color.primary.opacity(isHovered ? chrome.cardHoverBorderOpacity : chrome.cardIdleBorderOpacity)
    }

    private var cardShadowColor: Color {
        isSelected
            ? Color(nsColor: .systemBlue).opacity(chrome.cardSelectedShadowOpacity)
            : Color.black.opacity(chrome.cardIdleShadowOpacity)
    }

    private var resolvedAppIcon: NSImage? {
        if let icon = item.appIcon {
            return icon
        }

        guard let bundleIdentifier = item.sourceBundleIdentifier else {
            return nil
        }

        return AppIconManager.shared.getIcon(for: bundleIdentifier)
    }

    // MARK: - Body
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            cardHeader

            contentBody
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(.horizontal, 12)
                .padding(.top, 8)
                .padding(.bottom, 10)
        }
        .frame(width: Layout.cardSize, height: Layout.cardHeight)
        // 毛玻璃只由面板容器提供；逐卡片 NSVisualEffectView 会在横向滚动时放大 GPU 成本。
        .background {
            LiquidGlassSurface(cornerRadius: cardCornerRadius, isSelected: isSelected)
        }
        .clipShape(.rect(cornerRadius: cardCornerRadius, style: .continuous))
        .shadow(
            color: isSelected ? Color.accentColor.opacity(0.22) : Color.black.opacity(0.10),
            radius: isSelected ? 12 : 8,
            x: 0,
            y: isSelected ? 5 : 3
        )
        .animation(nil, value: showsQuickPasteBadge)
        .background {
            if let quickPasteIndex {
                QuickPasteShortcutHost(
                    shortcutIndex: quickPasteIndex,
                    modifierKey: viewModel.quickPasteModifier,
                    plainTextModifierKey: viewModel.plainTextModifier
                ) {
                    viewModel.pasteToActiveApp(item: item)
                } plainTextAction: {
                    viewModel.pasteAsPlainText(item: item)
                }
            }
        }
        .overlay(alignment: .bottomTrailing) {
            bottomAccessory
        }
        // 分享锚点：用 background 捕获 NSView + onChange 触发分享
        .modifier(OptionalShareModifier(item: item, viewModel: viewModel))
        .task(id: richTextTaskKey) {
            await refreshRichPreviewText()
        }
        .clipboardContextMenu(for: item, viewModel: viewModel)
        .freezingHoverWhileMenuTracking(isMenuTracking: $isMenuTracking) { hovering in
            // 滚动中卡片从光标下滑过会连续触发 enter/exit,此时更新 isHovered
            // 只会造成边框重绘;滚动结束后的下一次鼠标移动会恢复正确 hover 态。
            guard !shouldDisableAnimations else { return }
            withAnimation(.spring(response: 0.25, dampingFraction: 0.9, blendDuration: 0.1)) {
                isHovered = hovering
            }
        }
        .onDrag {
            viewModel.draggedItemId = item.id
            return item.universalDragProvider
        } preview: {
            ClipboardDragPreview(item: item)
        }
        .overlay(alignment: .topTrailing) {
            ScreenPinIconDragTarget(isActive: isScreenPinDragActive) { screenPoint in
                screenPinViewModel.createPin(for: item, at: screenPoint)
            }
            .frame(width: Layout.headerHeight + 2, height: Layout.headerHeight + 2)
            .padding(.trailing, -2)
        }

        .popover(
            isPresented: Binding(
                get: { isQuickLookPresented },
                set: { isPresented in
                    if !isPresented, viewModel.quickLookItem?.id == item.id {
                        viewModel.dismissQuickLook()
                    }
                }
            ),
            attachmentAnchor: .rect(.bounds),
            arrowEdge: .top
        ) {
            ClipboardQuickLookView(item: item, viewModel: viewModel)
                .frame(minWidth: 360, minHeight: 240)
        }

        .modifier(ClipboardCardActionModifier(item: item, viewModel: viewModel))
    }

    private var cardHeader: some View {
        ZStack(alignment: .topTrailing) {
            HStack(alignment: .center, spacing: 8) {
                if item.hasCustomTitle, let customTitle = item.trimmedCustomTitle {
                    Text(verbatim: customTitle)
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(headerTextColor)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .minimumScaleFactor(0.72)
                } else {
                    Text(item.typeBadgeTitle())
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(headerTextColor)
                        .lineLimit(1)
                }

                Spacer(minLength: 0)

                Text(headerTimestampText)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(headerTextColor.opacity(0.76))
                    .lineLimit(1)
            }
            .padding(.leading, 14)
            .padding(.trailing, 64)
            .frame(height: headerHeight)
            .background {
                LinearGradient(
                    colors: [headerGradientTop, headerGradientBottom],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
            }
            .help(timestampHelpText)

            // Paste 效果：无底块，应用图标本体直接嵌在 header 右侧，
            // 尺寸撑满 header 高度、右缘贴卡片边，右上角由卡片圆角裁切。
            AppIconView(appBundleID: item.sourceBundleIdentifier, size: Layout.appIconSize)
                // macOS 应用图标画布自带透明边距，适度放大让可见图标撑满 header。
                .scaleEffect(1.15)
                .frame(width: Layout.headerHeight + 2, height: Layout.headerHeight + 2)
                .padding(.trailing, -2)
        }
        .frame(height: headerHeight)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(Color.black.opacity(colorScheme == .dark ? 0.10 : 0.08))
                .frame(height: 0.5)
        }
        // Custom title is now shown in cardHeader, no need for overlay
        
    }

    @ViewBuilder
    private var bottomAccessory: some View {
        if let quickPasteNumber, showsQuickPasteBadge {
            QuickPasteShortcutBadge(
                modifierKey: viewModel.quickPasteModifier,
                number: quickPasteNumber,
                color: .secondary
            )
            .padding(.trailing, 12)
            .padding(.bottom, 12)
            .transition(.opacity)
        } else if showsAIShortcut {
            let aiSnapshot = AIMenuSnapshot.make(item: item, settings: viewModel.aiSettingsViewModel)
            ClipboardAIActionMenuSnapshot(
                snapshot: aiSnapshot,
                onRunSkill: { skill in
                    viewModel.runAISkill(skill, for: item)
                },
                onOpenSettings: {
                    NotificationCenter.default.post(name: .openSettingsIntent, object: nil)
                }
            ) {
                HStack(spacing: -4) {
                    Image(systemName: "sparkles")
                        .font(.system(size: 9, weight: .medium))

                    Text("AI")
                        .font(.system(size: 10, weight: .semibold))
                }
                .foregroundStyle(Color(nsColor: .systemGray))
                .padding(.horizontal, 4)
                .frame(height: 22)
                .background(Color(nsColor: .controlBackgroundColor).opacity(0.92), in: Capsule())
                .overlay {
                    Capsule()
                        .stroke(Color.black.opacity(0.10), lineWidth: 0.5)
                }
                .contentShape(Capsule())
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help(Text("AI 功能"))
            .padding(.trailing, 12)
            .padding(.bottom, 12)
            .transition(.opacity.combined(with: .scale(scale: 0.96)))
        }
    }

    // MARK: - Content Body

    @ViewBuilder
    private var contentBody: some View {
        if item.contentType == .fileURL, let fileURL = item.resolvedFileURL {
            let displayPath = item.fileDisplayPath ?? fileURL.path

            if item.fileRepresentsImage {
                ZStack {
                    ClipboardCardCheckerboardBackground()
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))

                    ClipboardFileThumbnailView(fileURL: fileURL, maxPixelSize: Layout.thumbnailMaxPixelSize) {
                        Image(nsImage: NSWorkspace.shared.icon(forFile: displayPath))
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                            .frame(width: 64, height: 64)
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                // ── 文件类型：系统原生图标 + 文件名 + 路径 ──────────────────
                VStack(spacing: 8) {
                    Image(nsImage: NSWorkspace.shared.icon(forFile: displayPath))
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(width: 64, height: 64)
                    VStack(spacing: 2) {
                        Text(item.fileDisplayName ?? (displayPath as NSString).lastPathComponent)
                            .font(.system(size: 12, weight: .medium))
                            .lineLimit(2)
                            .truncationMode(.middle)
                            .multilineTextAlignment(.center)
                        Text(displayPath)
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                            .truncationMode(.middle)
                            .multilineTextAlignment(.center)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        } else if item.contentType == .image {
            // ── 图片：等比例完整显示，绝不裁切原图 ──────────────────────
            ZStack {
                ClipboardCardCheckerboardBackground()
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))

                ClipboardThumbnailView(itemID: item.id, maxPixelSize: Layout.thumbnailMaxPixelSize) {
                    Group {
                        if item.hasImagePreview || item.hasImageData {
                            ProgressView()
                                .progressViewStyle(.circular)
                                .tint(.secondary)
                        } else {
                            Image(systemName: "photo")
                                .font(.title2)
                                .foregroundStyle(.secondary.opacity(0.8))
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let parsedColor = item.fastParsedColor {
            // ── 颜色块：全卡片沉浸式填充 ──────────────────────────────────
            ZStack {
                parsedColor
                Text(previewText)
                    .font(.system(size: 14, weight: .bold, design: .monospaced))
                    .foregroundColor(parsedColor.isDark ? .white : .black)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        } else if item.isFastLink {
            switch linkDisplayMode {
            case .rich:
                ClipboardLinkPreviewCardView(
                    viewModel: ClipboardLinkPreviewViewModel(item: item),
                    highlight: searchHighlight
                )
            case .plain:
                ClipboardLinkPlainCardView(
                    viewModel: ClipboardLinkPreviewViewModel(item: item),
                    highlight: searchHighlight
                )
            }
        } else {
            // ── 普通文本（含代码）：▄▀ ListRenderEngine 缓存优先
            if let displayedRichPreviewText {
                Text(displayedRichPreviewText)
                    .foregroundStyle(primaryContentTextColor)
                    .lineSpacing(3)
                    .lineLimit(10)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            } else {
                HighlightedText(
                    text: previewText,
                    highlight: searchHighlight,
                    font: .system(size: 13, design: isCodeContent ? .monospaced : .default),
                    foregroundColor: primaryContentTextColor,
                    highlightFont: .system(size: 13, weight: .bold, design: isCodeContent ? .monospaced : .default)
                )
                .lineSpacing(3)
                .lineLimit(10)
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
        }
    }

    // MARK: - Helpers

    private var displayedRichPreviewText: AttributedString? {
        guard searchHighlight.isEmpty else { return nil }
        return richPreviewText ?? ListRenderEngine.shared.cachedText(for: item.id)
    }

    private var isCodeContent: Bool {
        item.contentType == .code
    }

    private var showsAIShortcut: Bool {
        !shouldDisableAnimations
            && !isListScrolling
            && isAIEnabled
            && (isHovered || isSelected)
            && isQuickPasteModifierHeld == false
    }

    @MainActor
    private func refreshRichPreviewText() async {
        guard searchHighlight.isEmpty else {
            richPreviewText = nil
            return
        }

        richPreviewText = ListRenderEngine.shared.cachedText(for: item.id)

        guard richPreviewText == nil else {
            return
        }

        // 滚动中只吃缓存：不发起新的 RTF 读库/排版，避免 fling 打满 IO。
        if shouldDisableAnimations || isListScrolling {
            return
        }

        // Longer settle window while user is flinging the list (Paste-style plain preview first).
        try? await Task.sleep(nanoseconds: 0)
        guard !Task.isCancelled else {
            return
        }
        // 二次确认仍未在滚
        if shouldDisableAnimations || isListScrolling {
            return
        }

        let prepared = await ListRenderEngine.shared.prepareText(for: item)
        guard !Task.isCancelled else { return }
        // 纯文本垫底 → RTF 渲染的分支切换用交叉淡入,避免字体/颜色瞬间跳变。
        if shouldDisableAnimations {
            richPreviewText = prepared
        } else {
            withAnimation(.easeInOut(duration: 0.18)) {
                richPreviewText = prepared
            }
        }
    }
}

// MARK: - Checkerboard Background (for transparent images)

/// 经典灰白棋盘格 — 透明图片可视化底色。
/// 使用预渲染 tile + `.tile` 平铺，避免滚动时逐格 Canvas 重绘。
private struct ClipboardCardCheckerboardBackground: View {
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Image(nsImage: CheckerboardTileCache.image(isDark: colorScheme == .dark))
            .resizable(resizingMode: .tile)
    }
}

private enum CheckerboardTileCache {
    private static let lightKey = "checker-light-v1" as NSString
    private static let darkKey = "checker-dark-v1" as NSString
    private static let cache = NSCache<NSString, NSImage>()
    private static let cellSize: CGFloat = 8
    private static let tileCells = 2

    static func image(isDark: Bool) -> NSImage {
        let key = isDark ? darkKey : lightKey
        if let cached = cache.object(forKey: key) {
            return cached
        }

        let tileSide = cellSize * CGFloat(tileCells)
        let light = isDark
            ? NSColor(calibratedWhite: 0.16, alpha: 0.85)
            : NSColor.white.withAlphaComponent(0.8)
        let dark = isDark
            ? NSColor(calibratedWhite: 0.09, alpha: 0.90)
            : NSColor.gray.withAlphaComponent(0.15)

        let image = NSImage(size: NSSize(width: tileSide, height: tileSide))
        image.lockFocus()
        for row in 0..<tileCells {
            for col in 0..<tileCells {
                let isEven = (row + col) % 2 == 0
                (isEven ? light : dark).setFill()
                NSRect(
                    x: CGFloat(col) * cellSize,
                    y: CGFloat(row) * cellSize,
                    width: cellSize,
                    height: cellSize
                ).fill()
            }
        }
        image.unlockFocus()
        image.isTemplate = false
        cache.setObject(image, forKey: key)
        return image
    }
}

private enum ClipboardCardSourcePalette {
    private static let cache = NSCache<NSString, NSColor>()
    private static let paletteVersion = "paste-palette-v3"

    static func color(storedHex: String?, image: NSImage?, fallback: Color) -> Color {
        let sourceKey = storedHex ?? image.map { String(ObjectIdentifier($0).hashValue) } ?? "fallback"
        let cacheKey = "\(paletteVersion)-\(sourceKey)"

        if let cached = cache.object(forKey: cacheKey as NSString) {
            return Color(nsColor: cached)
        }

        guard let nsColor = resolvedColor(storedHex: storedHex, image: image) else {
            return fallback
        }

        cache.setObject(nsColor, forKey: cacheKey as NSString)
        return Color(nsColor: nsColor)
    }

    private static func resolvedColor(storedHex: String?, image: NSImage?) -> NSColor? {
        if let color = storedHex.flatMap({ parseHexColor($0) }) {
            return normalizedHeaderColor(from: color)
        }

        guard let image,
              let extractedHex = image.dominantColorHex(),
              let color = parseHexColor(extractedHex) else {
            return nil
        }

        return normalizedHeaderColor(from: color)
    }

    private static func parseHexColor(_ hex: String) -> NSColor? {
        let trimmed = hex.trimmingCharacters(in: CharacterSet(charactersIn: "#").union(.whitespacesAndNewlines))
        guard trimmed.count == 6, let value = UInt32(trimmed, radix: 16) else {
            return nil
        }

        return NSColor(
            srgbRed: CGFloat((value >> 16) & 0xFF) / 255,
            green: CGFloat((value >> 8) & 0xFF) / 255,
            blue: CGFloat(value & 0xFF) / 255,
            alpha: 1
        )
    }

    private static func normalizedHeaderColor(from color: NSColor) -> NSColor {
        let srgb = color.usingColorSpace(.sRGB) ?? color
        var hue: CGFloat = 0
        var saturation: CGFloat = 0
        var brightness: CGFloat = 0
        var alpha: CGFloat = 0
        srgb.getHue(&hue, saturation: &saturation, brightness: &brightness, alpha: &alpha)

        if saturation < 0.12 {
            let gray = min(max(brightness, 0.52), 0.62)
            return NSColor(srgbRed: gray, green: gray, blue: gray, alpha: 1)
        }

        let target = targetHSB(forHue: hue, saturation: saturation, brightness: brightness)
        return NSColor(
            hue: hue,
            saturation: target.saturation,
            brightness: target.brightness,
            alpha: 1
        )
    }

    private static func targetHSB(
        forHue hue: CGFloat,
        saturation originalSaturation: CGFloat,
        brightness originalBrightness: CGFloat
    ) -> (saturation: CGFloat, brightness: CGFloat) {
        let isGreen = (0.24...0.45).contains(hue)
        let isCyanBlue = (0.46...0.64).contains(hue)
        let isPurple = (0.65...0.80).contains(hue)
        let isRedOrOrange = hue >= 0.94 || hue <= 0.12

        let saturationRange: ClosedRange<CGFloat>
        let brightnessRange: ClosedRange<CGFloat>

        switch true {
        case isGreen:
            saturationRange = 0.82...0.94
            brightnessRange = 0.76...0.86
        case isCyanBlue:
            saturationRange = 0.78...0.90
            brightnessRange = 0.82...0.92
        case isPurple:
            saturationRange = 0.64...0.78
            brightnessRange = 0.72...0.84
        case isRedOrOrange:
            saturationRange = 0.72...0.86
            brightnessRange = 0.80...0.90
        default:
            saturationRange = 0.68...0.84
            brightnessRange = 0.76...0.88
        }

        return (
            saturation: min(max(originalSaturation, saturationRange.lowerBound), saturationRange.upperBound),
            brightness: min(max(originalBrightness, brightnessRange.lowerBound), brightnessRange.upperBound)
        )
    }
}

#Preview {
    ClipboardPasteCardView(
        item: ClipboardItem(
            contentType: .text,
            contentHash: CryptoHelper.generateHash(
                for: "Preview text of the copied content goes here. It might be long and should truncate."),
            textPreview: "Preview text of the copied content goes here. It might be long and should truncate.",
            appName: "Safari",
            appIconName: "safari",
            rawText: "Preview text of the copied content goes here. It might be long and should truncate."
        ),
        viewModel: ClipboardViewModel()
    )
    .padding()
    .background(Color.black)
}
