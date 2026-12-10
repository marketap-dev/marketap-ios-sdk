//
//  EventService.swift
//  MarketapSDK
//
//  Created by 이동현 on 2/14/25.
//

import Foundation

final class EventService: EventServiceProtocol {
    static let failedEventsKey = "EventService_failedEvents"
    static let lastSentDeviceRequestKey = "EventService_lastSentDeviceRequest"
    static let lastSentDeviceRequestAtKey = "EventService_lastSentDeviceRequestAt"
    static let deviceRequestTTL: TimeInterval = 24 * 60 * 60
    static let pendingUserProfileKey = "EventService_pendingUserProfile"
    static let pendingDeviceProfileKey = "EventService_pendingDeviceProfile"

    static let failedDataSize = 100

    let api: MarketapAPIProtocol
    private let cache: MarketapCacheProtocol
    /// 세션 타이밍(마지막 이벤트 시각) 전용 저장소. 기본은 표준 저장소, 테스트만 격리 suite.
    /// 디바이스 전송 dedupe 상태는 여기 두지 않는다 — 스냅샷이 `cache` 에 있어서
    /// 저장소가 갈리면 TTL 판단이 깨진다(#13).
    let defaults: UserDefaults
    weak var delegate: EventServiceDelegate?
    private var lastSentDeviceRequest: UpdateDeviceRequest?

    private var projectId: String {
        cache.projectId
    }

    let eventQueue = DispatchQueue(label: "com.marketap.events", attributes: .concurrent)
    // serial queue: user profile과 device profile 직렬 처리 (최신 상태만 유효)
    let userQueue = DispatchQueue(label: "com.marketap.user")

    let failedEventsStorage: DataStorageManager<BulkEvent>
    let serverTimeManager: ServerTimeManagerProtocol
    let policyStore: RemotePolicyStore
    private let sessionUtmStore: SessionUtmStore
    private let clickIdStore: ClickIdStore
    private let sessionAdClickStore: SessionAdClickStore

    init(
        api: MarketapAPIProtocol,
        cache: MarketapCacheProtocol,
        serverTimeManager: ServerTimeManagerProtocol? = nil,
        defaults: UserDefaults = .standard,
        policyStore: RemotePolicyStore? = nil
    ) {
        self.api = api
        self.cache = cache
        self.defaults = defaults
        let policyStore = policyStore ?? RemotePolicyStore(projectId: cache.projectId, defaults: defaults)
        self.policyStore = policyStore
        self.sessionUtmStore = SessionUtmStore(cache: cache, isEnabled: { policyStore.isAllowed(.sessionUtm) })
        self.clickIdStore = ClickIdStore(cache: cache, isEnabled: { policyStore.isAllowed(.collection) })
        self.sessionAdClickStore = SessionAdClickStore(cache: cache, isEnabled: { policyStore.isAllowed(.sessionAdClick) })
        self.serverTimeManager = serverTimeManager ?? ServerTimeManager(api: api, projectId: cache.projectId, policyStore: policyStore)

        self.failedEventsStorage = DataStorageManager<BulkEvent>(
            cache: cache,
            storageKey: Self.failedEventsKey,
            queueLabel: "com.marketap.events",
            maxStorageSize: Self.failedDataSize
        )

        policyStore.onCollectionStopped = { [weak self] in self?.discardCollectedData() }
        if !policyStore.isAllowed(.collection) { discardCollectedData() }
        sendFailedEventsIfNeeded()
        userQueue.async { [weak self] in
            self?.checkUserQueue()
            self?.checkDeviceQueue()
        }
        self.serverTimeManager.withServerTime { _ in }
    }

    func setPushToken(token: String) {
        updateDevice(pushToken: token)
    }

    func setDeviceOptIn(optIn: Bool?) {
        if let optIn = optIn {
            updateDevice(optIn: optIn)
        } else {
            updateDevice(clearOptIn: true)
        }
    }

