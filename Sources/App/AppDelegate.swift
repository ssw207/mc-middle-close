import ApplicationServices
import Cocoa
import ServiceManagement

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private static let enabledKey = "enabled"
    private static let accessibilitySettingsURL =
        URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!

    private let controller = MiddleCloseController()
    private var statusItem: NSStatusItem!
    private var permissionTimer: Timer?
    private var wasRunning = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        UserDefaults.standard.register(defaults: [Self.enabledKey: true])
        controller.enabled = UserDefaults.standard.bool(forKey: Self.enabledKey)

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu

        // 처음 한 번만 시스템 권한 안내 창을 띄운다.
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
        syncWithPermission()
        refreshIcon()
        // 권한은 실행 중에도 주어지거나 회수된다. 회수된 채 탭을 남겨 두면 안 되므로 주기적으로 맞춘다.
        let timer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in
            self?.syncWithPermission()
        }
        timer.tolerance = 1
        permissionTimer = timer
    }

    // MARK: - 권한

    private func syncWithPermission() {
        let trusted = AXIsProcessTrusted()
        if !trusted {
            if wasRunning { Log.debug("accessibility permission missing, tap stopped") }
            controller.stop()
        } else if !controller.isRunning {
            controller.stop()  // 꺼진 채 남은 탭을 치우고 새로 만든다.
            if controller.start() { Log.debug("event tap started") }
        }
        let changed = wasRunning != controller.isRunning
        wasRunning = controller.isRunning
        if changed { refreshIcon() }
    }

    // MARK: - 메뉴

    private func refreshIcon() {
        guard let button = statusItem.button else { return }
        let active = controller.isRunning && controller.enabled
        if let image = NSImage(systemSymbolName: "xmark.rectangle", accessibilityDescription: "MiddleClose") {
            image.isTemplate = true
            button.image = image
            button.title = ""
        } else {
            button.title = "✕"
        }
        button.appearsDisabled = !active
        button.toolTip = controller.isRunning
            ? "MiddleClose: 미션 컨트롤에서 가운데 클릭으로 창 닫기"
            : "MiddleClose: 손쉬운 사용 권한이 필요합니다"
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()

        if !controller.isRunning {
            let item = NSMenuItem(title: "손쉬운 사용 권한 허용하기…",
                                  action: #selector(openAccessibilitySettings), keyEquivalent: "")
            item.target = self
            menu.addItem(item)
            menu.addItem(.separator())
        }

        let toggle = NSMenuItem(title: "미션 컨트롤에서 가운데 클릭으로 창 닫기",
                                action: #selector(toggleEnabled), keyEquivalent: "")
        toggle.target = self
        toggle.state = controller.enabled ? .on : .off
        menu.addItem(toggle)

        // 로그인 항목은 .app 번들로 실행했을 때만 등록할 수 있다.
        if Bundle.main.bundleIdentifier != nil {
            let login = NSMenuItem(title: "로그인 시 실행",
                                   action: #selector(toggleLoginItem), keyEquivalent: "")
            login.target = self
            switch SMAppService.mainApp.status {
            case .enabled: login.state = .on
            case .requiresApproval: login.state = .mixed
            default: login.state = .off
            }
            menu.addItem(login)
        }

        menu.addItem(.separator())
        let quit = NSMenuItem(title: "MiddleClose 종료", action: #selector(quit), keyEquivalent: "q")
        quit.target = self
        menu.addItem(quit)
    }

    @objc private func toggleEnabled() {
        controller.enabled.toggle()
        UserDefaults.standard.set(controller.enabled, forKey: Self.enabledKey)
        refreshIcon()
    }

    @objc private func toggleLoginItem() {
        do {
            switch SMAppService.mainApp.status {
            case .enabled:
                try SMAppService.mainApp.unregister()
            case .requiresApproval:
                // 등록은 됐지만 사용자가 시스템 설정에서 허용해야 한다.
                SMAppService.openSystemSettingsLoginItems()
            default:
                try SMAppService.mainApp.register()
            }
        } catch {
            let alert = NSAlert()
            alert.messageText = "로그인 항목을 바꾸지 못했습니다"
            alert.informativeText = error.localizedDescription
            NSApp.activate(ignoringOtherApps: true)
            alert.runModal()
        }
    }

    @objc private func openAccessibilitySettings() {
        NSWorkspace.shared.open(Self.accessibilitySettingsURL)
    }

    @objc private func quit() {
        controller.stop()
        NSApp.terminate(nil)
    }
}
