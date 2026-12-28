import XCTest
@testable import TrafficCore
final class FlowHealthTests: XCTestCase {
    func frame(_ extra: String, _ level: Int = 1) -> FlowMemory {
        FlowMemory.decode(Data(("{\"at\":1000,\"level\":" + String(level) + ",\"ramGiB\":48,\"swapGiB\":2," + extra + "}").utf8))!
    }
    func testMissingAndExpired() {
        XCTAssertFalse(frame(#""top":null"#).healthy(1000,remote:true))
        let m = frame(#""top":[{"name":"App","pid":1,"gib":1}]"#)
        XCTAssertTrue(m.healthy(1000))
        XCTAssertFalse(m.healthy(1091,remote:true))
        XCTAssertFalse(m.healthy(984,remote:true))
        XCTAssertFalse(frame(#""top":[{"name":"App","pid":1,"gib":1}],"monitor":"recovering""#).healthy(1000))
    }
    func testKinds() {
        XCTAssertEqual(frame(#""alerts":["连续三次采样不完整"]"#).notice,"monitor")
        XCTAssertEqual(frame(#""alerts":["监控采样已恢复"]"#).notice,"recovery")
        XCTAssertEqual(frame(#""alerts":["监控采样已恢复"]"#,4).notice,"pressure")
    }
}