    func identify(userId: String, userProperties: [String: Any]?) {
        let previousUserId = cache.userId
        let userIdChanged = previousUserId != userId
        cache.saveUserId(userId)

        let request = UpdateProfileRequest(
            userId: userId,
            properties: userProperties.map(supportedUserProperties)?.toAnyCodable(),
            device: cache.device.makeRequest()
        )
        updateProfile(request: request)

        if userIdChanged {
            delegate?.handleUserIdChanged(fromAnonymous: previousUserId == nil)
        }
    }

    func setUserProperties(
        userProperties: [String : Any],
        userId: String? = nil,
    ) {
        guard let currentUserId = userId ?? cache.userId else { return }
        let request = UpdateProfileRequest(
            userId: currentUserId,
            properties: supportedUserProperties(userProperties).toAnyCodable(),
            device: cache.device.makeRequest()
        )
        updateProfile(request: request)
    }

    /// 유저 속성은 보낼 수 없는 값을 가진 속성만 빼고 나머지를 보낸다.
    private func supportedUserProperties(_ properties: [String: Any]) -> [String: Any] {
        return PropertyValidation.supportedProperties(properties) { name in
            MarketapLogger.error("user property \"\(name)\" is not sent: unsupported value")
        }
    }

    func flushUser() {
        let userIdChanged = cache.userId != nil

        cache.saveUserId(nil)
        updateDevice(removeUserId: true)

        if userIdChanged {
            delegate?.handleUserIdChanged(fromAnonymous: false)
        }
    }

    func setPendingUtm(_ utm: [String: String]) {
        sessionUtmStore.setPending(utm)
    }

    func setPendingClickId(_ clickId: String, receivedAt: Date) {
        clickIdStore.setPending(clickId, receivedAt: receivedAt)
    }

    func setPendingAdClick(_ click: [String: String]) {
        sessionAdClickStore.setPending(click)
    }

    func trackEvent(
        eventName: String,
        eventProperties: [String: Any]?,
        userId: String? = nil,
        id: String? = nil,
        timestamp: Date? = nil,
        origin: InAppWebOrigin? = nil
    ) {
        if let unsupported = PropertyValidation.unsupportedPropertyName(in: eventProperties) {
            MarketapLogger.error(
                "event \"\(eventName)\" is not sent: property \"\(unsupported)\" has an unsupported value"
            )
            return
        }
        let device = cache.device
        var properties = eventProperties ?? [:]
        let sdkIntegrationState = SdkIntegrationState.toJsonString()

        let currentTime = Date()
        let lastEventTimestamp = defaults.double(forKey: "marketap_last_event_time")
        let timeInterval = currentTime.timeIntervalSince1970 - lastEventTimestamp

        if timeInterval > 1800 || lastEventTimestamp == 0 {
            let newSessionId = UUID().uuidString
            cache.sessionId = newSessionId
            MarketapLogger.debug("session start: \(newSessionId)")

            // 세션을 여는 이벤트의 UTM은 세션 시작 이벤트에도 세션 UTM으로 실어야 세션 단위 조건에 잡힌다.
            var sessionStartProperties: [String: Any] = sessionUtmStore.openingSessionUtm(properties)
                .merging(clickIdStore.opening(properties)) { _, new in new }
                .merging(sessionAdClickStore.opening()) { _, new in new }
            sessionStartProperties["mkt_session_id"] = newSessionId
            sessionStartProperties["sdk_integration_state"] = sdkIntegrationState

            let event = IngestEventRequest(
                id: UUID().uuidString,
                name: "mkt_session_start",
                userId: userId ?? cache.userId,
                device: device.makeRequest(),
                properties: sessionStartProperties.toAnyCodable()
            )
            track(request: event)
        }

        let sessionId = cache.sessionId
        properties["mkt_session_id"] = sessionId
        properties = sessionUtmStore.apply(properties, sessionId: sessionId)
        properties = clickIdStore.apply(properties, sessionId: sessionId)
        properties = sessionAdClickStore.apply(properties, sessionId: sessionId)
        properties["sdk_integration_state"] = sdkIntegrationState
        let eventTimestamp = timestamp ?? Date()

        let event = IngestEventRequest(
            id: id ?? UUID().uuidString,
            name: eventName,
            userId: cache.userId,
            device: device.makeRequest(),
            properties: properties.toAnyCodable(),
            timestamp: eventTimestamp
        )

        defaults.set(eventTimestamp.timeIntervalSince1970, forKey: "marketap_last_event_time")

        track(request: event)
        delegate?.onEvent(eventRequest: event, device: device, origin: origin)
    }


