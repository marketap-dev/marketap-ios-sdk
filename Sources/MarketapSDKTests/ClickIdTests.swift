import XCTest
@testable import MarketapSDK

private class ClickIdImmediateServerTime: ServerTimeManagerProtocol {
    func withServerTime(completion: @escaping (Date?) -> Void) {
        completion(Date())
    }
}

private class ClickIdCapturingAPI: MarketapAPIProtocol {
    var sentEvents: [(name: String, properties: [String: Any])] = []

    func get<T: Decodable>(baseURL: MarketapAPI.BaseURL, path: String, queryItems: [URLQueryItem]?, responseType: T.Type, completion: ((Result<T, MarketapError>) -> Void)?) {
        completion?(.failure(.serverError(statusCode: 500)))
    }

    func request<T: Decodable, U: Encodable>(baseURL: MarketapAPI.BaseURL, path: String, body: U, responseType: T.Type, completion: ((Result<T, MarketapError>) -> Void)?) {
        completion?(.failure(.serverError(statusCode: 500)))
    }

    func requestWithoutResponse<U: Encodable>(baseURL: MarketapAPI.BaseURL, path: String, body: U, completion: ((Result<Void, MarketapError>) -> Void)?) {
        if path.hasPrefix("/v1/client/events?"),
           let data = try? JSONEncoder().encode(body),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let name = json["name"] as? String {
            sentEvents.append((name, json["properties"] as? [String: Any] ?? [:]))
        }
        completion?(.success(()))
    }
}

final class ClickIdTests: XCTestCase {
    private let clid = "8f3a1c2e-4b5d-4e6f-8a9b-0c1d2e3f4a5b"
    private let other = "11111111-2222-4333-8444-555555555555"
    private var cache: MockMarketapCache!
    private var clock = Date(timeIntervalSince1970: 1_000_000)

    override func setUp() {
        super.setUp()
        cache = MockMarketapCache()
    }

    private func makeStore(isEnabled: @escaping () -> Bool = { true }) -> ClickIdStore {
        ClickIdStore(cache: cache, now: { [unowned self] in self.clock }, isEnabled: isEnabled)
    }

    func testClickIdFromHttpsAndAppSchemeUrl() {
        XCTAssertEqual(ClickIdStore.clickId(fromUrl: "https://shop.com/p/1?utm_source=kakao&mkt_clid=\(clid)"), clid)
        XCTAssertEqual(ClickIdStore.clickId(fromUrl: "myapp://product/1?mkt_clid=\(clid)&id=3"), clid)
    }

    func testClickIdMissingOrNotUuidIsNil() {
        XCTAssertNil(ClickIdStore.clickId(fromUrl: "https://shop.com/p/1?utm_source=kakao"))
        XCTAssertNil(ClickIdStore.clickId(fromUrl: "https://shop.com/p/1?mkt_clid="))
        XCTAssertNil(ClickIdStore.clickId(fromUrl: "https://shop.com/p/1?mkt_clid=abc"))
        XCTAssertNil(ClickIdStore.clickId(fromUrl: "not a url"))
    }

    func testPendingClickIdGoesToAllEventsInSameSession() {
        let store = makeStore()
        store.setPending(clid, receivedAt: clock)

        XCTAssertEqual(store.apply(["a": 1], sessionId: "s1")["mkt_clid"] as? String, clid)
        XCTAssertEqual(store.apply(["a": 2], sessionId: "s1")["mkt_clid"] as? String, clid)
    }

    func testNewSessionDoesNotTakeClickId() {
        let store = makeStore()
        store.setPending(clid, receivedAt: clock)
        _ = store.apply([:], sessionId: "s1")

        XCTAssertNil(store.apply([:], sessionId: "s2")["mkt_clid"])
    }

    func testOpeningDoesNotConsumePending() {
        let store = makeStore()
        store.setPending(clid, receivedAt: clock)

        XCTAssertEqual(store.opening([:]), ["mkt_clid": clid])
        XCTAssertEqual(store.apply([:], sessionId: "s1")["mkt_clid"] as? String, clid)
    }

    func testPendingExpiresThirtyMinutesAfterReceived() {
        let store = makeStore()
        store.setPending(clid, receivedAt: clock.addingTimeInterval(-1801))

        XCTAssertNil(store.apply(["a": 1], sessionId: "s1")["mkt_clid"])
    }

    func testClickIdReceivedWhileCollectionStoppedIsNotStored() {
        var enabled = false
        let store = makeStore(isEnabled: { enabled })
        store.setPending(clid, receivedAt: clock)
        enabled = true

        XCTAssertNil(store.apply(["a": 1], sessionId: "s1")["mkt_clid"])
    }

    func testCollectionStopHidesClickIdUntilResumed() {
        var enabled = true
        let store = makeStore(isEnabled: { enabled })
        store.setPending(clid, receivedAt: clock)
        _ = store.apply([:], sessionId: "s1")
        enabled = false

        XCTAssertNil(store.apply(["a": 1], sessionId: "s1")["mkt_clid"])
        XCTAssertEqual(store.opening([:]), [:])
        enabled = true
        XCTAssertEqual(store.apply(["a": 1], sessionId: "s1")["mkt_clid"] as? String, clid)
    }

    func testClickIdOnEventReplacesStoredForLaterEvents() {
        let store = makeStore()
        store.setPending(clid, receivedAt: clock)
        _ = store.apply([:], sessionId: "s1")

        XCTAssertEqual(store.apply(["mkt_clid": other], sessionId: "s1")["mkt_clid"] as? String, other)
        XCTAssertEqual(store.apply([:], sessionId: "s1")["mkt_clid"] as? String, other)
    }

    func testLatestLinkWins() {
        let store = makeStore()
        store.setPending(clid, receivedAt: clock)
        store.setPending(other, receivedAt: clock)

        XCTAssertEqual(store.apply([:], sessionId: "s1")["mkt_clid"] as? String, other)
    }

    func testOlderLinkDeliveredLateDoesNotOverwriteNewer() {
        let store = makeStore()
        store.setPending(other, receivedAt: clock)
        store.setPending(clid, receivedAt: clock.addingTimeInterval(-1))

        XCTAssertEqual(store.apply([:], sessionId: "s1")["mkt_clid"] as? String, other)
    }

    func testEventServiceSendsClickIdOnSessionStartAndLaterEvents() {
        let api = ClickIdCapturingAPI()
        let defaults = makeIsolatedDefaults(self)
        let policyStore = RemotePolicyStore(projectId: cache.projectId, defaults: defaults)
        let service = EventService(api: api, cache: cache, serverTimeManager: ClickIdImmediateServerTime(), defaults: defaults, policyStore: policyStore)
        service.userQueue.sync {}

        service.setPendingClickId(clid, receivedAt: Date())
        service.trackEvent(eventName: "mkt_page_view", eventProperties: ["a": 1])
        service.trackEvent(eventName: "mkt_add_to_cart", eventProperties: [:])

        XCTAssertEqual(api.sentEvents.map { $0.name }, ["mkt_session_start", "mkt_page_view", "mkt_add_to_cart"])
        XCTAssertEqual(api.sentEvents.map { $0.properties["mkt_clid"] as? String }, [clid, clid, clid])
    }
}
