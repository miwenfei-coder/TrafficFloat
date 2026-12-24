import Foundation
import XCTest
@testable import TrafficCore

final class FactoryQuotaTests: XCTestCase {
    func testFactoryAccountsMergeOnlyTheirOwnHistoryAndAlertSeparately() throws {
        let quotas = Data("""
        {
          "factory/alpha@example.test":{"quota":{"readAt":"2026-12-10T10:00:00Z","windows":[{"name":"5 hours","used":70}]}},
          "factory/beta@example.test":{"quota":{"readAt":"2026-12-10T10:01:00Z","windows":[{"name":"5 hours","used":94}]}}
        }
        """.utf8)
        let history = Data("""
        {
          "factory|ALPHA@example.test":{"5 hours":[{"at":"2026-12-10T10:03:00Z","left":15}]},
          "factory|beta@example.test":{"5 hours":[{"at":"2026-12-10T10:00:00Z","left":80}]}
        }
        """.utf8)
        var cards = QuotaParser.cards(quotas: quotas, history: history).filter { $0.provider == "factory" }
        XCTAssertEqual(cards.map(\.title), ["Factory 1", "Factory 2"])
        XCTAssertEqual(cards.map(\.accountHint), ["al…", "be…"])
        XCTAssertEqual(cards.compactMap(\.tightest?.usedPercent), [85, 94])
        XCTAssertEqual(Set(cards.map(\.id)).count, 2)
        XCTAssertFalse(cards.map(\.id).joined().contains("@"))
        let now = try Date("2026-12-10T10:04:00Z", strategy: .iso8601)
        let mini = MiniSummary.items(plan: nil, quotas: cards, now: now)
        XCTAssertEqual(mini.dropFirst().map(\.id), cards.map(\.id))

        let before = QuotaAlertTracker.evaluate(state: QuotaAlertState(), plan: nil, quotas: cards,
                                               now: now, resetFormatter: { _ in "" })
        cards[0].windows[0].usedPercent = 91
        cards[1].windows[0].usedPercent = 96
        let after = QuotaAlertTracker.evaluate(state: before.state, plan: nil, quotas: cards,
                                              now: now, resetFormatter: { _ in "" })
        XCTAssertEqual(after.alerts.map(\.tier), [90, 95])
        XCTAssertEqual(Set(after.alerts.map(\.key)).count, 2)
    }

