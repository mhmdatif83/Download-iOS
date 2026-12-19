import SwiftUI
import UIKit

// MARK: - language

/// Arabic and English written side by side where the words are used, as on the desktop.
func t(_ ar: String, _ en: String) -> String {
    (UserDefaults.standard.string(forKey: "lang") ?? "ar") == "en" ? en : ar
}

var isArabic: Bool { (UserDefaults.standard.string(forKey: "lang") ?? "ar") != "en" }

// MARK: - colours (the desktop palette)

extension UIColor {
    convenience init(hex: UInt32) {
        self.init(red: CGFloat((hex >> 16) & 0xff) / 255, green: CGFloat((hex >> 8) & 0xff) / 255,
                  blue: CGFloat(hex & 0xff) / 255, alpha: 1)
    }
}

extension Color {
    static func dynamic(_ light: UInt32, _ dark: UInt32) -> Color {
        Color(UIColor { $0.userInterfaceStyle == .dark ? UIColor(hex: dark) : UIColor(hex: light) })
    }

    static let nzBackground = dynamic(0xf4f7fa, 0x0a0e13)
    static let nzPanel = dynamic(0xffffff, 0x121a23)
    static let nzPanel2 = dynamic(0xf2f6f9, 0x16202b)
    static let nzLine = dynamic(0xd7e0e8, 0x1e2a37)
    static let nzText = dynamic(0x0b1220, 0xe7eef6)
    static let nzMuted = dynamic(0x5a6b7d, 0x8695a8)
    static let nzAccent = dynamic(0x0f9d74, 0x2dd4bf)
    static let nzAmber = dynamic(0x92400e, 0xfcd34d)
    static let nzBlue = dynamic(0x1d4ed8, 0x93c5fd)
    static let nzGreen = dynamic(0x047857, 0x6ee7b7)
    static let nzRed = dynamic(0xb91c1c, 0xfca5a5)
    static let nzGrey = dynamic(0x475569, 0xcbd5e1)
}

extension Font {
    /// Cairo for the Arabic window, the system face for English.
    static func nz(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        isArabic ? .custom("Cairo", size: size).weight(weight) : .system(size: size, weight: weight)
    }
}

// MARK: - status pill

struct StatusPill: View {
    let status: JobStatus

    private var info: (String, Color, String) {
        switch status {
        case .queued: return (t("في الانتظار", "Waiting"), .nzAmber, "clock")
        case .downloading: return (t("بيتحمّل", "Downloading"), .nzBlue, "arrow.down")
        case .processing: return (t("بيجهّز", "Finishing"), .nzBlue, "gearshape")
        case .paused: return (t("متوقف مؤقتًا", "Paused"), .nzGrey, "pause.fill")
        case .completed: return (t("خلص", "Finished"), .nzGreen, "checkmark")
        case .failed: return (t("فشل", "Failed"), .nzRed, "exclamationmark.triangle.fill")
        }
    }

    var body: some View {
        let (label, color, symbol) = info
        HStack(spacing: 4) {
            Image(systemName: symbol).font(.system(size: 10, weight: .bold))
            Text(label).font(.nz(12, .semibold))
        }
        .foregroundStyle(color)
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(color.opacity(0.13), in: Capsule())
        .overlay(Capsule().stroke(color.opacity(0.45), lineWidth: 1))
        .fixedSize()
    }
}

struct PanelBackground: ViewModifier {
    func body(content: Content) -> some View {
        content
            .background(Color.nzPanel, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(Color.nzLine, lineWidth: 1))
    }
}

extension View {
    func panel() -> some View { modifier(PanelBackground()) }
}

// MARK: - formatting

enum Format {
    static func bytes(_ value: Int64?) -> String {
        guard let value, value > 0 else { return "—" }
        return ByteCountFormatter.string(fromByteCount: value, countStyle: .file)
    }

    static func speed(_ value: Double?) -> String {
        guard let value, value > 1 else { return "" }
        return bytes(Int64(value)) + "/s"
    }

