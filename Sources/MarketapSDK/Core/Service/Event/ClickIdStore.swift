import Foundation

final class ClickIdStore {
    static let key = "mkt_clid"
    static let pendingTTL: TimeInterval = 1800
    private static let messageEvents: Set<String> = ["mkt_delivery_message", "mkt_click_message", "mkt_push_impression"]

    private struct Pending: Codable {
        let clickId: String
        let at: Date
    }

    private static let pendingKey = "marketap_click_id_pending"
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

    func apply(eventName: String, _ properties: [String: Any]) -> [String: Any] {
        guard !Self.messageEvents.contains(eventName), let pending = readPending(), isEnabled() else { return properties }
        guard let existing = properties[Self.key] as? String, !existing.isEmpty else {
            cache.clearObject(forKey: Self.pendingKey)
            var result = properties
            result[Self.key] = pending
            return result
        }
        if existing == pending { cache.clearObject(forKey: Self.pendingKey) }
        return properties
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
