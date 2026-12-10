//
//  Marketap.swift
//  MarketapSDK
//
//  Created by 이동현 on 2/11/25.
//

import Foundation

/// Marketap SDK - SDK 사용을 위한 정적 메서드를 제공합니다.
@objcMembers
public class Marketap: NSObject {

    private override init() {}
    private static var _currentConfig: MarketapConfig?
    static var currentProjectId: String? { _currentConfig?.projectId }
    static var _client: MarketapClientProtocol? {
        didSet {
            if let _client = _client {
                MarketapLogger.verbose("didSet client: \(ObjectIdentifier(_client).hashValue)")
            } else {
                MarketapLogger.verbose("didSet client: null")
            }
        }
    }
    static let customHandlerStore = MarketapCustomHandlerStore()
    static let coldStartNotificationHandler = ColdStartNotificationHandler()

    /// Marketap SDK의 클라이언트 인스턴스를 제공합니다.
    ///
    /// - 사용자가 `initialize(projectId:)`를 호출하여 SDK를 초기화해야 합니다.
    /// - 초기화되지 않은 상태에서 접근하면 `nil`을 반환하며, 경고 로그가 출력됩니다.
    ///
    /// - Note: 테스트 환경에서 `client`를 교체하여 Mock을 주입할 수 있습니다.
    public static var client: MarketapClientProtocol? {
        get {
            guard let _client = _client else {
                MarketapLogger.warn("Marketap SDK is not initialized. Make sure to call Marketap.initialize(projectId:) before using the SDK.")
                return nil
            }
            return _client
        }
        set {
            if let newValue = newValue {
                MarketapLogger.verbose("set client: \(ObjectIdentifier(newValue).hashValue)")
            } else {
                MarketapLogger.verbose("set client: null")
            }
            _client = newValue
        }
    }

    /// SDK를 설정값과 함께 초기화합니다.
    ///
    /// - Parameter projectId: Marketap 콘솔에서 제공하는 프로젝트 ID.
    ///
    /// - Important: `initialize`를 호출하기 전에는 `client`를 사용할 수 없습니다.
    @objc public static func initialize(projectId: String) {
        initialize(projectId: projectId, clientKey: nil)
    }

    @objc public static func initialize(projectId: String, clientKey: String?) {
        initialize(config: SdkMetadataProvider.createNativeConfig(projectId: projectId, clientKey: clientKey))
    }

    static func initialize(config: MarketapConfig) {
        ClientKeyStore.save(config.clientKey, projectId: config.projectId)
        if _client != nil && _currentConfig?.projectId == config.projectId && _currentConfig?.clientKey == config.clientKey {
            MarketapLogger.info("Marketap SDK is already initialized with projectId: \(config.projectId). Skipping re-initialization.")
            return
        }
        let api = MarketapAPI(clientKey: config.clientKey, config: config)
        let cache = MarketapCache(config: config)
        let policyStore = RemotePolicyStore(projectId: config.projectId, sdkType: config.sdkType)
        let serverTimeManager = ServerTimeManager(api: api, projectId: config.projectId, policyStore: policyStore)
        let eventService = EventService(api: api, cache: cache, serverTimeManager: serverTimeManager, policyStore: policyStore)
        if let utm = takeUtmBeforeInit() {
            eventService.setPendingUtm(utm)
        }
        if let pending = takeClickIdBeforeInit() {
            eventService.setPendingClickId(pending.0, receivedAt: pending.1)
        }
        if let click = takeAdClickBeforeInit() {
            eventService.setPendingAdClick(click)
        }
        let coreQueue = DispatchQueue(label: "com.marketap.core")
        let inAppMessageService = InAppMessageService(
            customHandlerStore: self.customHandlerStore, api: api, cache: cache, policyStore: policyStore, workQueue: coreQueue
        )
        let core = MarketapCore(
            customHandlerStore: self.customHandlerStore,
            eventService: eventService,
            inAppMessageService: inAppMessageService,
            queue: coreQueue
        )
        eventService.delegate = core
        inAppMessageService.delegate = core
        (_client as? MarketapCore)?.inAppMessageService.shutdown()
        client = core
        if let pending = takeClickIdBeforeInit() {
            core.setClickId(pending.0, receivedAt: pending.1)
        }
        if let click = takeAdClickBeforeInit() {
            core.setAdClick(click)
        }
        _currentConfig = config
        SdkIntegrationState.isClickHandlerCustomized = customHandlerStore.customized
        MarketapLogger.info("Marketap SDK initialized successfully with projectId: \(config.projectId)")

        coldStartNotificationHandler.didInitializeClient(client: core)
    }

    public static func setClickHandler(_ handler: @escaping (MarketapClickEvent) -> Void) {
        MarketapLogger.info("setClickHandler")
        customHandlerStore.setClickHandler(handler)
        SdkIntegrationState.isClickHandlerSet = true
    }

    public static func setLogLevel(_ level: MarketapLogLevel) {
        MarketapLogger.info("setLogLevel: \(level)")
        MarketapLogger.level = level
    }
}

extension Marketap {
    @objc public static func setClickHandlerObjC(_ handler: @escaping (MarketapClickEventObjC) -> Void) {
        setClickHandler { swiftEvent in
            handler(MarketapClickEventObjC(from: swiftEvent))
        }
    }

    @objc public static func setLogLevelRaw(_ rawLevel: Int) {
        guard let level = MarketapLogLevel(rawValue: rawLevel) else { return }
        Marketap.setLogLevel(level)
    }
}
