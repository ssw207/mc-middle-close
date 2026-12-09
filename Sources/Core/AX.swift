import ApplicationServices
import Cocoa

/// 접근성 창 요소에서 CGWindowID를 얻는 비공개 API. 공개 API에는 같은 기능이 없다.
@_silgen_name("_AXUIElementGetWindow")
@discardableResult
func _AXUIElementGetWindow(_ element: AXUIElement, _ windowID: UnsafeMutablePointer<CGWindowID>) -> AXError

/// 접근성 API를 Swift 타입으로 읽는 얇은 래퍼.
enum AX {
    /// 이 프로세스의 접근성 조회 타임아웃 기본값. 요소별로 따로 정한 값이 있으면 그 값이 우선한다.
    /// (요소에 정한 타임아웃은 그 요소에만 적용되고 자식 요소로 이어지지 않는다.)
    static func setGlobalTimeout(_ seconds: Float) {
        AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), seconds)
    }

    static func raw(_ element: AXUIElement, _ name: String) -> (AXError, CFTypeRef?) {
        var value: CFTypeRef?
        let error = AXUIElementCopyAttributeValue(element, name as CFString, &value)
        return (error, value)
    }

    /// 여러 속성을 IPC 한 번으로 읽는다. 읽지 못한 속성은 nil.
    static func multi(_ element: AXUIElement, _ names: [String]) -> [CFTypeRef?]? {
        var values: CFArray?
        let error = AXUIElementCopyMultipleAttributeValues(
            element, names as CFArray, AXCopyMultipleAttributeOptions(rawValue: 0), &values)
        guard error == .success, let array = values as? [AnyObject], array.count == names.count else {
            return nil
        }
        return array.map { item -> CFTypeRef? in
            // 실패한 속성은 kAXValueAXErrorType AXValue 또는 NSNull로 돌아온다.
            if item is NSNull { return nil }
            if CFGetTypeID(item) == AXValueGetTypeID(),
               AXValueGetType(item as! AXValue) == .axError {
                return nil
            }
            return item
        }
    }

    static func asString(_ value: CFTypeRef?) -> String? { value as? String }

    static func asElement(_ value: CFTypeRef?) -> AXUIElement? {
        guard let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }

    static func asPoint(_ value: CFTypeRef?) -> CGPoint? {
        guard let value, CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        var point = CGPoint.zero
        return AXValueGetValue(value as! AXValue, .cgPoint, &point) ? point : nil
    }

    static func asSize(_ value: CFTypeRef?) -> CGSize? {
        guard let value, CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        var size = CGSize.zero
        return AXValueGetValue(value as! AXValue, .cgSize, &size) ? size : nil
    }

    static func asWindowID(_ value: CFTypeRef?) -> CGWindowID? {
        guard let number = value as? NSNumber else { return nil }
        let id = number.uint32Value
        return id == 0 ? nil : id
    }

    static func string(_ element: AXUIElement, _ name: String) -> String? {
        asString(raw(element, name).1)
    }

    static func element(_ element: AXUIElement, _ name: String) -> AXUIElement? {
        asElement(raw(element, name).1)
    }

    static func elements(_ element: AXUIElement, _ name: String) -> (AXError, [AXUIElement]) {
        let (error, value) = raw(element, name)
        guard error == .success, let array = value as? [AnyObject] else { return (error, []) }
        return (error, array.compactMap { asElement($0) })
    }

    static func frame(_ element: AXUIElement) -> CGRect? {
        guard let values = multi(element, [kAXPositionAttribute, kAXSizeAttribute]),
              let origin = asPoint(values[0]), let size = asSize(values[1]) else { return nil }
        return CGRect(origin: origin, size: size)
    }

    @discardableResult
    static func press(_ element: AXUIElement) -> AXError {
        AXUIElementPerformAction(element, kAXPressAction as CFString)
    }

    /// 앱 창 요소의 CGWindowID.
    static func windowID(ofWindow element: AXUIElement) -> CGWindowID? {
        var id: CGWindowID = 0
        guard _AXUIElementGetWindow(element, &id) == .success, id != 0 else { return nil }
        return id
    }
}