    func updateDevice(pushToken: String? = nil, optIn: Bool? = nil, removeUserId: Bool = false, clearOptIn: Bool = false) {
        cache.updateDevice(pushToken: pushToken, optIn: optIn, clearOptIn: clearOptIn)
        let updatedDevice = cache.device.makeRequest(removeUserId: removeUserId)

        if updatedDevice == lastSentDeviceRequest {
            return
        }

        let storedRequest: UpdateDeviceRequest? = cache.loadCodableObject(forKey: Self.lastSentDeviceRequestKey)
        // 스냅샷과 같은 저장소(`cache`)에서 읽는다. 둘이 갈리면 매 실행 재전송하거나
        // 반대로 잘못 건너뛴다.
        let storedAt: TimeInterval = cache.loadCodableObject(forKey: Self.lastSentDeviceRequestAtKey) ?? 0
        let isExpired = Date().timeIntervalSince1970 - storedAt > Self.deviceRequestTTL

        if !isExpired && updatedDevice == storedRequest {
            MarketapLogger.debug("Device info unchanged and within TTL, skipping update")
            lastSentDeviceRequest = updatedDevice
            return
        }

        cache.saveCodableObject(updatedDevice, key: Self.pendingDeviceProfileKey)
        userQueue.async { [weak self] in
            self?.checkDeviceQueue()
        }
    }

    private func updateProfile(request: UpdateProfileRequest) {
        guard policyStore.performIfAllowed(.collection, {
            cache.saveCodableObject(request, key: Self.pendingUserProfileKey)
        }) else { return }
        userQueue.async { [weak self] in
            self?.checkUserQueue()
        }
    }

    // userQueue에서 실행 (serial). 대기 중인 user profile 요청을 순차적으로 전송
    private func checkUserQueue() {
        while true {
            guard let item: UpdateProfileRequest = cache.loadCodableObject(forKey: Self.pendingUserProfileKey) else { break }
            cache.clearObject(forKey: Self.pendingUserProfileKey)

            let semaphore = DispatchSemaphore(value: 0)
            var sent = false
            let generation = policyStore.collectionGeneration

            serverTimeManager.withServerTime { [weak self] serverTime in
                guard let self = self else {
                    semaphore.signal()
                    return
                }
                let allowed = self.policyStore.performIfAllowed(.collection, generation: generation) {
                    var request = item
                    request.timestamp = serverTime

                    self.api.requestWithoutResponse(
                        baseURL: .event,
                        path: "/v1/client/profile/user?project_id=\(self.projectId)",
                        body: request
                    ) { result in
                        if case .success = result {
                            sent = true
                        }
                        semaphore.signal()
                    }
                }
                if !allowed {
                    semaphore.signal()
                }
            }

            semaphore.wait()

            if !sent {
                // 더 새로운 요청이 없을 때만 복구 (있으면 새 요청이 최신 상태)
                if (cache.loadCodableObject(forKey: Self.pendingUserProfileKey) as UpdateProfileRequest?) == nil {
                    policyStore.performIfAllowed(.collection, generation: generation) {
                        cache.saveCodableObject(item, key: Self.pendingUserProfileKey)
                    }
                }
                break
            }
        }
    }

