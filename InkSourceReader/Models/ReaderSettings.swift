import SwiftUI
import UIKit

enum AppAppearanceMode: String, Codable, CaseIterable, Identifiable {
    case system = "跟随系统"
    case light = "浅色模式"
    case dark = "深色模式"

    var id: String { rawValue }

    var colorScheme: ColorScheme? {
        switch self {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }
}

enum ReaderTheme: String, Codable, CaseIterable, Identifiable {
    case parchment = "羊皮纸"
    case eyeCare = "护眼绿"
    case pureWhite = "极简白"
    case softGray = "柔光灰"
    case darkNight = "暗夜黑"
    case pureBlack = "纯黑护眼"

    var id: String { rawValue }

    var backgroundUIColor: UIColor {
        switch self {
        case .parchment: return UIColor(red: 0.96, green: 0.93, blue: 0.85, alpha: 1)
        case .eyeCare:   return UIColor(red: 0.80, green: 0.90, blue: 0.81, alpha: 1)
        case .pureWhite: return UIColor(red: 0.99, green: 0.99, blue: 0.99, alpha: 1)
        case .softGray:  return UIColor(red: 0.91, green: 0.91, blue: 0.92, alpha: 1)
        case .darkNight: return UIColor(red: 0.09, green: 0.09, blue: 0.11, alpha: 1)
        case .pureBlack: return UIColor.black
        }
    }

    var textUIColor: UIColor {
        switch self {
        case .parchment: return UIColor(red: 0.23, green: 0.19, blue: 0.14, alpha: 1)
        case .eyeCare:   return UIColor(red: 0.15, green: 0.24, blue: 0.17, alpha: 1)
        case .pureWhite: return UIColor(red: 0.13, green: 0.13, blue: 0.15, alpha: 1)
        case .softGray:  return UIColor(red: 0.18, green: 0.18, blue: 0.20, alpha: 1)
        case .darkNight: return UIColor(red: 0.72, green: 0.74, blue: 0.78, alpha: 1)
        case .pureBlack: return UIColor(white: 0.62, alpha: 1)
        }
    }

    var secondaryTextUIColor: UIColor {
        textUIColor.withAlphaComponent(0.55)
    }

    var backgroundColor: Color { Color(uiColor: backgroundUIColor) }
    var textColor: Color { Color(uiColor: textUIColor) }
    var isDark: Bool { self == .darkNight || self == .pureBlack }
}

enum PageTurnMode: String, Codable, CaseIterable, Identifiable {
    case curl = "仿真"
    case slide = "平移"
    case scroll = "滚动"

    var id: String { rawValue }

    init(from decoder: Decoder) throws {
        let raw = (try? decoder.singleValueContainer().decode(String.self)) ?? ""
        switch raw {
        case "仿真翻页", "仿真": self = .curl
        case "左右平移", "平移", "无动画", "极速翻页": self = .slide
        case "上下滚动", "滚动": self = .scroll
        default: self = .curl
        }
    }
}

enum ReaderFontStyle: String, Codable, CaseIterable, Identifiable {
    case serif = "华文宋体"
    case pingFang = "苹方"
    case system = "系统黑体"
    case kaiti = "华文楷体"
    case fangSong = "华文仿宋"
    case rounded = "圆体"

    var id: String { rawValue }

    func uiFont(size: CGFloat, weight: UIFont.Weight = .regular) -> UIFont {
        switch self {
        case .system:
            return UIFont.systemFont(ofSize: size, weight: weight)
        case .pingFang:
            let name = weight == .semibold || weight == .bold ? "PingFangSC-Semibold" : "PingFangSC-Regular"
            return UIFont(name: name, size: size) ?? UIFont.systemFont(ofSize: size, weight: weight)
        case .serif:
            let name = weight == .semibold || weight == .bold ? "STSongti-SC-Bold" : "STSongti-SC-Regular"
            if let font = UIFont(name: name, size: size) ?? UIFont(name: "Songti SC", size: size) {
                return font
            }
            let descriptor = UIFont.systemFont(ofSize: size, weight: weight).fontDescriptor.withDesign(.serif)
            return descriptor.map { UIFont(descriptor: $0, size: size) } ?? UIFont.systemFont(ofSize: size, weight: weight)
        case .kaiti:
            if let font = UIFont(name: "STKaitiSC-Regular", size: size) ?? UIFont(name: "Kaiti SC", size: size) {
                return font
            }
            return UIFont.systemFont(ofSize: size, weight: weight)
        case .fangSong:
            if let font = UIFont(name: "STFangsong", size: size) {
                return font
            }
            return UIFont.systemFont(ofSize: size, weight: weight)
        case .rounded:
            let descriptor = UIFont.systemFont(ofSize: size, weight: weight).fontDescriptor.withDesign(.rounded)
            return descriptor.map { UIFont(descriptor: $0, size: size) } ?? UIFont.systemFont(ofSize: size, weight: weight)
        }
    }
}

enum TextUnderlineStyle: String, Codable, CaseIterable, Identifiable {
    case none = "无"
    case solid = "实线"
    case dashed = "虚线"
    case dotted = "点线"
    case double = "双线"

