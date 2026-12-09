// 시험용 더미 창. 닫혀도 되는 창을 직접 띄워 실제 사용자 창을 건드리지 않게 한다.
//   TestWindows <개수> [닫을 때 확인 시트를 띄울 창 번호]
import Cocoa

func say(_ line: String) {
    print(line)
    fflush(stdout)
}

/// 가운데 클릭이 창까지 왔는지 알린다.
final class ClickView: NSView {
    var index = 0
    override func otherMouseDown(with event: NSEvent) {
        if event.buttonNumber == 2 { say("MIDDLE \(index)") }
    }
}

final class Delegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    let count: Int
    let confirmIndex: Int?
    var windows: [NSWindow] = []

    init(count: Int, confirmIndex: Int?) {
        self.count = count
        self.confirmIndex = confirmIndex
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let visible = NSScreen.screens[0].visibleFrame
        for index in 0..<count {
            let rect = NSRect(x: visible.minX + 80 + CGFloat(index) * 360, y: visible.midY - 120,
                              width: 320, height: 240)
            let window = NSWindow(contentRect: rect,
                                  styleMask: [.titled, .closable, .miniaturizable, .resizable],
                                  backing: .buffered, defer: false)
            window.title = "MCTEST-\(index)"
            window.isReleasedWhenClosed = false
            window.delegate = self
            let view = ClickView(frame: NSRect(origin: .zero, size: rect.size))
            view.index = index
            window.contentView = view
            window.makeKeyAndOrderFront(nil)
            windows.append(window)
        }
        NSApp.activate(ignoringOtherApps: true)
        say("READY pid=\(getpid()) wids=\(windows.map { String($0.windowNumber) }.joined(separator: ","))")
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        let index = windows.firstIndex(of: sender) ?? -1
        guard index == confirmIndex else {
            say("CLOSING \(index)")
            return true
        }
        // 저장 확인 창을 흉내 낸다.
        if sender.attachedSheet == nil {
            let alert = NSAlert()
            alert.messageText = "시험용 확인 창"
            alert.addButton(withTitle: "취소")
            alert.beginSheetModal(for: sender) { _ in }
        }
        say("CONFIRM \(index)")
        return false
    }
}

let arguments = CommandLine.arguments
let delegate = Delegate(count: arguments.count > 1 ? Int(arguments[1]) ?? 3 : 3,
                        confirmIndex: arguments.count > 2 ? Int(arguments[2]) : nil)
let app = NSApplication.shared
app.delegate = delegate
app.setActivationPolicy(.regular)
app.run()
