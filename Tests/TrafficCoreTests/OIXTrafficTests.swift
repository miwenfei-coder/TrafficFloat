import Foundation
import XCTest
@testable import TrafficCore

final class OIXTrafficTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_767_225_600)

    func testCountsOnlyConnectionsTraversingAPlanNode() throws {
        let catalog = try JSONDecoder().decode(OIXNodeCatalog.self, from: Data("""
        {"proxies":[
          {"name":"paid","type":"Snell"},
          {"name":"self-hosted","type":"Vless"},
          {"name":"DIRECT","type":"Direct"},
          {"name":"auto","type":"URLTest","all":["paid","self-hosted"]}
        ]}
        """.utf8))
        let nodes = catalog.names(excluding: ["self-hosted"])
        XCTAssertEqual(nodes, ["paid"])
        var tracker = OIXTrafficTracker()
        let before = try snapshot([
            connection(id: "paid-current", up: 900, down: 950, chain: ["paid", "auto"]),
            connection(id: "direct", up: 900, down: 950, chain: ["DIRECT", "auto"])
        ])
        XCTAssertNil(tracker.sample(before, nodes: nodes, at: start))

        let after = try snapshot([
            connection(id: "paid-current", up: 1000, down: 1150, chain: ["paid", "auto"]),
            connection(id: "direct", up: 50_000, down: 80_000, chain: ["DIRECT", "auto"]),
            connection(id: "custom", up: 90_000, down: 50_000, chain: ["self-hosted", "auto"], opened: "2026-01-01T00:00:00.250Z"),
            connection(id: "paid-new", up: 20, down: 30, chain: ["paid"], opened: "2026-01-01T09:00:00.250123456+09:00"),
            connection(id: "old-unknown", up: 9000, down: 8000, chain: ["paid"])
        ])
        let rate = tracker.sample(after, nodes: nodes, at: start.addingTimeInterval(1))
        XCTAssertEqual(rate?.upload, 120)
        XCTAssertEqual(rate?.download, 230)
        XCTAssertNil(tracker.sample(after, nodes: ["self-hosted"], at: start.addingTimeInterval(2)))
        XCTAssertNil(tracker.sample(after, nodes: ["self-hosted"], at: start.addingTimeInterval(8)))
    }

    func testNoConnectionsIsZeroAfterBaselineAndAGYMatchesExactDomainAndPort() throws {
        let rows = try snapshot([
            connection(id: "agy", up: 0, down: 0, chain: ["node A", "AGY group"],
                       host: "daily-cloudcode-pa.googleapis.com", port: "55555"),
            connection(id: "lookalike", up: 0, down: 0, chain: ["ignored"],
                       host: "daily-cloudcode-pa.googleapis.com.example", port: "55555"),
            connection(id: "agy-other", up: 0, down: 0, chain: ["node B"],
                       host: "api.antigravity.google", port: "55556")
        ])
        XCTAssertEqual(rows.agyExits(), ["node A", "node B"])
        XCTAssertEqual(rows.agyExits(sourcePort: "55555"), ["node A"])
        let empty = try JSONDecoder().decode(ProxyConnectionSnapshot.self, from: Data(#"{"connections":null}"#.utf8))
        var tracker = OIXTrafficTracker()
        XCTAssertNil(tracker.sample(empty, nodes: ["node A"], at: start))
        let rate = tracker.sample(empty, nodes: ["node A"], at: start.addingTimeInterval(1))
        XCTAssertEqual(rate?.upload, 0)
        XCTAssertEqual(rate?.download, 0)
    }

    func testTunCounterParserFindsInterfaceParses10And11ColRowsAndSelectedMap() {
        let ifconfig = """
        lo0: flags=8049<UP,LOOPBACK,RUNNING,MULTICAST> mtu 16384
        \tinet 127.0.0.1 netmask 0xff000000
        utun7: flags=8051<UP,POINTOPOINT,RUNNING,MULTICAST> mtu 1500
        \tinet6 fe80::1%utun7 prefixlen 64 scopeid 0x1b
        utun8: flags=8051<UP,POINTOPOINT,RUNNING,MULTICAST> mtu 9000
        \tinet 198.18.0.1 --> 198.18.0.1 netmask 0xfffffffc
        """
        XCTAssertEqual(OIXTunCounterParser.tunInterfaceName(fromIfconfig: ifconfig), "utun8")

        let netstat = """
        Name       Mtu   Network       Address            Ipkts Ierrs     Ibytes    Opkts Oerrs     Obytes  Coll
        en0        1500  <Link#16>   fc:b2:14:be:a2:fe 100071590     0 83980888854 98921327     0 107962562256     0
        utun8      9000  <Link#28>                        70732     0   25597872    36705     0   14220594     0
        utun8      9000  198.18.0/30   198.18.0.1         70732     -   25597872    36705     -   14220594     -
        """
        let en0 = OIXTunCounterParser.linkCounters(for: "en0", fromNetstat: netstat)
        XCTAssertEqual(en0?.download, 83980888854)
        XCTAssertEqual(en0?.upload, 107962562256)
        let utun8 = OIXTunCounterParser.linkCounters(for: "utun8", fromNetstat: netstat)
        XCTAssertEqual(utun8?.download, 25597872)
        XCTAssertEqual(utun8?.upload, 14220594)
        XCTAssertNil(OIXTunCounterParser.linkCounters(for: "utun9", fromNetstat: netstat))

        let selectedMap = #"{"GLOBAL":"🇹🇼 台湾","antigravity-api":"🇯🇵 日本 Fusion 4","antigravity-sg":"🇯🇵 日本 Fusion 4","AI Suite":"🇹🇼 台湾 Fusion 9"}"#
        XCTAssertEqual(OIXTunCounterParser.parseAGYNodes(fromSelectedMapJSON: selectedMap), ["🇯🇵 日本 Fusion 4", "🇹🇼 台湾 Fusion 9"])
        XCTAssertEqual(OIXTunCounterParser.parseAGYNodes(fromSelectedMapJSON: "bad"), [])
    }

    private func snapshot(_ rows: [[String: Any]]) throws -> ProxyConnectionSnapshot {
        let data = try JSONSerialization.data(withJSONObject: ["connections": rows])
        return try JSONDecoder().decode(ProxyConnectionSnapshot.self, from: data)
    }

    private func connection(id: String, up: Int, down: Int, chain: [String],
                            opened: String = "2025-12-31T23:59:00Z", host: String = "", port: String = "") -> [String: Any] {
        ["id": id, "start": opened, "upload": up, "download": down, "chains": chain,
         "metadata": ["host": host, "sourcePort": port]]
    }
}
