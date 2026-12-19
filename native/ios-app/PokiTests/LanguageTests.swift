import SwiftUI
import UIKit
import XCTest
@testable import Poki

@MainActor
final class LanguageTests: XCTestCase {
    func testSaudiArabicIsEnforcedExclusively() {
        XCTAssertEqual(AppLocalization.languages, ["ar"])
        XCTAssertEqual(AppLocalization.resolve("system", supported: ["ar"], preferred: ["en-US"]), "ar")
        AppLocalization.shared.preference = "en"
        XCTAssertEqual(AppLocalization.shared.preference, "ar")
        XCTAssertEqual(AppLocalization.language, "ar")
        XCTAssertEqual(AppLanguage.current, .arabic)
        XCTAssertTrue(Typeface.usesAllo)
        XCTAssertTrue(Typeface.prefersArabicFont)
    }

    func testKnownAppNamesDisplayInArabic() {
        XCTAssertEqual(AppName.display("com.apple.mobilenotes"), "الملاحظات")
        XCTAssertEqual(AppName.display("net.whatsapp.WhatsApp"), "واتساب")
        XCTAssertEqual(AppName.display("My Reader"), "My Reader")
        XCTAssertNil(AppName.display("org.example.unlisted"))
    }
}
