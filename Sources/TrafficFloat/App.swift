import SwiftUI
import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    @MainActor static let store = TrafficStore()

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Headless maintenance: register/unregister the login item and report, without UI.
        if let i = CommandLine.arguments.firstIndex(of: "--login-item"), i + 1 < CommandLine.arguments.count {
            let on = CommandLine.arguments[i + 1] == "on"
            let err = LoginItem.apply(on)
            if err == nil {
                var saved = Persist.load(Settings.self, Paths.settings) ?? Settings()
                saved.autoStart = on
                Persist.save(saved, Paths.settings)
                DistributedNotificationCenter.default().postNotificationName(
                    NSNotification.Name("local.trafficfloat.loginItemChanged"),
                    object: on ? "on" : "off",
                    userInfo: nil,
                    deliverImmediately: true
                )
            }
            print(err == nil ? "LOGIN_ITEM_OK enabled=\(LoginItem.isEnabled)" : "LOGIN_ITEM_ERROR \(err!)")
            exit(err == nil ? 0 : 1)
        }
        switch InstanceLock.acquire() {
        case .acquired:
            break
        case .alreadyRunning:
            let myPid = ProcessInfo.processInfo.processIdentifier
            for app in NSRunningApplication.runningApplications(withBundleIdentifier: "local.trafficfloat") where app.processIdentifier != myPid {
                app.activate()
            }
            exit(0)
        case .failed:
            fputs("TrafficFloat: failed to acquire instance lock\n", stderr)
            exit(1)
        }
        NSApp.setActivationPolicy(.accessory)
        let store = AppDelegate.store
        store.start()
        MenuBarController.shared.install(store: store)
        if store.settings.showFloatingWindow {
            FloatingController.shared.show(store: store)
        }
        if CommandLine.arguments.contains("--test-alert") || ProcessInfo.processInfo.environment["TRAFFICFLOAT_TEST_ALERT"] == "1" {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                store.triggerTestAlert()
            }
        }
        if !store.settings.launchedBefore {
            store.settings.launchedBefore = true
            store.saveSettings()
            let lang = store.settings.language
            store.record(
                title: L10n.t("流量浮窗已启动", "TrafficFloat started", lang),
                detail: L10n.t("常驻顶栏菜单栏图标，监控套餐用量与模型状态。", "Running in the menu bar to monitor quotas and model status.", lang),
                at: Date().timeIntervalSince1970
            )
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        MainActor.assumeIsolated { AppDelegate.store.stop() }
    }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        MainActor.assumeIsolated {
            if AppDelegate.store.settings.showFloatingWindow {
                FloatingController.shared.show(store: AppDelegate.store)
                FloatingController.shared.panel?.orderFrontRegardless()
            } else {
                MenuBarController.shared.showPopover()
            }
        }
        return true
    }
}

@main
struct TrafficFloatApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate

    var body: some Scene {
        SwiftUI.Settings {
            EmptyView()
        }
    }
}
