import Foundation

/// 세션에서 마지막으로 들어온 광고 클릭의 매체와 캠페인 ID.
///
/// `setPending` 으로 받은 광고 클릭을 다음 이벤트가 속한 세션에 묶고, 같은 세션의 이후 이벤트에
/// `mkt_session_ad_click`·`mkt_session_ad_campaign_id` 로 붙인다. 클릭 ID 값 자체는 저장하지 않는다.
/// 세션이 바뀌면 이전 클릭은 쓰지 않는다. 판정 규칙은 웹 SDK 와 같다.
///
/// 원격 정책 sessionAdClick 이 중지면 `isEnabled` 가 false 이고, 그동안은 저장도 부착도 하지 않는다.
final class SessionAdClickStore {
    /// 세션에서 마지막으로 들어온 광고 클릭의 매체. 서버의 사전 정의 이벤트 속성 이름과 같다.
    static let adClickKey = "mkt_session_ad_click"
    /// 그 광고 클릭의 캠페인(네이버는 광고그룹) ID. 매체가 링크에 붙여 줄 때만 있다.
    static let adCampaignIdKey = "mkt_session_ad_campaign_id"

    /// 보관한 광고 클릭을 다음 이벤트에 넘길 수 있는 시간. 세션 만료 시간과 같다.
    static let pendingTTL: TimeInterval = 1800

    private struct Rule {
        let media: String
        /// 이 중 하나라도 링크에 있으면 이 매체 클릭
        let clickParams: [String]
        /// 캠페인 ID 를 담는 파라미터
        var campaignParam: String? = nil
        /// 파라미터 값에서 캠페인 ID 를 꺼낸다. 형식이 아니면 nil
        var campaignId: ((String) -> String?)? = nil
    }

    /// 매체가 광고 클릭 링크에 자동으로 붙이는 파라미터. 위에서부터 판정한다. 웹 SDK 와 같은 규칙이다.
    /// 캠페인 ID 형식은 ASCII 로만 받는다. ICU 의 `\d` 는 유니코드 숫자도, `$` 는 끝 개행 앞도 허용하기 때문이다.
    /// 메타 fbclid 는 오가닉 게시물·공유 링크에도 붙어 meta 에는 오가닉 유입이 섞인다.
    /// 카카오 kclid 는 광고주가 캠페인에서 '카카오 클릭 ID' 를 켰을 때만 붙는다.
    private static let rules: [Rule] = [
        Rule(media: "meta", clickParams: ["fbclid"], campaignParam: "utm_id", campaignId: metaCampaignId),
        Rule(media: "google", clickParams: ["gclid", "gbraid", "wbraid", "gad_source"], campaignParam: "gad_campaignid", campaignId: matchWhole("^[0-9]{1,30}\\z")),
        Rule(media: "naver_sa", clickParams: ["n_media"], campaignParam: "n_ad_group", campaignId: matchWhole("^[A-Za-z0-9_-]{1,64}\\z")),
        Rule(media: "tiktok", clickParams: ["ttclid"]),
        Rule(media: "criteo", clickParams: ["cto_pld"]),
        Rule(media: "kakao", clickParams: ["kclid"]),
    ]

    private static func matchWhole(_ pattern: String) -> (String) -> String? {
        return { value in value.range(of: pattern, options: .regularExpression) != nil ? value : nil }
    }

    /// 메타 utm_id 는 숫자 캠페인 ID 이거나, 캠페인 ID 뒤에 '_' 와 다른 값을 이어 붙인 형식이다(예 120248788348160418_v2_s02).
    /// 뒤에 붙은 형식은 광고주 값(예 2024_spring)과 구분하려고 앞 숫자가 메타 ID 길이(15자리 이상)일 때만 쓴다.
    private static func metaCampaignId(_ value: String) -> String? {
        if value.range(of: "^[0-9]{1,30}\\z", options: .regularExpression) != nil { return value }
        guard let range = value.range(of: "^[0-9]{15,30}_", options: .regularExpression) else { return nil }
        return String(value[range].dropLast())
    }

    private struct Stored: Codable {
        let sessionId: String
        let click: [String: String]
    }

    private struct Pending: Codable {
        let click: [String: String]
        let at: Date
    }

