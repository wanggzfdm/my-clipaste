import AppKit
import SwiftUI

struct AppIconView: View {
    let appBundleID: String?
    var size: CGFloat = 16

    var body: some View {
        Group {
            if let icon = sourceIcon {
                Image(nsImage: icon)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
            } else if let fallbackIcon = AppIconResolver.clipasteFallbackIcon {
                Image(nsImage: fallbackIcon)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(width: size * 0.84, height: size * 0.84)
            } else {
                Image(systemName: "macwindow")
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(width: size, height: size)
    }

    private var sourceIcon: NSImage? {
        AppIconResolver.icon(for: appBundleID)
    }
}

@MainActor
private enum AppIconResolver {
    static let cache = NSCache<NSString, NSImage>()
    private static var missingBundleIDs: Set<String> = []

    private static var cacheConfigured = false

    static func configureCacheIfNeeded() {
        guard cacheConfigured == false else { return }
        cacheConfigured = true
        cache.countLimit = 64
        cache.totalCostLimit = 16 * 1024 * 1024 // 16MB
    }

    static var clipasteFallbackIcon: NSImage? {
        NSImage(named: "AppIcon") ?? NSApp.applicationIconImage
    }

    static func icon(for bundleIdentifier: String?) -> NSImage? {
        configureCacheIfNeeded()
        guard let bundleIdentifier = bundleIdentifier?.trimmingCharacters(in: .whitespacesAndNewlines),
              bundleIdentifier.isEmpty == false else {
            return nil
        }

        if let cached = cache.object(forKey: bundleIdentifier as NSString) {
            return cached
        }
        if missingBundleIDs.contains(bundleIdentifier) {
            return nil
        }

        guard let applicationURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleIdentifier),
              applicationDeclaresIcon(at: applicationURL) else {
            missingBundleIDs.insert(bundleIdentifier)
            return nil
        }

        let icon = NSWorkspace.shared.icon(forFile: applicationURL.path)
        cache.setObject(icon, forKey: bundleIdentifier as NSString)
        return icon
    }

    private static func applicationDeclaresIcon(at applicationURL: URL) -> Bool {
        guard let bundle = Bundle(url: applicationURL) else { return false }

        let stringKeys = ["CFBundleIconFile", "CFBundleIconName"]
        if stringKeys.contains(where: { key in
            guard let value = bundle.object(forInfoDictionaryKey: key) as? String else { return false }
            return value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
        }) {
            return true
        }

        if let iconFiles = bundle.object(forInfoDictionaryKey: "CFBundleIconFiles") as? [String],
           iconFiles.contains(where: { $0.isEmpty == false }) {
            return true
        }

        if let icons = bundle.object(forInfoDictionaryKey: "CFBundleIcons") as? [String: Any],
           icons.isEmpty == false {
            return true
        }

        return false
    }
}