    static func eta(_ seconds: Double?) -> String {
        guard let seconds, seconds.isFinite, seconds > 0 else { return "" }
        let s = Int(seconds)
        let h = s / 3600, m = (s % 3600) / 60, sec = s % 60
        if h > 0 { return t("فاضل \(h)س \(m)د", "\(h)h \(m)m left") }
        if m > 0 { return t("فاضل \(m)د \(sec)ث", "\(m)m \(sec)s left") }
        return t("فاضل \(sec)ث", "\(sec)s left")
    }

    static func duration(_ seconds: Double?) -> String {
        guard let seconds, seconds > 0 else { return "" }
        let s = Int(seconds.rounded())
        return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, (s % 3600) / 60, s % 60)
                         : String(format: "%d:%02d", s / 60, s % 60)
    }
}

// MARK: - errors in words

enum ErrorText {
    static func describe(code: String?, raw: String?) -> String {
        switch code {
        case "login":
            return t("الموقع ده محتاج تسجيل دخول. ادخل على حسابك من الإعدادات ← الحسابات وجرّب تاني.",
                     "This needs you to be signed in. Sign in under Settings → Accounts, then try again.")
        case "unsupported":
            return t("اللينك ده مش مدعوم.", "This link is not supported.")
        case "unavailable":
            return t("الفيديو مش متاح: يمكن اتمسح أو بقى خاص.", "The video is not available: it may be deleted or private.")
        case "geo":
            return t("الفيديو ده مش متاح في بلدك.", "This video is not available in your country.")
        case "network":
            return t("مشكلة في الاتصال بالإنترنت. جرّب تاني.", "There was a connection problem. Try again.")
        case "noformat":
            return t("الفيديو ده مفيهوش صيغة الآيفون يقدر يحفظها.", "This video has no format the iPhone can save.")
        case "join":
            return t("ماقدرناش نجمّع الصورة والصوت في ملف واحد.", "The picture and sound could not be joined into one file.")
        case "python":
            return t("محرّك التحميل ماشتغلش: ", "The download engine did not start: ") + (raw ?? "")
        default:
            return raw ?? t("حصلت مشكلة.", "Something went wrong.")
        }
    }
}

// MARK: - search

/// The desktop app's Arabic folding: "محاضره" finds "محاضرة", "احمد" finds "أحمد".
func foldForSearch(_ text: String) -> String {
    var out = ""
    for scalar in text.precomposedStringWithCompatibilityMapping.unicodeScalars {
        let v = scalar.value
        switch v {
        case 0x064B...0x065F, 0x0670, 0x06D6...0x06ED, 0x0640: continue
        case 0x0622, 0x0623, 0x0625, 0x0671: out.append("\u{0627}")
        case 0x0649, 0x0626: out.append("\u{064A}")
        case 0x0629: out.append("\u{0647}")
        case 0x0624: out.append("\u{0648}")
        case 0x0660...0x0669: out.append(String(v - 0x0660))
        case 0x06F0...0x06F9: out.append(String(v - 0x06F0))
        default: out.unicodeScalars.append(scalar)
        }
    }
    return out.lowercased()
}

func matches(_ job: Job, _ query: String) -> Bool {
    let haystack = foldForSearch("\(job.title)\n\(job.host)\n\(job.url)")
    return foldForSearch(query).split(whereSeparator: \.isWhitespace).allSatisfy { haystack.contains($0) }
}

/// The link inside a pasted message: people paste "شوف ده https://youtu.be/x".
func extractLink(_ text: String) -> String? {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    if let regex = try? NSRegularExpression(pattern: "https?://[^\\s<>\"'`،؛]+", options: .caseInsensitive),
       let match = regex.firstMatch(in: trimmed, range: NSRange(trimmed.startIndex..., in: trimmed)),
       let range = Range(match.range, in: trimmed) {
        return String(trimmed[range]).trimmingCharacters(in: CharacterSet(charactersIn: ").,;:!?»”’"))
    }
    if !trimmed.contains(" "), trimmed.contains("."), !trimmed.isEmpty {
        return "https://" + trimmed
    }
    return nil
}
