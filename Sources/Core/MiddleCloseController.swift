import ApplicationServices
import Cocoa

/// 가운데 클릭 → 미션 컨트롤 썸네일 찾기 → 창 닫기를 잇는다.
///
/// 엉뚱한 창을 닫지 않으려고 닫기 전에 여러 번 확인한다.
///   1. down과 up에서 각각 판정해 같은 창·같은 위치일 때만 닫는다.
///   2. 방금 왼쪽 클릭이 있었거나(미션 컨트롤이 닫히는 중일 수 있다) 방금 다른 창을 닫았으면
///      (썸네일이 재배치되는 중일 수 있다) 닫지 않는다.
///   3. 닫기 직전에 썸네일이 아직 같은 자리에 있는지 다시 본다.
///   4. 썸네일이 가리키는 창이 그 앱의 창인지 번들 ID나 제목으로 대조한다(`WindowCloser.resolve`).
/// 확인에 실패하면 닫지 않고 클릭만 삼킨다(통과시키면 미션 컨트롤이 그 창을 선택하고 닫힌다).
final class MiddleCloseController {
    /// 메인 스레드에서만 읽고 쓴다.
    var enabled = true

    private let tapTree = MissionControlTree()    // 메인 스레드(이벤트 탭 콜백)
    private let closeTree = MissionControlTree()  // closeQueue
    private let tap = MouseTap()
    private let closeQueue = DispatchQueue(label: "middleclose.close")
    private let watchQueue = DispatchQueue(label: "middleclose.watch", attributes: .concurrent)

    /// down에서 정한 닫기 후보. 메인 스레드에서만 쓴다.
    private var candidate: MCThumbnail?
    private var lastCloseAt: CFAbsoluteTime = 0

    /// 시험용 안전장치. MIDDLECLOSE_ONLY_PID가 있으면 그 프로세스의 창만 닫는다.
    private let onlyPID: pid_t? =
        ProcessInfo.processInfo.environment["MIDDLECLOSE_ONLY_PID"].flatMap { pid_t($0) }

    /// 왼쪽 클릭이나 직전 닫기 뒤에 화면이 자리를 잡을 때까지 기다리는 시간.
    private static let settleTime: CFAbsoluteTime = 0.5
    /// up 뒤 닫기 직전에 한 번 더 확인하기까지의 시간.
    private static let confirmDelay: TimeInterval = 0.12
    /// 닫기 버튼을 누른 뒤 확인 창이 뜨는지 지켜보는 시간.
    private static let watchTime: TimeInterval = 3.0

    init() {
        // 이벤트 탭 콜백 안에서 WindowManager를 조회하므로 기본 타임아웃을 짧게 둔다.
        AX.setGlobalTimeout(0.25)
    }

    var isRunning: Bool { tap.isRunning }

    @discardableResult
    func start() -> Bool {
        tap.onDown = { [weak self] point in self?.handleDown(at: point) ?? false }
        tap.onUp = { [weak self] point in self?.handleUp(at: point) }
        return tap.start()
    }

    func stop() {
        tap.stop()
        candidate = nil
    }

    private static func sameSpot(_ a: MCThumbnail, _ b: MCThumbnail) -> Bool {
        a.windowID == b.windowID
            && abs(a.frame.minX - b.frame.minX) < 2 && abs(a.frame.minY - b.frame.minY) < 2
            && abs(a.frame.width - b.frame.width) < 2 && abs(a.frame.height - b.frame.height) < 2
    }

    /// true면 이 클릭을 삼킨다.
    private func handleDown(at point: CGPoint) -> Bool {
        candidate = nil
        guard enabled else { return false }
        switch tapTree.hitTest(point) {
        case .inactive:
            return false
        case .none:
            Log.debug("mission control active, nothing to close under cursor: pass through")
            return false
        case .undetermined:
            Log.debug("mission control active, target undetermined: swallowed")
            NSSound.beep()
            return true
        case .thumbnail(let thumbnail):
            let now = CFAbsoluteTimeGetCurrent()
            if now - tap.lastPrimaryClickAt < Self.settleTime || now - lastCloseAt < Self.settleTime {
                Log.debug("wid=\(thumbnail.windowID) not closed: screen may still be settling")
                return true
            }
            if let onlyPID, WindowCloser.ownerPID(of: thumbnail.windowID) != onlyPID {
                Log.debug("wid=\(thumbnail.windowID) blocked by MIDDLECLOSE_ONLY_PID")
                return true
            }
            candidate = thumbnail
            return true
        }
    }

