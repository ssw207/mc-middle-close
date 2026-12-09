import Cocoa

/// 마우스 가운데 버튼(버튼 번호 2)만 가로채는 이벤트 탭.
/// onDown이 true를 돌려주면 그 down과 뒤따르는 drag·up을 삼키고, up에서 onUp을 부른다.
/// (macOS 27의 미션 컨트롤은 썸네일 위에서 가운데 버튼 down과 up을 모두 받으면 그 창을 선택하고 닫힌다.)
final class MouseTap {
    static let middleButton: Int64 = 2

    /// 메인 스레드에서 불린다. 인자는 화면 좌표(좌상단 원점).
    var onDown: ((CGPoint) -> Bool)?
    /// 삼킨 down에 이어진 up에서만 불린다.
    var onUp: ((CGPoint) -> Void)?

    /// 마지막 왼쪽·오른쪽 버튼 down 시각. 미션 컨트롤이 닫히는 중인지 짐작하는 데 쓴다.
    private(set) var lastPrimaryClickAt: CFAbsoluteTime = 0

    private var port: CFMachPort?
    private var source: CFRunLoopSource?
    private var listenPort: CFMachPort?
    private var listenSource: CFRunLoopSource?
    private var swallowing = false

    /// 탭이 만들어져 있고 켜져 있는지. 권한이 회수되면 시스템이 탭을 끈다.
    var isRunning: Bool {
        guard let port else { return false }
        return CGEvent.tapIsEnabled(tap: port)
    }

    private static func mask(_ types: CGEventType...) -> CGEventMask {
        types.reduce(0) { $0 | (1 << CGEventMask($1.rawValue)) }
    }

    private func makeTap(options: CGEventTapOptions, mask: CGEventMask,
                         callback: @escaping CGEventTapCallBack) -> (CFMachPort, CFRunLoopSource)? {
        guard let port = CGEvent.tapCreate(
            tap: .cgSessionEventTap, place: .headInsertEventTap, options: options,
            eventsOfInterest: mask, callback: callback,
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else { return nil }
        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, port, 0)!
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: port, enable: true)
        return (port, source)
    }

    /// 손쉬운 사용 권한이 없으면 false.
    @discardableResult
    func start() -> Bool {
        if port != nil { return true }
        guard let tap = makeTap(options: .defaultTap,
                                mask: Self.mask(.otherMouseDown, .otherMouseUp, .otherMouseDragged),
                                callback: mouseTapCallback) else {
            return false
        }
        (port, source) = tap
        // 왼쪽·오른쪽 클릭은 시각만 적는다(듣기 전용이라 이벤트를 늦추지 않는다).
        if let listen = makeTap(options: .listenOnly, mask: Self.mask(.leftMouseDown, .rightMouseDown),
                                callback: listenTapCallback) {
            (listenPort, listenSource) = listen
        } else {
            Log.debug("listen-only tap unavailable: left-click settle guard is off")
        }
        return true
    }

    func stop() {
        for (port, source) in [(port, source), (listenPort, listenSource)] {
            guard let port else { continue }
            CGEvent.tapEnable(tap: port, enable: false)
            if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
            CFMachPortInvalidate(port)
        }
        port = nil
        source = nil
        listenPort = nil
        listenSource = nil
        swallowing = false
    }

    fileprivate func handle(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        switch type {
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            // 콜백이 느렸거나 시스템이 탭을 껐다. 그 사이 이벤트를 놓쳤을 수 있으니 상태를 지우고 다시 켠다.
            // swallowing을 지우므로 뒤따르는 up에서 onUp이 불리지 않는다(닫지 않는다).
            swallowing = false
            if let port { CGEvent.tapEnable(tap: port, enable: true) }
            Log.debug("tap re-enabled (type=\(type.rawValue))")
            return Unmanaged.passUnretained(event)
        default:
            break
        }
        guard event.getIntegerValueField(.mouseEventButtonNumber) == Self.middleButton else {
            return Unmanaged.passUnretained(event)
        }
        switch type {
        case .otherMouseDown:
            swallowing = onDown?(event.location) ?? false
            if swallowing { return nil }
        case .otherMouseDragged:
            if swallowing { return nil }
        case .otherMouseUp:
            if swallowing {
                swallowing = false
                onUp?(event.location)
                return nil
            }
        default:
            break
        }
        return Unmanaged.passUnretained(event)
    }

    /// 듣기 전용 탭. 주 탭의 상태(swallowing)는 건드리지 않는다.
    fileprivate func handleListen(type: CGEventType) {
        switch type {
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            if let listenPort { CGEvent.tapEnable(tap: listenPort, enable: true) }
        case .leftMouseDown, .rightMouseDown:
            lastPrimaryClickAt = CFAbsoluteTimeGetCurrent()
        default:
            break
        }
    }
}

private func listenTapCallback(
    proxy: CGEventTapProxy, type: CGEventType, event: CGEvent, refcon: UnsafeMutableRawPointer?
) -> Unmanaged<CGEvent>? {
    if let refcon { Unmanaged<MouseTap>.fromOpaque(refcon).takeUnretainedValue().handleListen(type: type) }
    return Unmanaged.passUnretained(event)
}

private func mouseTapCallback(
    proxy: CGEventTapProxy, type: CGEventType, event: CGEvent, refcon: UnsafeMutableRawPointer?
) -> Unmanaged<CGEvent>? {
    guard let refcon else { return Unmanaged.passUnretained(event) }
    return Unmanaged<MouseTap>.fromOpaque(refcon).takeUnretainedValue().handle(type: type, event: event)
}
