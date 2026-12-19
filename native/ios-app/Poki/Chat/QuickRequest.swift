import Foundation
import PokiCore

enum QuickRequest: Equatable {
    case version
    case open(String)

    private static let openPrefixes: [String] = [
        "ابغاك تفتح ", "أبغاك تفتح ", "ابيك تفتح ", "أبيك تفتح ",
        "ابغى تفتح ", "أبغى تفتح ", "سوي فتح ", "افتح لي ", "إفتح لي ",
        "شغل لي ", "شغّل لي ", "فك لي ", "ادخل على ", "إدخل على ",
        "روح لـ ", "روح ل ", "روح الى ", "روح إلى ",
        "افتح ", "إفتح ", "شغل ", "شغّل ", "فك ", "ادخل ", "إدخل ",
        "open ", "launch ", "打开", "打開",
    ]

    private static let appFillers: [String] = [
        "تطبيق ", "برنامج ", "صفحة ", "app ",
    ]

    private static let arabicVersionQuestions: Set<String> = [
        "كم اصدار النظام", "كم إصدار النظام", "وش اصدار النظام", "وش إصدار النظام",
        "وش اصدار جوالي", "وش إصدار جوالي", "كم اصدار جوالي", "كم إصدار جوالي",
        "وش اصدار الايفون", "وش إصدار الآيفون", "وش اصدار الآيفون", "كم اصدار الايفون",
        "اصدار النظام", "إصدار النظام", "اصدار ios", "إصدار ios", "وش تحديث جوالي",
        "وش تحديث الايفون", "تحديث جوالي كم",
    ]

    static func match(_ request: String) -> Self? {
        let normalized = normalizeArabic(request)
        if let prefix = openPrefixes.first(where: { normalized.hasPrefix(normalizeArabic($0)) }) {
            let normPrefix = normalizeArabic(prefix)
            var target = String(normalized.dropFirst(normPrefix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
            target = target.trimmingCharacters(in: CharacterSet(charactersIn: ".،,?؟!"))
            for filler in appFillers {
                let nf = normalizeArabic(filler)
                if target.hasPrefix(nf) {
                    target = String(target.dropFirst(nf.count)).trimmingCharacters(in: .whitespaces)
                }
            }
            for suffix in [" بسرعة", " الحين", " الان", " الآن", " لاهنت", " لو سمحت"] {
                let ns = normalizeArabic(suffix)
                if target.hasSuffix(ns) {
                    target = String(target.dropLast(ns.count)).trimmingCharacters(in: .whitespaces)
                }
            }
            guard !target.isEmpty else { return nil }
            let matches = KnownApps.all.filter { app in
                app.names.contains { normalizeArabic($0) == target }
            }
            if matches.count == 1, let app = matches.first, app.ids.count == 1 {
                return .open(app.id)
            }
        }
        let question = normalized.trimmingCharacters(in: CharacterSet(charactersIn: "?？.。!！،,"))
        if arabicVersionQuestions.contains(where: { normalizeArabic($0) == question }) {
            return .version
        }
        if ["我的ios版本是多少", "我的 ios 版本是多少", "查看系统版本", "查看系統版本"].contains(question) {
            return .version
        }
        guard let prefix = ["what is ", "what's ", "what’s ", "find ", "show me ", "check "].first(where: question.hasPrefix) else { return nil }
        let subject = String(question.dropFirst(prefix.count))
        return ["my ios version", "the ios version", "the ios version on this phone", "the ios version on this iphone"].contains(subject) ? .version : nil
    }

    private static func normalizeArabic(_ value: String) -> String {
        var s = value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let diacritics = CharacterSet(charactersIn: "\u{064B}\u{064C}\u{064D}\u{064E}\u{064F}\u{0650}\u{0651}\u{0652}\u{0640}")
        s = s.unicodeScalars.filter { !diacritics.contains($0) }.map(String.init).joined()
        s = s.replacingOccurrences(of: "أ", with: "ا")
             .replacingOccurrences(of: "إ", with: "ا")
             .replacingOccurrences(of: "آ", with: "ا")
             .replacingOccurrences(of: "ة", with: "ه")
             .replacingOccurrences(of: "ى", with: "ي")
        return s
    }

    static func verified(_ bundle: String, after answer: PokiCore.ToolAnswer) -> Bool {
        !answer.isError && !answer.waitingForOwner && !answer.automationAuthorizationDeclined &&
            !answer.manualUnlockRequired && answer.readApp == bundle
    }
}
