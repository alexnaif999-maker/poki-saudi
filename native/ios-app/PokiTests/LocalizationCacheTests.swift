import Foundation
import XCTest
@testable import Poki

final class LocalizationCacheTests: XCTestCase {
    func testSaudiArabicExclusiveResolutionAndRegionPreservation() {
        let notifications = NotificationCenter()
        var current = Locale(identifier: "ar_SA")
        let cache = LocalizationCache(
            supported: ["ar"],
            notifications: notifications,
            preferred: { ["ar-SA", "ar"] },
            currentLocale: { current }
        )
        XCTAssertEqual(cache.value(for: "ar").language, "ar")
        XCTAssertEqual(cache.value(for: "ar").locale.language.languageCode, "ar")
        XCTAssertEqual(cache.value(for: "ar").locale.region?.identifier, "SA")

        current = Locale(identifier: "en_GB")
        notifications.post(name: NSLocale.currentLocaleDidChangeNotification, object: nil)
        XCTAssertEqual(cache.value(for: "ar").language, "ar")
        XCTAssertEqual(cache.value(for: "ar").locale.region?.identifier, "GB")
    }
}
