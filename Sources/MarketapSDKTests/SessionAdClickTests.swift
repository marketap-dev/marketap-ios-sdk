import XCTest
@testable import MarketapSDK

private class AdClickServerTime: ServerTimeManagerProtocol {
    func withServerTime(completion: @escaping (Date?) -> Void) {
        completion(Date())
    }
}

private class AdClickCapturingAPI: MarketapAPIProtocol {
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

final class SessionAdClickTests: XCTestCase {
    private var cache: MockMarketapCache!
    private var clock = Date(timeIntervalSince1970: 1_000_000)

    override func setUp() {
        super.setUp()
        cache = MockMarketapCache()
    }

    private func makeStore(isEnabled: @escaping () -> Bool = { true }) -> SessionAdClickStore {
        SessionAdClickStore(cache: cache, now: { [unowned self] in self.clock }, isEnabled: isEnabled)
    }

    func testDetectsMediaAndCampaignId() {
        XCTAssertEqual(SessionAdClickStore.adClick(fromUrl: "https://shop.com/p/1?fbclid=IwAR0&utm_id=120200000001"),
                       ["mkt_session_ad_click": "meta", "mkt_session_ad_campaign_id": "120200000001"])
        XCTAssertEqual(SessionAdClickStore.adClick(fromUrl: "myapp://product/1?gad_source=1&gad_campaignid=2233&gbraid=abc"),
                       ["mkt_session_ad_click": "google", "mkt_session_ad_campaign_id": "2233"])
        XCTAssertEqual(SessionAdClickStore.adClick(fromUrl: "https://shop.com/?n_media=27758&n_ad_group=grp-a0000001"),
                       ["mkt_session_ad_click": "naver_sa", "mkt_session_ad_campaign_id": "grp-a0000001"])
        XCTAssertEqual(SessionAdClickStore.adClick(fromUrl: "https://shop.com/?ttclid=x"), ["mkt_session_ad_click": "tiktok"])
        XCTAssertEqual(SessionAdClickStore.adClick(fromUrl: "https://shop.com/?cto_pld=x"), ["mkt_session_ad_click": "criteo"])
        XCTAssertEqual(SessionAdClickStore.adClick(fromUrl: "https://shop.com/?kclid=a1B2-c_3"), ["mkt_session_ad_click": "kakao"])
    }

    func testAdClickFromValuesAcceptsKnownMediaOnly() {
        XCTAssertEqual(SessionAdClickStore.adClick(media: "google", campaignId: "2233"),
                       ["mkt_session_ad_click": "google", "mkt_session_ad_campaign_id": "2233"])
        XCTAssertEqual(SessionAdClickStore.adClick(media: "meta", campaignId: "abc"), ["mkt_session_ad_click": "meta"])
        XCTAssertEqual(SessionAdClickStore.adClick(media: "tiktok", campaignId: "123"), ["mkt_session_ad_click": "tiktok"])
        XCTAssertEqual(SessionAdClickStore.adClick(media: "kakao", campaignId: "123"), ["mkt_session_ad_click": "kakao"])
        XCTAssertEqual(SessionAdClickStore.adClick(media: "naver_gfa", campaignId: "123"), [:])
        XCTAssertEqual(SessionAdClickStore.adClick(media: "meta", campaignId: "120248788348160418_v2_s02"),
                       ["mkt_session_ad_click": "meta", "mkt_session_ad_campaign_id": "120248788348160418"])
        XCTAssertEqual(SessionAdClickStore.adClick(media: nil, campaignId: nil), [:])
    }

    func testFirstRuleWinsWhenSeveralMediaParamsExist() {
        XCTAssertEqual(SessionAdClickStore.adClick(fromUrl: "https://shop.com/?gclid=g&fbclid=f"), ["mkt_session_ad_click": "meta"])
    }

    func testNotAdClick() {
        XCTAssertEqual(SessionAdClickStore.adClick(fromUrl: "https://shop.com/?utm_source=meta&utm_id=123"), [:])
        XCTAssertEqual(SessionAdClickStore.adClick(fromUrl: "https://shop.com/?NaPm=ct%3Dabc"), [:])
        XCTAssertEqual(SessionAdClickStore.adClick(fromUrl: "https://shop.com/?fbclid="), [:])
        XCTAssertEqual(SessionAdClickStore.adClick(fromUrl: "not a url"), [:])
    }

