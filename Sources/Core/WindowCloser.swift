import ApplicationServices
import Cocoa

enum CloseFailure: String, Error {
    case ownerNotFound
    case windowNotFound
    /// 썸네일이 가리키는 창이 그 썸네일의 앱 창이라고 확인하지 못했다.
    case ownerMismatch
    case noCloseButton
    case pressFailed
}

/// 닫기로 한 창과, 닫기 전 그 앱의 창 목록.
struct CloseTarget {
    let windowID: CGWindowID
    let pid: pid_t
    let app: AXUIElement
    let window: AXUIElement
    let siblingIDs: Set<CGWindowID>
    /// 썸네일과 실제 창을 무엇으로 대조했는지(로그용).
    let verifiedBy: String
}

enum CloseState {
    case closed
    /// 저장 확인 창처럼 사용자의 답을 기다리는 창이 떴다.
    case blocked
    case pending
}

/// 썸네일이 가리키는 실제 창을 찾아 닫기 버튼을 누른다. 메인 스레드 밖에서 부른다.
enum WindowCloser {
    /// 대상 앱에 보내는 조회의 타임아웃. 앱이 바쁠 수 있어 전역 값보다 길게 잡는다.
    private static let timeout: Float = 1.0

    static func ownerPID(of windowID: CGWindowID) -> pid_t? {
        guard let list = CGWindowListCopyWindowInfo([.optionIncludingWindow], windowID)
                as? [[String: Any]] else { return nil }
        let entry = list.first { ($0[kCGWindowNumber as String] as? NSNumber)?.uint32Value == windowID }
        return (entry?[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value
    }

    private static func appElement(_ pid: pid_t) -> AXUIElement {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, timeout)
        return app
    }

    /// 앱의 창 요소와 창 번호. 앱이 응답하지 않으면 nil.
    private static func windows(of app: AXUIElement) -> [(element: AXUIElement, id: CGWindowID)]? {
        let (error, windows) = AX.elements(app, kAXWindowsAttribute)
        guard error == .success else { return nil }
        return windows.compactMap { window in
            AXUIElementSetMessagingTimeout(window, timeout)
            return AX.windowID(ofWindow: window).map { (window, $0) }
        }
    }

    /// 앱의 접근성 창 목록에 있는 창 번호(시험 드라이버도 쓴다).
    static func windowIDs(pid: pid_t) -> Set<CGWindowID>? {
        windows(of: appElement(pid)).map { Set($0.map(\.id)) }
    }

    /// 썸네일에 해당하는 실제 창을 찾고, 정말 그 썸네일의 창인지 대조한다.
    /// `wid`가 CGWindowID라는 것은 문서에 없는 사실이라, 번들 ID나 창 제목이 맞을 때만 닫는다.
    static func resolve(_ thumbnail: MCThumbnail) -> Result<CloseTarget, CloseFailure> {
        guard let pid = ownerPID(of: thumbnail.windowID) else { return .failure(.ownerNotFound) }
        let app = appElement(pid)
        guard let windows = windows(of: app),
              let window = windows.first(where: { $0.id == thumbnail.windowID })?.element else {
            return .failure(.windowNotFound)
        }
        let verifiedBy: String
        if let bundleID = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier,
           let identifier = thumbnail.identifier,
           identifier.lowercased().hasPrefix(bundleID.lowercased() + ".space.") {
            verifiedBy = "bundle"
        } else if let title = thumbnail.title, !title.isEmpty,
                  AX.string(window, kAXTitleAttribute) == title {
            verifiedBy = "title"
        } else {
            return .failure(.ownerMismatch)
        }
        return .success(CloseTarget(windowID: thumbnail.windowID, pid: pid, app: app, window: window,
                                    siblingIDs: Set(windows.map(\.id)), verifiedBy: verifiedBy))
    }

    /// 닫기 버튼을 누른다. 실제로 닫혔는지는 `state(of:)`로 확인한다.
    static func pressClose(_ target: CloseTarget) -> CloseFailure? {
        guard let button = AX.element(target.window, kAXCloseButtonAttribute) else { return .noCloseButton }
        AXUIElementSetMessagingTimeout(button, timeout)
        switch AX.press(button) {
        case .success, .cannotComplete:
            // 앱이 닫는 중에 확인 창을 띄우면 응답이 늦어 cannotComplete가 온다. 실패가 아니다.
            return nil
        default:
            return .pressFailed
        }
    }

    static func state(of target: CloseTarget) -> CloseState {
        guard let windows = windows(of: target.app) else {
            // 마지막 창과 함께 종료하는 앱은 조회가 실패한다. 프로세스나 창이 없어졌으면 닫힌 것이다.
            let gone = kill(target.pid, 0) != 0 || ownerPID(of: target.windowID) == nil
            return gone ? .closed : .pending
        }
        guard windows.contains(where: { $0.id == target.windowID }) else { return .closed }
        // 창에 붙은 시트(저장 확인 등).
        let (_, children) = AX.elements(target.window, kAXChildrenAttribute)
        for child in children {
            AXUIElementSetMessagingTimeout(child, timeout)
            if AX.string(child, kAXRoleAttribute) == kAXSheetRole { return .blocked }
        }
        // 닫기 전에는 없던 모달 대화상자 창. 진행 표시나 알림 창과 구분하려고 모달만 본다.
        for window in windows where !target.siblingIDs.contains(window.id) {
            let subrole = AX.string(window.element, kAXSubroleAttribute)
            guard subrole == kAXDialogSubrole || subrole == kAXSystemDialogSubrole else { continue }
            if (AX.raw(window.element, kAXModalAttribute).1 as? NSNumber)?.boolValue == true { return .blocked }
        }
        return .pending
    }
}