    var id: String { rawValue }
}

enum ReaderTypographyPreset: String, CaseIterable, Identifiable {
    case weRead = "微信读书"
    case fanqie = "番茄小说"
    case classic = "经典纸书"

    var id: String { rawValue }

    var subtitle: String {
        switch self {
        case .weRead: return "宽留白 · 1.6x行距 · 典雅版心"
        case .fanqie: return "大行距 · 1.8x呼吸感 · 网文舒适"
        case .classic: return "19pt · 饱满版心 · 沉浸精读"
        }
    }

    func apply(to settings: inout ReaderSettings) {
        switch self {
        case .weRead:
            settings.fontSize = 18
            settings.lineSpacing = 10
            settings.paragraphSpacing = 12
            settings.letterSpacing = 0.4
            settings.leftMargin = 24
            settings.rightMargin = 24
            settings.topMargin = 10
            settings.bottomMargin = 8
            settings.paragraphIndent = true
        case .fanqie:
            settings.fontSize = 17
            settings.lineSpacing = 13
            settings.paragraphSpacing = 15
            settings.letterSpacing = 0.2
            settings.leftMargin = 18
            settings.rightMargin = 18
            settings.topMargin = 8
            settings.bottomMargin = 6
            settings.paragraphIndent = true
        case .classic:
            settings.fontSize = 19
            settings.lineSpacing = 9
            settings.paragraphSpacing = 12
            settings.letterSpacing = 0.0
            settings.leftMargin = 20
            settings.rightMargin = 20
            settings.topMargin = 8
            settings.bottomMargin = 6
            settings.paragraphIndent = true
        }
    }

    func matches(_ settings: ReaderSettings) -> Bool {
        var copy = settings
        apply(to: &copy)
        return copy.fontSize == settings.fontSize
            && copy.lineSpacing == settings.lineSpacing
            && copy.paragraphSpacing == settings.paragraphSpacing
            && abs(copy.letterSpacing - settings.letterSpacing) < 0.05
            && copy.leftMargin == settings.leftMargin
            && copy.rightMargin == settings.rightMargin
            && copy.topMargin == settings.topMargin
            && copy.bottomMargin == settings.bottomMargin
            && copy.paragraphIndent == settings.paragraphIndent
    }
}

struct ReaderSettings: Codable, Equatable {
    var appAppearance: AppAppearanceMode = .system
    var theme: ReaderTheme = .parchment
    var fontSize: Double = 19
    var lineSpacing: Double = 9
    var paragraphSpacing: Double = 12
    var letterSpacing: Double = 0.2
    var topMargin: Double = 8
    var bottomMargin: Double = 6
    var leftMargin: Double = 20
    var rightMargin: Double = 20
    var underlineStyle: TextUnderlineStyle = .none
    var underlineOffset: Double = 2.0
    var pageTurnMode: PageTurnMode = .curl
    var fontStyle: ReaderFontStyle = .serif
    /// If non-nil, overrides `fontStyle` with a user-imported custom font PostScript name.
    var customFontPostScriptName: String? = nil
    var keepScreenAwake: Bool = false
    var paragraphIndent: Bool = true
    var showHeaderChapter: Bool = true
    var showFooterTime: Bool = true
    var showFooterBattery: Bool = true
    var showFooterPage: Bool = true

    enum CodingKeys: String, CodingKey {
        case appAppearance, theme, fontSize, lineSpacing, paragraphSpacing, letterSpacing
        case topMargin, bottomMargin, leftMargin, rightMargin
        case horizontalMargin, verticalMargin
        case underlineStyle, underlineOffset
        case pageTurnMode, fontStyle, customFontPostScriptName
        case keepScreenAwake, paragraphIndent
        case showHeaderChapter, showFooterTime, showFooterBattery, showFooterPage
    }

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        appAppearance = (try? c.decodeIfPresent(AppAppearanceMode.self, forKey: .appAppearance)) ?? .system
        theme = (try? c.decodeIfPresent(ReaderTheme.self, forKey: .theme)) ?? .parchment
        fontSize = (try? c.decodeIfPresent(Double.self, forKey: .fontSize)) ?? 19
        lineSpacing = (try? c.decodeIfPresent(Double.self, forKey: .lineSpacing)) ?? 9
        paragraphSpacing = (try? c.decodeIfPresent(Double.self, forKey: .paragraphSpacing)) ?? 12
        letterSpacing = (try? c.decodeIfPresent(Double.self, forKey: .letterSpacing)) ?? 0.2