    private static let storageKey = "marketap_session_ad_click"
    private static let pendingKey = "marketap_session_ad_click_pending"
    private let cache: MarketapCacheProtocol
    private let now: () -> Date
    private let isEnabled: () -> Bool
    private let lock = NSLock()

    init(cache: MarketapCacheProtocol, now: @escaping () -> Date = Date.init, isEnabled: @escaping () -> Bool = { true }) {
        self.cache = cache
        self.now = now
        self.isEnabled = isEnabled
    }

    /// 다음 이벤트에 넘길 광고 클릭으로 보관한다. 이벤트를 보내지 않는다.
    func setPending(_ click: [String: String]) {
        guard isEnabled() else { return }
        let picked = Self.pick(click)
        guard !picked.isEmpty else { return }
        lock.lock(); defer { lock.unlock() }
        cache.saveCodableObject(Pending(click: picked, at: now()), key: Self.pendingKey)
    }

    /// 세션을 여는 이벤트가 세션 시작 이벤트에 넘겨줄 광고 클릭. 보관 중인 값을 소비하지 않는다.
    func opening() -> [String: String] {
        guard isEnabled() else { return [:] }
        lock.lock(); defer { lock.unlock() }
        return readPending()
    }

    func apply(_ properties: [String: Any], sessionId: String) -> [String: Any] {
        guard isEnabled() else { return properties }
        lock.lock(); defer { lock.unlock() }
        let incoming = readPending()
        if !incoming.isEmpty {
            cache.saveCodableObject(Stored(sessionId: sessionId, click: incoming), key: Self.storageKey)
            cache.clearObject(forKey: Self.pendingKey)
            return properties.merging(incoming) { _, new in new }
        }
        return properties.merging(storedLocked(sessionId: sessionId)) { _, new in new }
    }

    private func storedLocked(sessionId: String) -> [String: String] {
        guard let stored: Stored = cache.loadCodableObject(forKey: Self.storageKey),
              stored.sessionId == sessionId else { return [:] }
        return Self.pick(stored.click)
    }

    private func readPending() -> [String: String] {
        guard let pending: Pending = cache.loadCodableObject(forKey: Self.pendingKey) else { return [:] }
        guard now().timeIntervalSince(pending.at) <= Self.pendingTTL else {
            cache.clearObject(forKey: Self.pendingKey)
            return [:]
        }
        return Self.pick(pending.click)
    }

    private static func pick(_ source: [String: String]) -> [String: String] {
        guard let media = source[adClickKey], !media.isEmpty else { return [:] }
        var result = [adClickKey: media]
        if let campaignId = source[adCampaignIdKey], !campaignId.isEmpty {
            result[adCampaignIdKey] = campaignId
        }
        return result
    }

    /// 링크의 쿼리 파라미터로 광고 클릭을 판정한다. 광고 클릭이 아니거나 해석할 수 없는 링크면 빈 값이다.
    static func adClick(fromUrl url: String) -> [String: String] {
        guard let items = URLComponents(string: url.trimmingCharacters(in: .whitespaces))?.queryItems else { return [:] }
        // 같은 키가 여러 번 오면(빈 값 뒤에 실제 값 등) 비어 있지 않은 첫 값을 쓴다
        func firstValue(_ name: String) -> String? {
            items.first(where: { $0.name == name && !($0.value ?? "").isEmpty })?.value
        }
        guard let rule = rules.first(where: { rule in rule.clickParams.contains { firstValue($0) != nil } }) else {
            return [:]
        }
        return click(rule, campaignId: rule.campaignParam.flatMap { firstValue($0) })
    }

    /// 링크 없이 받은 매체와 캠페인 ID 로 광고 클릭을 만든다. 정해진 매체가 아니면 빈 값이고,
    /// 캠페인 ID 는 그 매체의 형식에 맞을 때만 남긴다.
    static func adClick(media: String?, campaignId: String?) -> [String: String] {
        guard let rule = rules.first(where: { $0.media == media }) else { return [:] }
        return click(rule, campaignId: campaignId)
    }

    private static func click(_ rule: Rule, campaignId: String?) -> [String: String] {
        var click = [adClickKey: rule.media]
        if let extract = rule.campaignId, let raw = campaignId, let validId = extract(raw) {
            click[adCampaignIdKey] = validId
        }
        return click
    }
}