    func testFirstNonEmptyValueWins() {
        XCTAssertEqual(SessionAdClickStore.adClick(fromUrl: "https://shop.com/?fbclid=&fbclid=f&utm_id=&utm_id=77"),
                       ["mkt_session_ad_click": "meta", "mkt_session_ad_campaign_id": "77"])
    }

    func testInvalidCampaignIdKeepsOnlyMedia() {
        XCTAssertEqual(SessionAdClickStore.adClick(fromUrl: "https://shop.com/?fbclid=f&utm_id=abc"), ["mkt_session_ad_click": "meta"])
        XCTAssertEqual(SessionAdClickStore.adClick(fromUrl: "https://shop.com/?n_media=1&n_ad_group=%EA%B0%80"), ["mkt_session_ad_click": "naver_sa"])
        XCTAssertEqual(SessionAdClickStore.adClick(fromUrl: "https://shop.com/?fbclid=f&utm_id=123%0A"), ["mkt_session_ad_click": "meta"])
        XCTAssertEqual(SessionAdClickStore.adClick(fromUrl: "https://shop.com/?gclid=g&gad_campaignid=%D9%A1%D9%A2"), ["mkt_session_ad_click": "google"])
    }

    func testMetaUtmIdWithSuffixKeepsLeadingCampaignId() {
        XCTAssertEqual(SessionAdClickStore.adClick(fromUrl: "https://shop.com/?fbclid=f&utm_id=120248788348160418_v2_s02_i97938973_af2"),
                       ["mkt_session_ad_click": "meta", "mkt_session_ad_campaign_id": "120248788348160418"])
        let metaOnly = ["mkt_session_ad_click": "meta"]
        XCTAssertEqual(SessionAdClickStore.adClick(fromUrl: "https://shop.com/?fbclid=f&utm_id=2024_spring"), metaOnly)
        XCTAssertEqual(SessionAdClickStore.adClick(fromUrl: "https://shop.com/?fbclid=f&utm_id=120248788348160418-v2"), metaOnly)
        XCTAssertEqual(SessionAdClickStore.adClick(fromUrl: "https://shop.com/?fbclid=f&utm_id=" + String(repeating: "1", count: 31) + "_v2"), metaOnly)
        XCTAssertEqual(SessionAdClickStore.adClick(fromUrl: "https://shop.com/?fbclid=f&utm_id=" + String(repeating: "%D9%A1", count: 18) + "_v2"), metaOnly)
    }

    func testEncodedClickParamInsideValueIsIgnored() {
        XCTAssertEqual(SessionAdClickStore.adClick(fromUrl: "https://shop.com/login?returnUrl=%2Fp%3Fgclid%3Dabc"), [:])
    }

    func testPendingClickBindsToNextSessionAndStaysInThatSession() {
        let store = makeStore()
        store.setPending(SessionAdClickStore.adClick(fromUrl: "myapp://p/1?fbclid=f&utm_id=99"))

        let first = store.apply(["a": 1], sessionId: "s1")
        XCTAssertEqual(first["mkt_session_ad_click"] as? String, "meta")
        XCTAssertEqual(first["mkt_session_ad_campaign_id"] as? String, "99")
        XCTAssertEqual(store.apply([:], sessionId: "s1")["mkt_session_ad_click"] as? String, "meta")
        XCTAssertNil(store.apply([:], sessionId: "s2")["mkt_session_ad_click"])
    }

    func testNewClickReplacesWholeSet() {
        let store = makeStore()
        store.setPending(SessionAdClickStore.adClick(fromUrl: "myapp://p?fbclid=f&utm_id=99"))
        _ = store.apply([:], sessionId: "s1")
        store.setPending(SessionAdClickStore.adClick(fromUrl: "myapp://p?gclid=g"))

        let result = store.apply([:], sessionId: "s1")
        XCTAssertEqual(result["mkt_session_ad_click"] as? String, "google")
        XCTAssertNil(result["mkt_session_ad_campaign_id"])
    }