        let legacyH = (try? c.decodeIfPresent(Double.self, forKey: .horizontalMargin)) ?? 20
        let legacyV = (try? c.decodeIfPresent(Double.self, forKey: .verticalMargin)) ?? 8
        leftMargin = (try? c.decodeIfPresent(Double.self, forKey: .leftMargin)) ?? legacyH
        rightMargin = (try? c.decodeIfPresent(Double.self, forKey: .rightMargin)) ?? legacyH
        topMargin = (try? c.decodeIfPresent(Double.self, forKey: .topMargin)) ?? legacyV
        bottomMargin = (try? c.decodeIfPresent(Double.self, forKey: .bottomMargin)) ?? 6

        underlineStyle = (try? c.decodeIfPresent(TextUnderlineStyle.self, forKey: .underlineStyle)) ?? .none
        underlineOffset = (try? c.decodeIfPresent(Double.self, forKey: .underlineOffset)) ?? 2.0
        pageTurnMode = (try? c.decodeIfPresent(PageTurnMode.self, forKey: .pageTurnMode)) ?? .curl
        fontStyle = (try? c.decodeIfPresent(ReaderFontStyle.self, forKey: .fontStyle)) ?? .serif
        customFontPostScriptName = try? c.decodeIfPresent(String.self, forKey: .customFontPostScriptName)
        keepScreenAwake = (try? c.decodeIfPresent(Bool.self, forKey: .keepScreenAwake)) ?? false
        paragraphIndent = (try? c.decodeIfPresent(Bool.self, forKey: .paragraphIndent)) ?? true
        showHeaderChapter = (try? c.decodeIfPresent(Bool.self, forKey: .showHeaderChapter)) ?? true
        showFooterTime = (try? c.decodeIfPresent(Bool.self, forKey: .showFooterTime)) ?? true
        showFooterBattery = (try? c.decodeIfPresent(Bool.self, forKey: .showFooterBattery)) ?? true
        showFooterPage = (try? c.decodeIfPresent(Bool.self, forKey: .showFooterPage)) ?? true
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(appAppearance, forKey: .appAppearance)
        try c.encode(theme, forKey: .theme)
        try c.encode(fontSize, forKey: .fontSize)
        try c.encode(lineSpacing, forKey: .lineSpacing)
        try c.encode(paragraphSpacing, forKey: .paragraphSpacing)
        try c.encode(letterSpacing, forKey: .letterSpacing)
        try c.encode(topMargin, forKey: .topMargin)
        try c.encode(bottomMargin, forKey: .bottomMargin)
        try c.encode(leftMargin, forKey: .leftMargin)
        try c.encode(rightMargin, forKey: .rightMargin)
        try c.encode(underlineStyle, forKey: .underlineStyle)
        try c.encode(underlineOffset, forKey: .underlineOffset)
        try c.encode(pageTurnMode, forKey: .pageTurnMode)
        try c.encode(fontStyle, forKey: .fontStyle)
        try c.encodeIfPresent(customFontPostScriptName, forKey: .customFontPostScriptName)
        try c.encode(keepScreenAwake, forKey: .keepScreenAwake)
        try c.encode(paragraphIndent, forKey: .paragraphIndent)
        try c.encode(showHeaderChapter, forKey: .showHeaderChapter)
        try c.encode(showFooterTime, forKey: .showFooterTime)
        try c.encode(showFooterBattery, forKey: .showFooterBattery)
        try c.encode(showFooterPage, forKey: .showFooterPage)
    }

    var hasAnyFooterItem: Bool {
        showFooterTime || showFooterBattery || showFooterPage
    }

    func resolvedUIFont(size: CGFloat, weight: UIFont.Weight = .regular) -> UIFont {
        if let customPS = customFontPostScriptName, !customPS.isEmpty,
           let customFont = UIFont(name: customPS, size: size) {
            return customFont
        }
        return fontStyle.uiFont(size: size, weight: weight)
    }

    func resolvedSwiftUIFont(size: CGFloat, weight: Font.Weight = .regular) -> Font {
        if let customPS = customFontPostScriptName, !customPS.isEmpty {
            return .custom(customPS, size: size)
        }
        return Font(fontStyle.uiFont(size: size, weight: weight == .semibold ? .semibold : .regular))
    }
}