    // userQueue에서 실행 (serial). 대기 중인 device profile 요청을 순차적으로 전송
    private func checkDeviceQueue() {
        while true {
            guard let item: UpdateDeviceRequest = cache.loadCodableObject(forKey: Self.pendingDeviceProfileKey) else { break }
            cache.clearObject(forKey: Self.pendingDeviceProfileKey)

            let semaphore = DispatchSemaphore(value: 0)
            var sent = false

            api.requestWithoutResponse(
                baseURL: .event,
                path: "/v1/client/profile/device?project_id=\(projectId)",
                body: item
            ) { [weak self] result in
                if case .success = result {
                    sent = true
                    self?.lastSentDeviceRequest = item
                    self?.cache.saveCodableObject(item, key: Self.lastSentDeviceRequestKey)
                    self?.cache.saveCodableObject(Date().timeIntervalSince1970, key: Self.lastSentDeviceRequestAtKey)
                }
                semaphore.signal()
            }

            semaphore.wait()

            if !sent {
                if (cache.loadCodableObject(forKey: Self.pendingDeviceProfileKey) as UpdateDeviceRequest?) == nil {
                    cache.saveCodableObject(item, key: Self.pendingDeviceProfileKey)
                }
                break
            }
        }
    }

    private func track(request: IngestEventRequest) {
        let generation = policyStore.collectionGeneration
        serverTimeManager.withServerTime { [weak self] serverTime in
            guard let self = self else { return }
            let send = {
                var request = request
                request.timestamp = serverTime
                self.api.requestWithoutResponse(
                    baseURL: .event,
                    path: "/v1/client/events?project_id=\(self.projectId)",
                    body: request
                ) { [weak self] result in
                    switch result {
                    case .success:
                        self?.requestDidSuccess()
                    case .failure(let error):
                        if case MarketapError.serverError = error {
                            self?.policyStore.performIfAllowed(.collection, generation: generation) { self?.saveFailedEvent(request) }
                        }
                    }
                }
            }
            if self.isPushEvent(name: request.name, properties: request.properties) {
                self.policyStore.performIfAllowed(.pushTracking, send)
            } else {
                self.policyStore.performIfAllowed(.collection, generation: generation, send)
            }
        }
    }

    private func requestDidSuccess() {
        sendFailedEventsIfNeeded()
        userQueue.async { [weak self] in
            self?.checkUserQueue()
            self?.checkDeviceQueue()
        }
    }
}

extension EventService {
    private func isPushEvent(name: String, properties: [String: AnyCodable]?) -> Bool {
        name == "mkt_push_impression" || properties?["mkt_channel_type"]?.value as? String == "PUSH"
    }

    private func permitsEvent(name: String, properties: [String: AnyCodable]?) -> Bool {
        !isPushEvent(name: name, properties: properties) || policyStore.isAllowed(.pushTracking)
    }

    private func discardCollectedData() {
        _ = failedEventsStorage.getAndClearData()
        cache.clearObject(forKey: Self.pendingUserProfileKey)
    }

    private func saveFailedEvent(_ event: IngestEventRequest) {
        let failedEvent = BulkEvent(
            id: event.id,
            userId: event.userId,
            name: event.name,
            timestamp: event.timestamp,
            properties: event.properties
        )
        failedEventsStorage.saveData(failedEvent)
    }

    func sendFailedEventsIfNeeded() {
        policyStore.performIfAllowed(.collection) {
            let generation = policyStore.collectionGeneration
            let failedEventsSnapshot = failedEventsStorage.getAndClearData().filter {
                permitsEvent(name: $0.name, properties: $0.properties)
            }
            guard !failedEventsSnapshot.isEmpty else { return }

            let bulkRequest = CreateBulkClientEventRequest(
                device: cache.device.makeRequest(),
                events: failedEventsSnapshot
            )

            api.requestWithoutResponse(
                baseURL: .event,
                path: "/v1/client/events/bulk?project_id=\(projectId)",
                body: bulkRequest
            ) { [weak self] result in
                if case .failure(let error) = result, case MarketapError.serverError = error {
                    self?.policyStore.performIfAllowed(.collection, generation: generation) {
                        self?.failedEventsStorage.restoreFailedData(failedEventsSnapshot)
                    }
                }
            }
        }
    }
}
