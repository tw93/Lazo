import AppKit
import LazoCore
import SwiftUI
import UserNotifications

final class LazoAppDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate, @unchecked Sendable {
    private static let categoryAct = "LAZO_ACT"
    private static let categoryDecide = "LAZO_DECIDE"
    private static let actionOpen = "LAZO_OPEN"

    func applicationDidFinishLaunching(_ notification: Notification) {
        let center = UNUserNotificationCenter.current()
        center.delegate = self

        let openAction = UNNotificationAction(identifier: Self.actionOpen, title: L10n.tr("notification.open"), options: [.foreground])
        let actCat = UNNotificationCategory(identifier: Self.categoryAct, actions: [openAction], intentIdentifiers: [])
        let decCat = UNNotificationCategory(identifier: Self.categoryDecide, actions: [openAction], intentIdentifiers: [])
        center.setNotificationCategories([actCat, decCat])
        center.requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in }
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls {
            handleURL(url)
        }
    }

    private func handleURL(_ url: URL) {
        guard url.scheme == "lazo" else { return }
        switch url.host {
        case "open":
            let devId = url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            guard !devId.isEmpty else { return }
            Task { @MainActor in
                let store = FleetStore.shared
                if let dev = store.config.device(id: devId) {
                    store.activateOrConnect(dev)
                }
            }

        case "notify":
            let comps = URLComponents(url: url, resolvingAgainstBaseURL: false)
            let params = Dictionary(uniqueKeysWithValues: (comps?.queryItems ?? []).compactMap { item in
                item.value.map { (item.name, $0) }
            })
            let title = params["title"] ?? "Lazo"
            let subtitle = params["subtitle"] ?? ""
            let body = params["body"] ?? ""
            let tier = params["tier"] ?? "act"
            let device = params["device"] ?? ""
            let targetURL = params["url"] ?? ""
            postNotification(title: title, subtitle: subtitle, body: body, tier: tier, device: device, targetURL: targetURL)
            Task { @MainActor in
                FleetStore.shared.reloadLocalState()
                FleetStore.shared.pullInboxIfStale(force: true)
            }

        default:
            break
        }
    }

    private func postNotification(title: String, subtitle: String, body: String, tier: String, device: String, targetURL: String) {
        let content = UNMutableNotificationContent()
        content.title = title
        if !subtitle.isEmpty { content.subtitle = subtitle }
        content.body = body
        content.sound = .default
        content.categoryIdentifier = (tier == "decide") ? Self.categoryDecide : Self.categoryAct
        content.userInfo = ["tier": tier, "device": device, "url": targetURL]

        let req = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(req)
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .list, .sound])
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let info = response.notification.request.content.userInfo
        let deviceId = info["device"] as? String ?? ""
        let targetURL = (info["url"] as? String).flatMap(URL.init(string:))

        Task { @MainActor in
            let store = FleetStore.shared
            if !deviceId.isEmpty, let dev = store.config.device(id: deviceId) {
                store.activateOrConnect(dev)
            } else if let targetURL {
                NSWorkspace.shared.open(targetURL)
            }
        }
        completionHandler()
    }
}

@main
struct LazoApp: App {
    @NSApplicationDelegateAdaptor(LazoAppDelegate.self) private var appDelegate
    @ObservedObject private var store = FleetStore.shared

    private static let menuBarLogo: NSImage? = {
        guard let url = Bundle.main.url(forResource: "MenuBarIcon@2x", withExtension: "png"),
              let img = NSImage(contentsOf: url) else { return nil }
        img.isTemplate = true
        img.size = NSSize(width: 17.5, height: 16.0)
        return img
    }()

    /// Subtle vermilion dot at the top-right corner of the template mark when urgent items exist.
    /// Keeps the original Lazo logo intact with no warning triangle or badge number.
    private static func urgentMenuBarLogo() -> NSImage? {
        guard let base = menuBarLogo else { return nil }
        let size = NSSize(width: 20.5, height: 16.0)
        let composed = NSImage(size: size, flipped: false) { _ in
            NSColor.labelColor.set()
            let drawRect = NSRect(x: 0, y: 0, width: base.size.width, height: base.size.height)
            if let cg = base.cgImage(forProposedRect: nil, context: nil, hints: nil),
               let ctx = NSGraphicsContext.current?.cgContext {
                ctx.saveGState()
                ctx.clip(to: drawRect, mask: cg)
                ctx.setFillColor(NSColor.labelColor.cgColor)
                ctx.fill(drawRect)
                ctx.restoreGState()
            } else {
                base.draw(in: drawRect)
            }
            let dotRect = NSRect(x: size.width - 5.0, y: size.height - 5.0, width: 4.5, height: 4.5)
            NSColor(srgbRed: 0.85, green: 0.28, blue: 0.24, alpha: 1.0).setFill()
            NSBezierPath(ovalIn: dotRect).fill()
            return true
        }
        composed.isTemplate = false
        return composed
    }

    var body: some Scene {
        MenuBarExtra {
            LazoPopoverView(store: store)
        } label: {
            if store.urgentInboxCount > 0, let urgent = Self.urgentMenuBarLogo() {
                Image(nsImage: urgent)
            } else if let logo = Self.menuBarLogo {
                Image(nsImage: logo)
            } else {
                Image(systemName: "link.circle")
            }
        }
        .menuBarExtraStyle(.window)
    }
}
