import ApplicationServices
import Cocoa

/// 미션 컨트롤 화면의 창 썸네일 하나.
struct MCThumbnail {
    let element: AXUIElement
    let frame: CGRect
    /// 썸네일의 `wid` 속성. 실제 창의 CGWindowID.
    let windowID: CGWindowID
    /// `<번들ID>.space.<번호>` 형식.
    let identifier: String?
    let title: String?
}

/// 가운데 클릭한 좌표의 판정.
enum MCHit {
    /// 미션 컨트롤이 열려 있지 않다.
    case inactive
    /// 열려 있고, 그 좌표에 닫을 썸네일이 없다고 확인했다.
    case none
    case thumbnail(MCThumbnail)
    /// 열려 있지만 판정하지 못했다(시간 초과, 읽기 실패, 겹친 썸네일).
    case undetermined
}

/// 미션 컨트롤의 접근성 트리를 읽는다.
///
/// macOS 27.0.1에서 확인한 구조(문서에 없는 내부 구현이라 OS가 바뀌면 깨질 수 있다):
///   com.apple.WindowManager 앱 요소
///     └ AXGroup id=mc.display          (디스플레이마다 1개, 미션 컨트롤이 열려 있을 때만)
///         ├ AXButton  wid=<CGWindowID>  (창 썸네일, 창 1개에 1개)
///         └ AXGroup id=mc.spaces       (위쪽 Space 막대)
/// macOS 26 이하는 Dock 프로세스에 트리가 있다고 알려져 있으나 확인하지 못해 지원하지 않는다.
///
/// 인스턴스는 스레드 하나에서만 쓴다(호스트 요소를 캐시한다).
/// 조회 타임아웃은 프로세스 전역 값(`AX.setGlobalTimeout`)을 따른다.
final class MissionControlTree {
    static let hostBundleID = "com.apple.WindowManager"
    private static let displayID = "mc.display"
    private static let spacesID = "mc.spaces"

    private var host: AXUIElement?
    private var hostPID: pid_t = 0

    private func resolveHost() -> AXUIElement? {
        // WindowManager가 재시작되면 pid가 바뀐다.
        if let host, kill(hostPID, 0) == 0 { return host }
        host = nil
        guard let app = NSRunningApplication
            .runningApplications(withBundleIdentifier: Self.hostBundleID).first else { return nil }
        hostPID = app.processIdentifier
        host = AXUIElementCreateApplication(hostPID)
        return host
    }

    /// 미션 컨트롤이 열려 있으면 디스플레이 그룹들, 닫혀 있거나 알 수 없으면 빈 배열.
    /// 닫혀 있을 때는 IPC 한 번으로 끝난다.
    func displayGroups() -> [AXUIElement] { findDisplays(deadline: .distantFuture) ?? [] }

    /// nil은 「열려 있을 수 있는데 확인하지 못했다」는 뜻이다.
    /// WindowManager 앱 요소는 미션 컨트롤이 닫혀 있으면 자식이 없다. 자식이 있는데 무엇인지
    /// 읽지 못했으면 닫혀 있다고 단정하지 않는다. 호스트 조회 자체가 실패하면 알 길이 없으므로
    /// 닫혀 있는 것으로 본다(평소의 가운데 클릭을 막지 않는 쪽).
    private func findDisplays(deadline: Date) -> [AXUIElement]? {
        guard let host = resolveHost() else { return [] }
        let (error, children) = AX.elements(host, kAXChildrenAttribute)
        guard error == .success else { return [] }
        var displays: [AXUIElement] = []
        for child in children {
            if Date() > deadline { return nil }
            let (error, value) = AX.raw(child, kAXIdentifierAttribute)
            if error == .cannotComplete { return nil }
            if AX.asString(value) == Self.displayID { displays.append(child) }
        }
        return displays
    }

    var isActive: Bool { !displayGroups().isEmpty }

    private static let itemAttributes = [
        kAXRoleAttribute, kAXPositionAttribute, kAXSizeAttribute, "wid",
        kAXIdentifierAttribute, kAXTitleAttribute,
    ]

    private enum Item {
        case thumbnail(MCThumbnail)
        case spacesBar(CGRect)
    }

    /// 다 읽지 못하면 nil(읽다 만 목록으로 판단하지 않게 한다).
    private func items(in display: AXUIElement, deadline: Date) -> [Item]? {
        let (error, children) = AX.elements(display, kAXChildrenAttribute)
        guard error == .success else { return nil }
        var result: [Item] = []
        for child in children {
            if Date() > deadline { return nil }
            guard let values = AX.multi(child, Self.itemAttributes) else { return nil }
            guard let origin = AX.asPoint(values[1]), let size = AX.asSize(values[2]) else { continue }
            let frame = CGRect(origin: origin, size: size)
            let identifier = AX.asString(values[4])
            if identifier == Self.spacesID {
                result.append(.spacesBar(frame))
            } else if AX.asString(values[0]) == kAXButtonRole, let id = AX.asWindowID(values[3]) {
                result.append(.thumbnail(MCThumbnail(
                    element: child, frame: frame, windowID: id,
                    identifier: identifier, title: AX.asString(values[5]))))
            }
        }
        return result
    }

    /// 트리에 있는 모든 창 썸네일. 화면에 그려지지 않는 것(다른 Space의 창)도 들어 있다.
    func thumbnails() -> [MCThumbnail] {
        let deadline = Date().addingTimeInterval(2)
        return displayGroups().flatMap { display in
            (items(in: display, deadline: deadline) ?? []).compactMap { item -> MCThumbnail? in
                if case .thumbnail(let thumbnail) = item { return thumbnail }
                return nil
            }
        }
    }

    /// 지금 화면에 그려지는 창 번호.
    static func onScreenWindowIDs() -> Set<CGWindowID> {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]] ?? []
        return Set(list.compactMap { ($0[kCGWindowNumber as String] as? NSNumber)?.uint32Value })
    }

    /// 화면 좌표(좌상단 원점) 아래에 무엇이 있는지.
    /// 이벤트 탭 콜백에서 부르므로 budget 초를 넘기면 그만두고 `.undetermined`를 돌려준다.
    func hitTest(_ point: CGPoint, budget: TimeInterval = 0.3) -> MCHit {
        let deadline = Date().addingTimeInterval(budget)
        guard let displays = findDisplays(deadline: deadline) else { return .undetermined }
        guard !displays.isEmpty else { return .inactive }
        for display in displays {
            if Date() > deadline { return .undetermined }
            guard let frame = AX.frame(display) else { return .undetermined }
            if !frame.contains(point) { continue }
            if Date() > deadline { return .undetermined }
            guard let items = items(in: display, deadline: deadline) else { return .undetermined }
            // Space 막대 위에서는 닫지 않는다(막대가 펼쳐져 썸네일을 덮는 경우 대비).
            for case .spacesBar(let frame) in items where frame.contains(point) {
                return .none
            }
            var hits = items.compactMap { item -> MCThumbnail? in
                if case .thumbnail(let thumbnail) = item, thumbnail.frame.contains(point) { return thumbnail }
                return nil
            }
            if hits.isEmpty { return .none }
            // 트리에는 다른 Space·전체 화면 창의 썸네일도 보이지 않는 채로 들어 있다.
            // 지금 화면에 그려지는 창만 대상으로 한다.
            let visible = Self.onScreenWindowIDs()
            hits = hits.filter { visible.contains($0.windowID) }
            switch hits.count {
            case 0: return .none
            case 1: return .thumbnail(hits[0])
            default: return .undetermined  // 겹친 썸네일은 어느 것인지 정할 수 없다.
            }
        }
        return .none
    }
}