    func testLiveGatewayFiltersNoLimitsAndRemovedFactoryAccountsAndPromotesSingleRemaining() throws {
        let gatewayJSON = Data("""
        {
          "data": [
            {
              "provider": " Factory ",
              "user": "  ALPHA@example.test  ",
              "windows": [{"name": "5 hours", "used": 40}]
            },
            {
              "provider": "factory",
              "user": "beta@example.test",
              "windows": [],
              "error": "Factory: the account reported no limits"
            },
            {
              "provider": "factory",
              "user": "flaky@example.test",
              "windows": [],
              "error": "The operation timed out."
            }
          ]
        }
        """.utf8)

        let expectedAlphaID = "factory:3258638147d90dfb3cc9a232de1d674d3fd5f76cf2dd75d9247bb96990c1bb59"
        XCTAssertEqual(QuotaParser.factoryAccountID(for: "  ALPHA@example.test "), expectedAlphaID)

        let liveIDs = try XCTUnwrap(QuotaParser.liveActiveFactoryAccountIDs(fromGatewayQuotas: gatewayJSON))
        XCTAssertEqual(liveIDs, [
            expectedAlphaID,
            QuotaParser.factoryAccountID(for: "flaky@example.test"),
        ])
        XCTAssertNil(QuotaParser.liveActiveFactoryAccountIDs(fromGatewayQuotas: Data(#"{"data":[]}"#.utf8)))
        XCTAssertNil(QuotaParser.liveActiveFactoryAccountIDs(fromGatewayQuotas: Data(#"{"data":[{"provider":"factory","windows":[]}]}"#.utf8)))
        XCTAssertNil(QuotaParser.liveActiveFactoryAccountIDs(fromGatewayQuotas: Data(#"{"data":[{"provider":"factory","user":"   ","windows":[]}]}"#.utf8)))
        XCTAssertNil(QuotaParser.liveActiveFactoryAccountIDs(fromGatewayQuotas: Data("{}".utf8)))
        XCTAssertNil(QuotaParser.liveActiveFactoryAccountIDs(fromGatewayQuotas: Data("bad".utf8)))

        let history = Data("""
        {
          "factory|alpha@example.test":{"5 hours":[{"at":"2026-12-18T10:00:00Z","left":60}]},
          "factory|beta@example.test":{"5 hours":[{"at":"2026-12-17T08:00:00Z","left":36}]},
          "factory|removed@example.test":{"5 hours":[{"at":"2026-12-16T08:00:00Z","left":20}]},
          "codex|user@example.test":{"7 days":[{"at":"2026-12-18T10:00:00Z","left":11}]}
        }
        """.utf8)

        let now = try Date("2026-12-18T10:05:00Z", strategy: .iso8601)
        let parsed = QuotaParser.cards(quotas: nil, history: history)
        let originalAlpha = try XCTUnwrap(parsed.first { $0.accountHint == "al…" })
        XCTAssertEqual(originalAlpha.accountID, expectedAlphaID)

        let filteredIDs: Set<String> = [expectedAlphaID]
        let normalized = QuotaParser.filterAndNormalizeFactoryCards(parsed, liveFactoryAccountIDs: filteredIDs, now: now)

        let factoryCards = normalized.filter { $0.provider == "factory" }
        XCTAssertEqual(factoryCards.count, 1)
        var single = try XCTUnwrap(factoryCards.first)
        XCTAssertEqual(single.title, "Factory")
        XCTAssertNil(single.accountNumber)
        XCTAssertEqual(single.accountID, expectedAlphaID)
        XCTAssertEqual(single.accountHint, "al…")
        XCTAssertEqual(normalized.filter { $0.provider != "factory" }.count, parsed.filter { $0.provider != "factory" }.count)

        // Alert keys stay identical after normalization so quota-alerts.json history remains valid.
        let seededAlert = QuotaAlertTracker.evaluate(state: QuotaAlertState(), plan: nil, quotas: [originalAlpha],
                                                     now: now, resetFormatter: { _ in "" })
        single.windows[0].usedPercent = 91
        let crossedAlert = QuotaAlertTracker.evaluate(state: seededAlert.state, plan: nil, quotas: [single],
                                                      now: now, resetFormatter: { _ in "" })
        XCTAssertEqual(crossedAlert.alerts.map(\.key), ["quota|\(expectedAlphaID)|5 hours"])

        // When 2+ active Factory accounts remain, keep Factory 1 / Factory 2 numbering.
        let twoActiveIDs = liveIDs.union([QuotaParser.factoryAccountID(for: "removed@example.test")])
        let stillMultiple = QuotaParser.filterAndNormalizeFactoryCards(parsed, liveFactoryAccountIDs: twoActiveIDs, now: now)
        let multiFactory = stillMultiple.filter { $0.provider == "factory" }
        XCTAssertEqual(multiFactory.map(\.title), ["Factory 1", "Factory 2"])
        XCTAssertEqual(multiFactory.map(\.accountNumber), [1, 2])
    }

    func testOfflineFallbackDropsLongStaleFactoryAccountOnlyWhenAnotherIsActive() throws {
        let now = try Date("2026-12-18T12:00:00Z", strategy: .iso8601)
        let freshCard = QuotaCard(
            provider: "factory",
            title: "Factory 1",
            plan: "",
            readAt: now.addingTimeInterval(-300),
            windows: [QuotaWindow(name: "5 hours", usedPercent: 40, resetsAt: nil)],
            unavailableReason: nil,
            accountID: QuotaParser.factoryAccountID(for: "alpha@example.test")
        )
        var longStaleCard = QuotaCard(
            provider: "factory",
            title: "Factory 2",
            plan: "",
            readAt: now.addingTimeInterval(-(24 * 3600 + 1)),
            windows: [QuotaWindow(name: "5 hours", usedPercent: 64, resetsAt: nil)],
            unavailableReason: nil,
            accountID: QuotaParser.factoryAccountID(for: "beta@example.test")
        )
        longStaleCard.accountNumber = 2
        longStaleCard.accountHint = "be…"
        var boundaryCard = longStaleCard
        boundaryCard.readAt = now.addingTimeInterval(-24 * 3600)
        boundaryCard.accountID = QuotaParser.factoryAccountID(for: "gamma@example.test")
        var missingTimestampCard = longStaleCard
        missingTimestampCard.readAt = nil
        missingTimestampCard.accountID = QuotaParser.factoryAccountID(for: "delta@example.test")
        let codex = QuotaCard(provider: "codex", title: "OpenAI", plan: "", readAt: now, windows: [], unavailableReason: nil)

        // 1 fresh + 1 stale (>24h) offline -> drops stale and normalizes remaining to "Factory".
        let offlineFiltered = QuotaParser.filterAndNormalizeFactoryCards(
            [freshCard, longStaleCard, codex],
            liveFactoryAccountIDs: nil,
            now: now
        )
        let remaining = offlineFiltered.filter { $0.provider == "factory" }
        XCTAssertEqual(remaining.count, 1)
        XCTAssertEqual(remaining.first?.title, "Factory")
        XCTAssertNil(remaining.first?.accountNumber)
        XCTAssertEqual(offlineFiltered.last?.provider, "codex")

        // Exactly 24h and missing readAt are both kept even when a fresh Factory card is present.
        let boundaryKept = QuotaParser.filterAndNormalizeFactoryCards(
            [freshCard, boundaryCard, missingTimestampCard, longStaleCard],
            liveFactoryAccountIDs: nil,
            now: now
        )
        XCTAssertEqual(boundaryKept.map(\.accountID), [
            freshCard.accountID,
            boundaryCard.accountID,
            missingTimestampCard.accountID,
        ])
        XCTAssertEqual(boundaryKept.map(\.title), ["Factory 1", "Factory 2", "Factory 3"])

        // 2 stale accounts (10h and >24h) offline -> keeps both so stale warnings stay visible.
        var mediumStaleCard = freshCard
        mediumStaleCard.readAt = now.addingTimeInterval(-10 * 3600)
        mediumStaleCard.accountNumber = 1
        let offlineBothStale = QuotaParser.filterAndNormalizeFactoryCards(
            [mediumStaleCard, longStaleCard, codex],
            liveFactoryAccountIDs: nil,
            now: now
        )
        let keptBoth = offlineBothStale.filter { $0.provider == "factory" }
        XCTAssertEqual(keptBoth.map(\.title), ["Factory 1", "Factory 2"])
        XCTAssertEqual(keptBoth.map(\.accountNumber), [1, 2])
    }
}