    private func handleUp(at point: CGPoint) {
        guard let first = candidate else { return }
        candidate = nil
        guard case .thumbnail(let second) = tapTree.hitTest(point), Self.sameSpot(first, second) else {
            Log.debug("wid=\(first.windowID) not closed: target changed between down and up")
            return
        }
        let now = CFAbsoluteTimeGetCurrent()
        lastCloseAt = now
        closeQueue.async { self.close(second, requestedAt: now) }
    }

    private func close(_ thumbnail: MCThumbnail, requestedAt: CFAbsoluteTime) {
        let windowID = thumbnail.windowID
        guard CFAbsoluteTimeGetCurrent() - requestedAt < 1.0 else {
            Log.debug("wid=\(windowID) not closed: request too old")
            return
        }
        // 미션 컨트롤이 닫히는 중이면 썸네일이 사라지거나 움직인다.
        Thread.sleep(forTimeInterval: Self.confirmDelay)
        guard let current = closeTree.thumbnails().first(where: { $0.windowID == windowID }),
              Self.sameSpot(current, thumbnail) else {
            Log.debug("wid=\(windowID) not closed: thumbnail moved or mission control closed")
            return
        }
        let target: CloseTarget
        switch WindowCloser.resolve(thumbnail) {
        case .success(let resolved): target = resolved
        case .failure(let failure): return reject(windowID, failure)
        }
        if let failure = WindowCloser.pressClose(target) { return reject(windowID, failure) }
        Log.debug("wid=\(windowID) close pressed (verified by \(target.verifiedBy))")
        // 감시는 다음 닫기를 막지 않게 따로 돌린다.
        watchQueue.async { self.watch(target) }
    }

    /// 앱이 닫기를 미루고 확인 창을 띄우면 미션 컨트롤 안에서는 보이지 않는다.
    /// 그때만 그 창을 선택해(미션 컨트롤이 닫히며 창이 앞으로 온다) 확인 창을 보여 준다.
    /// 닫는 데 오래 걸릴 뿐인 창은 건드리지 않고 미션 컨트롤을 열어 둔다.
    private func watch(_ target: CloseTarget) {
        let windowID = target.windowID
        let deadline = Date().addingTimeInterval(Self.watchTime)
        while Date() < deadline {
            switch WindowCloser.state(of: target) {
            case .closed:
                Log.debug("wid=\(windowID) closed")
                // 늦게 닫힌 창 뒤에도 썸네일이 재배치될 수 있다.
                DispatchQueue.main.async { self.lastCloseAt = CFAbsoluteTimeGetCurrent() }
                return
            case .blocked:
                // 썸네일 요소가 낡았을 수 있으니 지금 트리에서 다시 찾는다.
                guard let current = MissionControlTree().thumbnails()
                    .first(where: { $0.windowID == windowID }) else {
                    Log.debug("wid=\(windowID) waits for user, mission control already closed")
                    return
                }
                let error = AX.press(current.element)
                Log.debug("wid=\(windowID) waits for user, revealed (AXPress=\(error.rawValue))")
                return
            case .pending:
                Thread.sleep(forTimeInterval: 0.1)
            }
        }
        Log.debug("wid=\(windowID) still open after \(Self.watchTime)s, left as is")
    }

    private func reject(_ windowID: CGWindowID, _ failure: CloseFailure) {
        Log.debug("wid=\(windowID) not closed: \(failure.rawValue)")
        DispatchQueue.main.async { NSSound.beep() }
    }
}
