//
//  Marketap+Track.swift
//  MarketapSDK
//
//  Created by 이동현 on 2/12/25.
//

import Foundation
import UIKit

extension Marketap {

    /// 회원 가입, 유저 및 이벤트 속성을 설정합니다.
    /// - Parameters:
    ///   - userId: 유저의 고유 식별자 (ID)
    ///   - userProperties: 유저 속성 (선택)
    ///   - eventProperties: 기록할 이벤트 속성 (선택)
    ///   - persistUser: 가입 이후 로그인 상태 유지
    @objc public static func signup(
        userId: String,
        userProperties: [String: Any]? = nil,
        eventProperties: [String: Any]? = nil,
        persistUser: Bool = true
    ) {
        client?.signup(userId: userId, userProperties: userProperties, eventProperties: eventProperties, persistUser: persistUser)
    }

    /// 유저를 로그인 처리하고, 유저 및 이벤트 속성을 설정합니다.
    /// - Parameters:
    ///   - userId: 유저의 고유 식별자 (ID)
    ///   - userProperties: 유저 속성 (선택)
    ///   - eventProperties: 로그인과 함께 기록할 이벤트 속성 (선택)
    @objc public static func login(userId: String, userProperties: [String: Any]? = nil, eventProperties: [String: Any]? = nil) {
        client?.login(userId: userId, userProperties: userProperties, eventProperties: eventProperties)
    }

    /// 유저를 로그아웃 처리합니다.
    /// - Parameter eventProperties: 로그아웃과 함께 기록할 이벤트 속성 (선택)
    @objc public static func logout(eventProperties: [String: Any]? = nil) {
        client?.logout(eventProperties: eventProperties)
    }

    /// 커스텀 이벤트를 추적합니다.
    /// - Parameters:
    ///   - eventName: 추적할 이벤트 이름
    ///   - eventProperties: 이벤트 속성 (선택)
    @objc public static func track(eventName: String, eventProperties: [String: Any]? = nil) {
        client?.track(eventName: eventName, eventProperties: eventProperties, id: nil, timestamp: Date())
    }

    /// 구매 이벤트를 추적합니다.
    /// - Parameters:
    ///   - revenue: 구매 금액
    ///   - eventProperties: 구매 관련 속성 (선택)
    @objc public static func trackPurchase(revenue: Double, eventProperties: [String: Any]? = nil) {
        client?.trackPurchase(revenue: revenue, eventProperties: eventProperties)
    }

    /// 특정 매출 이벤트를 추적합니다.
    /// - Parameters:
    ///   - eventName: 매출과 관련된 이벤트 이름 (예: "구독 시작", "아이템 구매")
    ///   - revenue: 매출 금액
    ///   - eventProperties: 이벤트 속성 (선택)
    @objc public static func trackRevenue(eventName: String, revenue: Double, eventProperties: [String: Any]? = nil) {
        client?.trackRevenue(eventName: eventName, revenue: revenue, eventProperties: eventProperties)
    }

    /// 페이지 방문 이벤트를 추적합니다.
    /// - Parameter eventProperties: 페이지 방문과 관련된 추가 속성 (선택)
    @objc public static func trackPageView(eventProperties: [String: Any]? = nil) {
        client?.trackPageView(eventProperties: eventProperties)
    }

    /// 광고·메시지 링크의 UTM을 세션 UTM(`mkt_session_utm_*`)으로 넘깁니다. 링크를 받는 곳에서 호출합니다.
    /// 이벤트를 보내지 않고, 다음 이벤트부터 같은 세션의 이벤트에 붙습니다. 30분 안에 이벤트가 없으면 버립니다.
    /// SDK 초기화 전에 호출해도 됩니다.
    /// - Parameter url: `utm_source`, `utm_medium`, `utm_campaign`, `utm_term`, `utm_content` 쿼리 파라미터가 있는 링크
    @available(*, deprecated, renamed: "processDeepLink(_:)", message: "링크를 받는 곳에서는 processDeepLink 를 쓴다. UTM 처리는 같고 메시지 클릭 ID 도 함께 기록한다.")
    @objc public static func setUtm(fromUrl url: String) {
        setUtmValues(SessionUtmStore.utm(fromUrl: url))
    }

    /// 링크로 앱이 열렸을 때 받은 링크를 넘긴다. 링크를 받는 곳에서 화면 이동보다 먼저 호출한다.
    /// 링크의 UTM 은 `setUtm(fromUrl:)` 과 같이 처리하고, 메시지 클릭 ID(`mkt_clid`)도 세션 UTM 과 같은 규칙으로 같은 세션의 이벤트에 붙인다.
    /// 링크에 광고 클릭 파라미터(fbclid, gclid 등)가 있으면 매체와 캠페인 ID 를 `mkt_session_ad_click`·`mkt_session_ad_campaign_id` 로 같은 세션의 이벤트에 붙인다.
    /// 이벤트를 보내거나 화면을 이동하지 않는다. SDK 초기화 전에 호출해도 된다.
    /// - Parameter url: 앱이 받은 링크. https 주소와 앱 스킴 주소 모두 된다.
    @objc public static func processDeepLink(_ url: String) {
        setUtmValues(SessionUtmStore.utm(fromUrl: url))
        setAdClickValues(SessionAdClickStore.adClick(fromUrl: url))
        guard let clickId = ClickIdStore.clickId(fromUrl: url) else { return }
        let receivedAt = Date()
        utmLock.lock()
        let core = _client as? MarketapCore
        if core == nil { clickIdBeforeInit = (clickId, receivedAt) }
        utmLock.unlock()
        core?.setClickId(clickId, receivedAt: receivedAt)
    }

