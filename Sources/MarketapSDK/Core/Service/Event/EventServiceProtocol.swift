//
//  EventServiceProtocol.swift
//  MarketapSDK
//
//  Created by 이동현 on 2/17/25.
//

import Foundation

protocol EventServiceProtocol {
    var delegate: EventServiceDelegate? { get set }

    func setPushToken(token: String)
    func setDeviceOptIn(optIn: Bool?)
    func identify(userId: String, userProperties: [String: Any]?)
    func setUserProperties(userProperties: [String: Any], userId: String?)
    func flushUser()
    func trackEvent(eventName: String, eventProperties: [String: Any]?, userId: String?, id: String?, timestamp: Date?, origin: InAppWebOrigin?)
    func updateDevice(pushToken: String?, optIn: Bool?, removeUserId: Bool, clearOptIn: Bool)
    func setPendingUtm(_ utm: [String: String])
    func setPendingClickId(_ clickId: String, receivedAt: Date)
    func setPendingAdClick(_ click: [String: String])
}

extension EventServiceProtocol {
    func setPendingUtm(_ utm: [String: String]) {}
    func setPendingClickId(_ clickId: String, receivedAt: Date) {}
    func setPendingAdClick(_ click: [String: String]) {}

    func trackEvent(eventName: String, eventProperties: [String: Any]?, userId: String? = nil) {
        trackEvent(eventName: eventName, eventProperties: eventProperties, userId: userId, id: nil, timestamp: nil, origin: nil)
    }

    func trackEvent(eventName: String, eventProperties: [String: Any]?, id: String?, timestamp: Date?) {
        trackEvent(eventName: eventName, eventProperties: eventProperties, userId: nil, id: id, timestamp: timestamp, origin: nil)
    }

    func trackEvent(eventName: String, eventProperties: [String: Any]?, origin: InAppWebOrigin?) {
        trackEvent(eventName: eventName, eventProperties: eventProperties, userId: nil, id: nil, timestamp: nil, origin: origin)
    }
}
