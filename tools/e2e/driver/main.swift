// 실제 미션 컨트롤에서 MiddleClose를 시험한다.
//   driver <MiddleClose 실행 파일> <TestWindows 실행 파일> <로그 폴더>
// 가짜 가운데 클릭은 (1) 더미 창의 썸네일 한가운데, (2) 미션 컨트롤 화면 가운데 영역의 빈 곳,
// (3) 다른 창에 가려지지 않은 더미 창 안에만 보낸다. 조건이 안 맞으면 클릭하지 않고 실패로 적는다.
// 시험 중인 MiddleClose는 MIDDLECLOSE_ONLY_PID로 더미 창만 닫게 묶는다.
import ApplicationServices
import Cocoa

setvbuf(stdout, nil, _IOLBF, 0)

let arguments = CommandLine.arguments
guard arguments.count == 4 else {
    print("usage: driver <app-binary> <test-windows-binary> <log-dir>")
    exit(2)
}
let appBinary = arguments[1], helperBinary = arguments[2], logDir = arguments[3]

var failures = 0
func check(_ name: String, _ ok: Bool, _ detail: String = "") {
    print("\(ok ? "PASS" : "FAIL")  \(name)\(detail.isEmpty ? "" : "  — \(detail)")")
    if !ok { failures += 1 }
}
func info(_ text: String) { print("INFO  \(text)") }
func pause(_ seconds: TimeInterval) { Thread.sleep(forTimeInterval: seconds) }
func waitUntil(_ timeout: TimeInterval, _ condition: () -> Bool) -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
        if condition() { return true }
        pause(0.05)
    }
    return condition()
}

// 자식 프로세스 pid. 신호를 받아 죽을 때도 정리한다.
var childPIDs: [pid_t] = [0, 0]
func killChildren() { for pid in childPIDs where pid > 0 { kill(pid, SIGTERM) } }
for sig in [SIGINT, SIGTERM, SIGHUP] {
    signal(sig) { _ in
        for pid in childPIDs where pid > 0 { kill(pid, SIGTERM) }
        _exit(130)
    }
}

let tree = MissionControlTree()

func setMissionControl(_ on: Bool) -> Bool {
    if tree.isActive == on { return true }
    let open = Process()
    open.executableURL = URL(fileURLWithPath: "/usr/bin/open")
    open.arguments = ["-a", "Mission Control"]
    try? open.run()
    open.waitUntilExit()
    let ok = waitUntil(4) { tree.isActive == on }
    pause(1.0)  // 전환 애니메이션
    return ok
}

func post(_ type: CGEventType, at point: CGPoint) {
    CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: point, mouseButton: .center)?
        .post(tap: .cghidEventTap)
}
func middleClick(at point: CGPoint) {
    post(.mouseMoved, at: point)
    pause(0.15)
    post(.otherMouseDown, at: point)
    pause(0.05)
    post(.otherMouseUp, at: point)
}

struct WindowEntry {
    let id: CGWindowID
    let pid: pid_t
    let owner: String
    let layer: Int
    let alpha: Double
    let bounds: CGRect
}

