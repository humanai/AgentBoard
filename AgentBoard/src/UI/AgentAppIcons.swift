import AppKit

@MainActor
enum AgentAppIcons {
    private struct Variants {
        let light: NSImage
        let dark: NSImage
    }

    private static var icons: [AgentProvider: Variants] = [:]

    static func image(for provider: AgentProvider, dark: Bool) -> NSImage? {
        if icons[provider] == nil {
            icons[provider] = loadIcons(for: provider)
        }
        guard let variants = icons[provider] else { return nil }
        return dark ? variants.dark : variants.light
    }

    private static func loadIcons(for provider: AgentProvider) -> Variants? {
        guard let applicationURL = applicationURL(for: provider) else { return nil }
        let bundle = Bundle(url: applicationURL)
        if provider == .codex {
            let lightIcon = bundle?.url(forResource: "icon-codex-light", withExtension: "png")
                .flatMap(NSImage.init(contentsOf:))
            let darkIcon = bundle?.url(forResource: "icon-codex-dark-color", withExtension: "png")
                .flatMap(NSImage.init(contentsOf:))
            if let light = lightIcon ?? darkIcon {
                return Variants(light: light, dark: darkIcon ?? light)
            }
        }
        if let bundle, let image = bundleIcon(for: bundle) {
            return Variants(light: image, dark: image)
        }
        let image = NSWorkspace.shared.icon(forFile: applicationURL.path)
        return Variants(light: image, dark: image)
    }

    private static func bundleIcon(for bundle: Bundle) -> NSImage? {
        guard let name = bundle.object(forInfoDictionaryKey: "CFBundleIconFile") as? String,
              !name.isEmpty else { return nil }

        let pathExtension = (name as NSString).pathExtension
        let stem = pathExtension.isEmpty ? name : (name as NSString).deletingPathExtension
        let extensionName = pathExtension.isEmpty ? "icns" : pathExtension
        let urls = [
            bundle.url(forResource: name, withExtension: nil),
            bundle.url(forResource: stem, withExtension: extensionName)
        ].compactMap { $0 }

        for url in urls {
            if let image = NSImage(contentsOf: url), image.isValid {
                return image
            }
        }
        return nil
    }

    private static func applicationURL(for provider: AgentProvider) -> URL? {
        let id = provider.desktopBundleIdentifier
        let workspace = NSWorkspace.shared
        let runningURL = NSRunningApplication.runningApplications(withBundleIdentifier: id).first?.bundleURL
        let installedURL = workspace.urlForApplication(withBundleIdentifier: id)
        let knownNames = provider == .codex ? ["Codex.app", "ChatGPT.app"] : ["WorkBuddy.app"]
        let applications = URL(fileURLWithPath: "/Applications", isDirectory: true)
        let userApplications = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Applications", isDirectory: true)
        let candidates = [runningURL, installedURL].compactMap { $0 }
            + knownNames.flatMap { name in
                [
                    applications.appendingPathComponent(name, isDirectory: true),
                    userApplications.appendingPathComponent(name, isDirectory: true)
                ]
            }
        return candidates.first { url in
            guard FileManager.default.fileExists(atPath: url.path) else { return false }
            if let bundleID = Bundle(url: url)?.bundleIdentifier {
                return bundleID == id
            }
            return true
        }
    }
}
