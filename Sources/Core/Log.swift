import Foundation

/// 진단 로그. 환경 변수 MIDDLECLOSE_LOG=1 이거나 --verbose 인자가 있을 때만 stderr로 쓴다.
/// 창 제목은 남기지 않는다(창 번호와 pid만).
enum Log {
    static let enabled: Bool =
        ProcessInfo.processInfo.environment["MIDDLECLOSE_LOG"] == "1"
        || CommandLine.arguments.contains("--verbose")

    static func debug(_ message: @autoclosure () -> String) {
        guard enabled else { return }
        FileHandle.standardError.write(Data(("[MiddleClose] " + message() + "\n").utf8))
    }
}