/// 화면에 있는 모든 창을 앞에서 뒤 순서로.
func onScreenWindows() -> [WindowEntry] {
    let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
    return list.compactMap { entry in
        guard let id = (entry[kCGWindowNumber as String] as? NSNumber)?.uint32Value,
              let pid = (entry[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value,
              let dict = entry[kCGWindowBounds as String] as? NSDictionary,
              let bounds = CGRect(dictionaryRepresentation: dict) else { return nil }
        return WindowEntry(
            id: id, pid: pid,
            owner: entry[kCGWindowOwnerName as String] as? String ?? "",
            layer: (entry[kCGWindowLayer as String] as? NSNumber)?.intValue ?? 0,
            alpha: (entry[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1,
            bounds: bounds)
    }
}

final class LineReader {
    private let lock = NSLock()
    private var buffer = ""
    init(_ pipe: Pipe) {
        pipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard let self, !data.isEmpty, let text = String(data: data, encoding: .utf8) else { return }
            self.lock.lock(); self.buffer += text; self.lock.unlock()
        }
    }
    var text: String { lock.lock(); defer { lock.unlock() }; return buffer }
    func has(_ line: String) -> Bool { text.split(separator: "\n").contains { $0 == line } }
}

// ── 사전 조건 ─────────────────────────────────────────────
let session = CGSessionCopyCurrentDictionary() as? [String: Any] ?? [:]
if (session["CGSSessionScreenIsLocked"] as? Bool) == true {
    print("ABORT 화면이 잠겨 있어 미션 컨트롤을 띄울 수 없다")
    exit(3)
}
guard AXIsProcessTrusted() else {
    print("ABORT 이 터미널에 손쉬운 사용 권한이 없다")
    exit(3)
}
// 상주 중인 MiddleClose가 있으면 시험 클릭을 받아 안전장치 없이 창을 닫을 수 있다.
let running = NSWorkspace.shared.runningApplications.filter {
    $0.bundleIdentifier == "dev.local.MiddleClose" || $0.executableURL?.lastPathComponent == "MiddleClose"
}
guard running.isEmpty else {
    print("ABORT 이미 실행 중인 MiddleClose가 있다(pid \(running.map(\.processIdentifier))). 종료한 뒤 다시 실행한다")
    exit(3)
}

// ── 더미 창과 앱 실행 ─────────────────────────────────────
let helper = Process()
helper.executableURL = URL(fileURLWithPath: helperBinary)
helper.arguments = ["3", "2"]  // 창 3개, 2번 창은 닫을 때 확인 시트를 띄운다
let helperPipe = Pipe()
helper.standardOutput = helperPipe
let helperOutput = LineReader(helperPipe)
do { try helper.run() } catch {
    print("ABORT 더미 창 앱을 실행하지 못했다: \(error.localizedDescription)")
    exit(3)
}
childPIDs[0] = helper.processIdentifier

func finish(_ code: Int32) -> Never {
    _ = setMissionControl(false)
    killChildren()
    exit(code)
}

guard waitUntil(5, { helperOutput.text.contains("READY") }),
      let ready = helperOutput.text.split(separator: "\n").first(where: { $0.hasPrefix("READY") }),
      let widsText = ready.components(separatedBy: "wids=").last else {
    print("ABORT 더미 창이 뜨지 않았다")
    finish(3)
}
let helperPID = helper.processIdentifier
let wids = widsText.split(separator: ",").compactMap { CGWindowID($0) }
guard wids.count == 3 else {
    print("ABORT 더미 창 번호를 읽지 못했다: \(widsText)")
    finish(3)
}
info("더미 창 pid=\(helperPID) wids=\(wids)")

let appProcess = Process()
appProcess.executableURL = URL(fileURLWithPath: appBinary)
var environment = ProcessInfo.processInfo.environment
environment["MIDDLECLOSE_ONLY_PID"] = String(helperPID)
environment["MIDDLECLOSE_LOG"] = "1"
appProcess.environment = environment
let appLogPath = logDir + "/e2e-app.log"
FileManager.default.createFile(atPath: appLogPath, contents: nil)
appProcess.standardError = FileHandle(forWritingAtPath: appLogPath)
do { try appProcess.run() } catch {
    print("ABORT MiddleClose를 실행하지 못했다: \(error.localizedDescription)")
    finish(3)
}
childPIDs[1] = appProcess.processIdentifier
func appLog() -> String { (try? String(contentsOfFile: appLogPath, encoding: .utf8)) ?? "" }
check("앱이 이벤트 탭을 시작했다", waitUntil(4) { appLog().contains("event tap started") })

/// 더미 앱의 접근성 창 목록(닫힌 창은 빠진다). 미션 컨트롤 상태와 무관한 닫힘 판정에 쓴다.
func helperWindows() -> Set<CGWindowID>? { WindowCloser.windowIDs(pid: helperPID) }
/// 창이 접근성 목록에서 빠졌다고 확인됐을 때만 true(조회 실패는 false).
func helperClosed(_ wid: CGWindowID) -> Bool { helperWindows().map { !$0.contains(wid) } ?? false }
/// 미션 컨트롤로 전환하지 못해 건너뛴 시험도 실패로 적는다.
func require(_ name: String, _ ok: Bool) -> Bool {
    if !ok { check(name, false, "미션 컨트롤 전환 실패로 건너뜀") }
    return ok
}
/// 이 시점 이후에 앱 로그에 추가된 내용.
func appLog(after mark: Int) -> String { String(appLog().dropFirst(mark)) }
func thumbnail(for wid: CGWindowID) -> MCThumbnail? {
    tree.thumbnails().first { $0.windowID == wid }
}
check("더미 창 3개가 접근성 목록에 있다", helperWindows() == Set(wids))

// ── T1 미션 컨트롤에서 썸네일 가운데 클릭 → 창이 닫히고 미션 컨트롤은 유지 ──
check("T1 미션 컨트롤이 열렸다", setMissionControl(true))
let before = tree.thumbnails()
info("썸네일 \(before.count)개")
if let target = thumbnail(for: wids[0]) {
    check("T1 썸네일의 wid가 실제 창 번호와 같다(H1)", true)
    info("T1 썸네일 identifier=\(target.identifier ?? "nil")")
    // 참고 측정: 미션 컨트롤 중 창 목록이 주는 값(화면 표시 여부, bounds가 썸네일 위치인지).
    let onScreen = MissionControlTree.onScreenWindowIDs()
    info("T1 미션 컨트롤 중 더미 창의 화면 표시 여부=\(wids.map { onScreen.contains($0) })")
    if let entry = onScreenWindows().first(where: { $0.id == wids[0] }) {
        info("T1 썸네일 프레임=\(target.frame.integral) 창 목록 bounds=\(entry.bounds.integral)")
    }
    middleClick(at: CGPoint(x: target.frame.midX, y: target.frame.midY))
    check("T1 앱이 닫기 요청을 받았다(H2·H3)", waitUntil(3) { helperOutput.has("CLOSING 0") })
    check("T1 창이 닫혔다", waitUntil(3) { helperClosed(wids[0]) })
    pause(1.5)
    check("T1 미션 컨트롤이 열린 채다(H4)", tree.isActive)
    let after = tree.thumbnails()
    check("T1 닫힌 창의 썸네일이 사라졌다(H4)", !after.contains { $0.windowID == wids[0] },
          "썸네일 \(before.count) → \(after.count)")
    check("T1 다른 더미 창은 그대로다", helperWindows() == Set(wids.dropFirst()))
    let moved = after.filter { a in before.contains { $0.windowID == a.windowID && $0.frame != a.frame } }.count
    info("T1 닫은 뒤 위치가 바뀐 썸네일 \(moved)개(재배치 여부)")
} else {
    check("T1 썸네일의 wid가 실제 창 번호와 같다(H1)", false,
          "썸네일 wid 목록 \(before.map(\.windowID))")
}

// ── T2 미션 컨트롤의 빈 곳 가운데 클릭 → 아무 창도 닫히지 않는다 ──
// Dock·메뉴 막대·Space 막대를 피하려고 주 디스플레이 높이의 25~75% 구간에서만 빈 곳을 찾는다.
if require("T2 미션 컨트롤이 열렸다", setMissionControl(true)) {
    let thumbnails = tree.thumbnails()
    let screen = CGDisplayBounds(CGMainDisplayID())
    var empty: CGPoint?
    search: for y in stride(from: screen.minY + screen.height * 0.75, to: screen.minY + screen.height * 0.25, by: -30) {
        for x in stride(from: screen.minX + screen.width * 0.1, to: screen.minX + screen.width * 0.9, by: 30) {
            let point = CGPoint(x: x, y: y)
            if !thumbnails.contains(where: { $0.frame.insetBy(dx: -10, dy: -10).contains(point) }) {
                empty = point
                break search
            }
        }
    }
    if let empty, tree.isActive {
        let allThumbnails = thumbnails.count
        let mark = appLog().count
        middleClick(at: empty)
        pause(1.0)
        check("T2 빈 곳 클릭으로 닫힌 더미 창이 없다", helperWindows() == Set(wids.dropFirst()))
        let stillActive = tree.isActive
        info("T2 빈 곳 클릭 뒤 미션 컨트롤 열림 상태=\(stillActive)")
        if stillActive {
            check("T2 썸네일 수가 그대로다", tree.thumbnails().count == allThumbnails)
        }
        check("T2 앱이 통과시켰다", appLog(after: mark).contains("pass through"))
    } else {
        check("T2 빈 곳을 찾았다", false)
    }
}

// ── T3 닫을 때 확인 시트를 띄우는 창 → 미션 컨트롤을 닫고 그 창을 보여 준다 ──
let t3Mark = appLog().count
if require("T3 미션 컨트롤이 열렸다", setMissionControl(true)), let target = thumbnail(for: wids[2]) {
    middleClick(at: CGPoint(x: target.frame.midX, y: target.frame.midY))
    check("T3 앱이 닫기 요청을 받았다", waitUntil(3) { helperOutput.has("CONFIRM 2") })
    check("T3 확인 창을 보여 주려고 미션 컨트롤이 닫혔다(H5)", waitUntil(5) { !tree.isActive })
    check("T3 창은 그대로 있다", helperWindows()?.contains(wids[2]) == true)
    check("T3 앱이 창을 드러냈다", waitUntil(2) { appLog(after: t3Mark).contains("revealed") })
} else {
    check("T3 확인 창을 띄우는 더미 창의 썸네일을 찾았다", false)
}

// ── T4 미션 컨트롤이 닫혀 있을 때 → 클릭이 창까지 그대로 가고 창은 닫히지 않는다 ──
if require("T4 미션 컨트롤이 닫혔다", setMissionControl(false)) {
    NSRunningApplication(processIdentifier: helperPID)?.activate(options: [.activateAllWindows])
    pause(1.0)
    let windows = onScreenWindows()
    let systemOwners: Set<String> = ["Window Server", "Dock", "WindowManager"]
    if let index = windows.firstIndex(where: { $0.id == wids[1] }) {
        let mine = windows[index]
        let point = CGPoint(x: mine.bounds.midX, y: mine.bounds.midY)
        // 더미 창보다 앞에 있으면서 그 좌표를 덮는 창이 있으면 클릭하지 않는다.
        let blockers = windows[..<index].filter {
            $0.bounds.contains(point) && $0.alpha > 0 && $0.pid != helperPID && !systemOwners.contains($0.owner)
        }
        if blockers.isEmpty, !tree.isActive {
            let lines = appLog().split(separator: "\n").count
            middleClick(at: point)
            check("T4 가운데 클릭이 창까지 갔다", waitUntil(2) { helperOutput.has("MIDDLE 1") })
            pause(0.5)
            check("T4 창이 닫히지 않았다", helperWindows() == Set([wids[1], wids[2]]))
            check("T4 앱이 아무 처리도 하지 않았다", appLog().split(separator: "\n").count == lines)
        } else {
            check("T4 더미 창이 가려져 있지 않다", false,
                  "덮는 창 \(blockers.map { "\($0.owner)(layer \($0.layer))" }), 클릭하지 않았다")
        }
    } else {
        check("T4 더미 창을 찾았다", false)
    }
}

print("---- 앱 로그 ----")
print(appLog())
print(failures == 0 ? "RESULT 전부 통과" : "RESULT 실패 \(failures)건")
finish(failures == 0 ? 0 : 1)