    func testOpeningDoesNotConsumePending() {
        let store = makeStore()
        store.setPending(["mkt_session_ad_click": "meta"])

        XCTAssertEqual(store.opening(), ["mkt_session_ad_click": "meta"])
        XCTAssertEqual(store.apply([:], sessionId: "s1")["mkt_session_ad_click"] as? String, "meta")
        XCTAssertEqual(store.opening(), [:])
    }

    func testPendingExpiresAfter30Minutes() {
        let store = makeStore()
        store.setPending(["mkt_session_ad_click": "meta"])
        clock = clock.addingTimeInterval(1801)

        XCTAssertNil(store.apply([:], sessionId: "s1")["mkt_session_ad_click"])
    }

    private func policyPayload(_ json: String) -> AnyCodable {
        try! JSONDecoder().decode(AnyCodable.self, from: Data(json.utf8))
    }

    private func makeService(defaults: UserDefaults, policyStore: RemotePolicyStore? = nil) -> (EventService, AdClickCapturingAPI) {
        let api = AdClickCapturingAPI()
        let service = EventService(api: api, cache: cache, serverTimeManager: AdClickServerTime(), defaults: defaults, policyStore: policyStore)
        service.userQueue.sync {}
        return (service, api)
    }

    func testPendingClickGoesToSessionStartAndLaterEvents() {
        let (service, api) = makeService(defaults: makeIsolatedDefaults(self))

        service.setPendingAdClick(["mkt_session_ad_click": "google", "mkt_session_ad_campaign_id": "2233"])
        service.trackEvent(eventName: "mkt_page_view", eventProperties: [:])
        service.trackEvent(eventName: "mkt_add_to_cart", eventProperties: [:])

        XCTAssertEqual(api.sentEvents.map { $0.name }, ["mkt_session_start", "mkt_page_view", "mkt_add_to_cart"])
        for event in api.sentEvents {
            XCTAssertEqual(event.properties["mkt_session_ad_click"] as? String, "google", event.name)
            XCTAssertEqual(event.properties["mkt_session_ad_campaign_id"] as? String, "2233", event.name)
        }
    }

    func testRemotePolicySessionAdClickStopTurnsItOff() {
        let defaults = makeIsolatedDefaults(self)
        let policyStore = RemotePolicyStore(projectId: UUID().uuidString, defaults: defaults)
        let (service, api) = makeService(defaults: defaults, policyStore: policyStore)

        service.setPendingAdClick(["mkt_session_ad_click": "meta"])
        service.trackEvent(eventName: "mkt_page_view", eventProperties: [:])
        XCTAssertEqual(api.sentEvents.last?.properties["mkt_session_ad_click"] as? String, "meta")

        policyStore.received(policyPayload("{\"version\":1,\"revision\":2,\"sessionAdClick\":{\"mode\":\"stop\"}}"))
        service.trackEvent(eventName: "mkt_add_to_cart", eventProperties: [:])
        XCTAssertNil(api.sentEvents.last?.properties["mkt_session_ad_click"])
    }

    func testSetAttributionAppliesOnlyGivenValues() {
        _ = Marketap.takeUtmBeforeInit(); _ = Marketap.takeAdClickBeforeInit()
        defer { _ = Marketap.takeUtmBeforeInit(); _ = Marketap.takeAdClickBeforeInit() }

        Marketap.setAttribution(media: "google", campaignId: "2233", utmSource: "google", utmCampaign: "winter", utmTerm: "")
        XCTAssertEqual(Marketap.takeAdClickBeforeInit(), ["mkt_session_ad_click": "google", "mkt_session_ad_campaign_id": "2233"])
        XCTAssertEqual(Marketap.takeUtmBeforeInit(), ["mkt_utm_source": "google", "mkt_utm_campaign": "winter"])

        Marketap.setAttribution(media: "naver_gfa", utmMedium: "cpc")
        XCTAssertNil(Marketap.takeAdClickBeforeInit())
        XCTAssertEqual(Marketap.takeUtmBeforeInit(), ["mkt_utm_medium": "cpc"])

        Marketap.setUtm(source: "naver")
        XCTAssertEqual(Marketap.takeUtmBeforeInit(), ["mkt_utm_source": "naver"])
        XCTAssertNil(Marketap.takeAdClickBeforeInit())
    }
}
