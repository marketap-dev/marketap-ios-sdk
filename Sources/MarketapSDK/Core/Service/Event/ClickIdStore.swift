import Foundation

final class ClickIdStore {
    static let key = "mkt_clid"
    static let pendingTTL: TimeInterval = 1800

    private struct Pending: Codable {
        let clickId: String
        let at: Date
    }

    private struct Stored: Codable {
        let sessionId: String
        let clickId: String
    }

    private static let pendingKey = "marketap_click_id_pending"
    private static let storageKey = "marketap_click_id"
    private let cache: MarketapCacheProtocol
    private let now: () -> Date
    private let isEnabled: () -> Bool

    init(cache: MarketapCacheProtocol, now: @escaping () -> Date = Date.init, isEnabled: @escaping () -> Bool = { true }) {
        self.cache = cache
        self.now = now
        self.isEnabled = isEnabled
    }

    func setPending(_ clickId: String, receivedAt: Date) {
        guard isEnabled() else { return }
        if let stored: Pending = cache.loadCodableObject(forKey: Self.pendingKey), stored.at > receivedAt, stored.at <= now() { return }
        cache.saveCodableObject(Pending(clickId: clickId, at: receivedAt), key: Self.pendingKey)
    }

    func opening(_ properties: [String: Any]) -> [String: String] {
        guard isEnabled(), let clickId = Self.eventClickId(properties) ?? readPending() else { return [:] }
        return [Self.key: clickId]
    }

    func apply(_ properties: [String: Any], sessionId: String) -> [String: Any] {
        guard isEnabled() else { return properties }
        if let incoming = Self.eventClickId(properties) ?? readPending() {
            let current: Stored? = cache.loadCodableObject(forKey: Self.storageKey)
            if current?.sessionId != sessionId || current?.clickId != incoming {
                cache.saveCodableObject(Stored(sessionId: sessionId, clickId: incoming), key: Self.storageKey)
            }
            let pending: Pending? = cache.loadCodableObject(forKey: Self.pendingKey)
            if pending != nil { cache.clearObject(forKey: Self.pendingKey) }
            var result = properties
            result[Self.key] = incoming
            return result
        }
        guard let stored: Stored = cache.loadCodableObject(forKey: Self.storageKey), stored.sessionId == sessionId else {
            return properties
        }
        var result = properties
        result[Self.key] = stored.clickId
        return result
    }

    private static func eventClickId(_ properties: [String: Any]) -> String? {
        guard let value = properties[key] as? String, !value.isEmpty else { return nil }
        return value
    }

    private func readPending() -> String? {
        guard let pending: Pending = cache.loadCodableObject(forKey: Self.pendingKey) else { return nil }
        guard now().timeIntervalSince(pending.at) <= Self.pendingTTL else {
            cache.clearObject(forKey: Self.pendingKey)
            return nil
        }
        return pending.clickId
    }

    static func clickId(fromUrl url: String) -> String? {
        guard let items = URLComponents(string: url.trimmingCharacters(in: .whitespaces))?.queryItems,
              let value = items.first(where: { $0.name == key })?.value,
              UUID(uuidString: value) != nil else { return nil }
        return value
    }
}
