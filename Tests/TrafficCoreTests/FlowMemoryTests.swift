import XCTest
@testable import TrafficCore

final class FlowMemoryTests: XCTestCase {
    private let example = #"{"at":1000,"level":2,"ramGiB":48,"swapGiB":7.2,"top":[{"name":"Python","pid":123,"gib":143}],"alerts":["RAM"]}"#
    private func decode(_ text: String) -> FlowMemory? { FlowMemory.decode(Data(text.utf8)) }

    func testFreshnessAndClockSkew() throws {
        let m = try XCTUnwrap(decode(example))
        XCTAssertEqual(m.top?.first?.gib, 143)
        XCTAssertTrue(m.shouldAlert(1090))
        XCTAssertFalse(m.shouldAlert(1091))
        XCTAssertFalse(m.shouldAlert(994))
        XCTAssertTrue(m.shouldAlert(994, remote: true))
        XCTAssertFalse(m.shouldAlert(984, remote: true))
        XCTAssertFalse(m.shouldAlert(1091, remote: true))
    }

    func testPartialAndMalformed() {
        let partial = decode(#"{"at":1000,"level":null,"ramGiB":null,"swapGiB":null,"top":null,"alerts":null}"#)
        XCTAssertNotNil(partial)
        XCTAssertFalse(partial!.shouldAlert(1000))
        for invalid in ["", "[]", String(repeating: "a", count: 16385),
                        example.replacingOccurrences(of: "Python", with: "/private/name"),
                        example.replacingOccurrences(of: "143", with: "-1"),
                        example.replacingOccurrences(of: "level\":2", with: "level\":3")] {
            XCTAssertNil(decode(invalid))
        }
    }

    func testDeliveryAcrossHostsAndRestart() throws {
        let m = try XCTUnwrap(decode(example))
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let local = root.appendingPathComponent("local.claim")
        XCTAssertTrue(m.claim(local, now: 1000))
        XCTAssertFalse(decode(example)!.claim(local, now: 1001))
        XCTAssertTrue(m.claim(root.appendingPathComponent("mini.claim"), now: 1002))
        let later = decode(example.replacingOccurrences(of: "1000", with: "1030"))!
        XCTAssertTrue(later.claim(local, now: 1030))
        XCTAssertFalse(m.claim(local, now: 1031))
        let link = root.appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: local)
        XCTAssertFalse(later.claim(link, now: 1030))
    }
}

final class FlowPeerTests: XCTestCase {
    func testAliasOnly() {
        for invalid in ["", "-oProxyCommand=x", "user@host", "a b", "server;ls", "host\n", "../x", "$(whoami)"] {
            XCTAssertNil(FlowPeer.arguments(invalid))
        }
        let a = FlowPeer.arguments("other-mac")!
        XCTAssertTrue(a.contains("-oStrictHostKeyChecking=yes"))
        XCTAssertTrue(a.contains("-oClearAllForwardings=yes"))
        XCTAssertEqual(a.last, FlowPeer.arguments("another")?.last)
        XCTAssertEqual(a.dropLast().last, "other-mac")
    }
}