    /// UTM 값을 세션 UTM(`mkt_session_utm_*`)으로 넘깁니다. `setAttribution` 에 UTM 만 넘기는 것과 같습니다.
    @objc public static func setUtm(source: String?, medium: String? = nil, campaign: String? = nil, term: String? = nil, content: String? = nil) {
        setAttribution(utmSource: source, utmMedium: medium, utmCampaign: campaign, utmTerm: term, utmContent: content)
    }

    /// 링크 없이 받은 유입 정보를 넘깁니다. MMP(AppsFlyer 등) 콜백처럼 값만 받을 때 씁니다.
    /// 광고 클릭은 `processDeepLink(_:)` 의 광고 클릭 처리와, UTM 은 세션 UTM 처리와 같게 다룹니다.
    /// 넘긴 쪽만 반영합니다. 빈 값과 nil 은 없는 것으로 봅니다. SDK 초기화 전에 호출해도 됩니다.
    /// - Parameters:
    ///   - media: 광고 클릭 매체. `meta`, `google`, `naver_sa`, `tiktok`, `criteo`, `kakao` 중 하나이고 그 외 값은 무시합니다.
    ///   - campaignId: 그 매체의 캠페인 ID(네이버는 광고그룹 ID). 형식이 맞지 않으면 매체만 기록합니다.
    @objc public static func setAttribution(
        media: String? = nil,
        campaignId: String? = nil,
        utmSource: String? = nil,
        utmMedium: String? = nil,
        utmCampaign: String? = nil,
        utmTerm: String? = nil,
        utmContent: String? = nil
    ) {
        var utm: [String: String] = [:]
        for (key, value) in zip(SessionUtmStore.utmKeys, [utmSource, utmMedium, utmCampaign, utmTerm, utmContent]) {
            if let value = value, !value.isEmpty { utm[key] = value }
        }
        setUtmValues(utm)
        setAdClickValues(SessionAdClickStore.adClick(media: media, campaignId: campaignId))
    }

    private static let utmLock = NSLock()
    private static var utmBeforeInit: [String: String]?
    private static var clickIdBeforeInit: (String, Date)?
    private static var adClickBeforeInit: [String: String]?

    private static func setAdClickValues(_ click: [String: String]) {
        guard !click.isEmpty else { return }
        utmLock.lock()
        let core = _client as? MarketapCore
        if core == nil { adClickBeforeInit = click }
        utmLock.unlock()
        core?.setAdClick(click)
    }

    static func takeAdClickBeforeInit() -> [String: String]? {
        utmLock.lock(); defer { utmLock.unlock() }
        let click = adClickBeforeInit
        adClickBeforeInit = nil
        return click
    }

    private static func setUtmValues(_ utm: [String: String]) {
        guard !utm.isEmpty else { return }
        if let core = _client as? MarketapCore {
            core.setUtm(utm)
        } else {
            utmLock.lock(); utmBeforeInit = utm; utmLock.unlock()
        }
    }

    static func takeUtmBeforeInit() -> [String: String]? {
        utmLock.lock(); defer { utmLock.unlock() }
        let utm = utmBeforeInit
        utmBeforeInit = nil
        return utm
    }

    static func takeClickIdBeforeInit() -> (String, Date)? {
        utmLock.lock(); defer { utmLock.unlock() }
        let clickId = clickIdBeforeInit
        clickIdBeforeInit = nil
        return clickId
    }

    /// 앱 화면이 바뀔 때마다 호출합니다. 탭 전환, 전체 화면·모달을 닫고 돌아올 때도 포함합니다.
    /// 서버로 이벤트를 보내지 않으며, "이 페이지에서만" 플로팅과 팝업을 닫는 데 씁니다.
    @objc public static func screenChanged() {
        client?.screenChanged()
    }

    /// 유저의 프로필을 업데이트합니다.
    /// - Parameters:
    ///   - userId: 유저의 고유 식별자 (ID)
    ///   - userProperties: 유저 속성
    @objc public static func identify(userId: String, userProperties: [String: Any]? = nil) {
        client?.identify(userId: userId, userProperties: userProperties)
    }

    /// 유저 프로필을 초기화하여 로그아웃 상태로 만들거나 익명 유저로 전환합니다.
    @objc public static func resetIdentity() {
        client?.resetIdentity()
    }
}
