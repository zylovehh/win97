// Theme.swift
// 主题系统：三套内置主题重做配色——墨海夜幕（暗色）、蜜桃晚霞（亮色）、
// 青柠海岛（亮色）。亮色是鲜亮彩底不是白底：白字仍清楚，液态玻璃有颜色可折射。
// 默认 / 自定颜色 / 三套内置共五项，不做导入导出主题。
// 注意：App 全局强制深色（Win97App 里 .preferredColorScheme(.dark)），
// 所以实际走的都是 dark 那套；light 的值留着，万一哪天放开浅色直接能用。

import SwiftUI
import UIKit

// MARK: - 颜色值

/// 一套深色或浅色的颜色。
struct ThemeVariant {
    let backgroundTop: Color
    let backgroundBottom: Color
    /// 四团光晕（左上、右上、左下、右中）。
    let glows: [Color]
    let accent: Color
    /// 卡片底色（没有就用 accent 加透明度凑）。
    let card: Color?
    /// 纯色背景用的单色（只有 dark 有；light 用 backgroundTop）。
    let plain: Color?
}

/// 一个主题的完整定义。
struct ThemeDefinition {
    let id: String
    let name: String
    let dark: ThemeVariant
    let light: ThemeVariant
    /// 卡片轮换用的渐变（每套 6~8 个，按文件里的顺序）。
    let tiles: [(Color, Color)]
}

extension Color {
    /// "#RRGGBB" 或 "#RRGGBBAA"（最后两位是透明度）。
    init(hex: String) {
        var h = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        if h.hasPrefix("#") { h.removeFirst() }
        var value: UInt64 = 0
        Scanner(string: h).scanHexInt64(&value)
        if h.count == 8 {
            let r = Double((value >> 24) & 0xFF) / 255
            let g = Double((value >> 16) & 0xFF) / 255
            let b = Double((value >> 8) & 0xFF) / 255
            let a = Double(value & 0xFF) / 255
            self.init(.sRGB, red: r, green: g, blue: b, opacity: a)
        } else {
            let r = Double((value >> 16) & 0xFF) / 255
            let g = Double((value >> 8) & 0xFF) / 255
            let b = Double(value & 0xFF) / 255
            self.init(.sRGB, red: r, green: g, blue: b, opacity: 1)
        }
    }

    /// 转回 "#RRGGBB"（取色器写回 UserDefaults 用）。
    var hexString: String {
        let ui = UIColor(self)
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        ui.getRed(&r, green: &g, blue: &b, alpha: &a)
        return String(format: "#%02X%02X%02X", Int(r * 255), Int(g * 255), Int(b * 255))
    }

    /// 深色底上可读：太暗自动提亮，黑色变浅灰。
    var readableOnDark: Color {
        let ui = UIColor(self)
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        ui.getRed(&r, green: &g, blue: &b, alpha: &a)
        let lum = 0.299 * Double(r) + 0.587 * Double(g) + 0.114 * Double(b)
        guard lum < 0.45 else { return self }
        return lightened(by: 0.45 - lum)
    }

    /// 变亮一点（自定颜色的卡片渐变用）。
    func lightened(by amount: Double) -> Color {
        let ui = UIColor(self)
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        ui.getRed(&r, green: &g, blue: &b, alpha: &a)
        return Color(.sRGB,
                     red: min(1, Double(r) + amount),
                     green: min(1, Double(g) + amount),
                     blue: min(1, Double(b) + amount),
                     opacity: Double(a))
    }
}

/// 内置主题的数据。id 沿用旧的，哥哥原来选的主题不会丢，只是换配色和名字。
enum BuiltinThemes {
    /// 暗色：墨海夜幕。深海蓝底 + 蓝青紫粉光晕，沉但不黑，玻璃折射看得见。
    static let midnight = ThemeDefinition(
        id: "midnight", name: "墨海夜幕",
        dark: ThemeVariant(
            backgroundTop: Color(hex: "#0B1026"), backgroundBottom: Color(hex: "#1D1245"),
            glows: [Color(hex: "#7A5CFFC2"), Color(hex: "#00D4FF94"), Color(hex: "#E05CFF85"), Color(hex: "#FF5C9E5C")],
            accent: Color(hex: "#8FB7FF"), card: Color(hex: "#1B1B4D33"), plain: Color(hex: "#0B1026")),
        light: ThemeVariant(
            backgroundTop: Color(hex: "#EAF2FF"), backgroundBottom: Color(hex: "#D6E6FF"),
            glows: [Color(hex: "#7FA8FF80"), Color(hex: "#7FE0FF60"), Color(hex: "#B9A8FF55"), Color(hex: "#FFA8E860")],
            accent: Color(hex: "#2563EB"), card: nil, plain: nil),
        tiles: [
            (Color(hex: "#6FB6FF"), Color(hex: "#2F6BFF")),
            (Color(hex: "#7FE0FF"), Color(hex: "#0891C7")),
            (Color(hex: "#A08CFF"), Color(hex: "#5B3FE0")),
            (Color(hex: "#5FF0D0"), Color(hex: "#0FA88C")),
            (Color(hex: "#FFA8E8"), Color(hex: "#C241B8")),
            (Color(hex: "#8C9CFF"), Color(hex: "#3A4BD0")),
            (Color(hex: "#9FDCFF"), Color(hex: "#2563EB")),
            (Color(hex: "#B9A8FF"), Color(hex: "#6E4DE8")),
        ])

    /// 亮色：蜜桃晚霞。莓红到焦橙的鲜亮底，珊瑚、粉、金、紫光晕，
    /// 颜色够多，液态玻璃透镜里能折出晚霞；底压在中深调，白字不糊。
    static let sunset = ThemeDefinition(
        id: "sunset", name: "蜜桃晚霞",
        dark: ThemeVariant(
            backgroundTop: Color(hex: "#6D214F"), backgroundBottom: Color(hex: "#A63D2A"),
            glows: [Color(hex: "#FF7A59C2"), Color(hex: "#FF4D8D94"), Color(hex: "#FFC24A85"), Color(hex: "#9B5CFF6B")],
            accent: Color(hex: "#FFB37A"), card: Color(hex: "#571E3D33"), plain: Color(hex: "#7A2A44")),
        light: ThemeVariant(
            backgroundTop: Color(hex: "#FFF1E8"), backgroundBottom: Color(hex: "#FFDCCB"),
            glows: [Color(hex: "#FFAA7A80"), Color(hex: "#FF8AB560"), Color(hex: "#FFD27A55"), Color(hex: "#C9A6FF55")],
            accent: Color(hex: "#D9481F"), card: nil, plain: nil),
        tiles: [
            (Color(hex: "#FFB37A"), Color(hex: "#E8562A")),
            (Color(hex: "#FF9EC4"), Color(hex: "#D9367A")),
            (Color(hex: "#FFD27A"), Color(hex: "#D98A1F")),
            (Color(hex: "#FF8A7A"), Color(hex: "#C93A3A")),
            (Color(hex: "#D9A6FF"), Color(hex: "#8B46C7")),
            (Color(hex: "#FFC4A3"), Color(hex: "#E06A3A")),
        ])

    /// 亮色：青柠海岛。湖青到翠绿的鲜亮底，青柠、薄荷、天蓝、嫩黄光晕，
    /// 清爽透亮，玻璃折射出海岛水色；同样压中深调保白字。
    static let forest = ThemeDefinition(
        id: "forest", name: "青柠海岛",
        dark: ThemeVariant(
            backgroundTop: Color(hex: "#0B5E63"), backgroundBottom: Color(hex: "#1E7A4F"),
            glows: [Color(hex: "#A3E635C2"), Color(hex: "#2DD4BF94"), Color(hex: "#38BDF885"), Color(hex: "#FDE68A6B")],
            accent: Color(hex: "#7CF2B0"), card: Color(hex: "#0A4A4233"), plain: Color(hex: "#0B5E63")),
        light: ThemeVariant(
            backgroundTop: Color(hex: "#ECFDF5"), backgroundBottom: Color(hex: "#D1FAE5"),
            glows: [Color(hex: "#A3E63566"), Color(hex: "#5EEAD460"), Color(hex: "#7DD3FC55"), Color(hex: "#FDE68A55")],
            accent: Color(hex: "#059669"), card: nil, plain: nil),
        tiles: [
            (Color(hex: "#BEF264"), Color(hex: "#65A30D")),
            (Color(hex: "#6FF5D8"), Color(hex: "#0D9488")),
            (Color(hex: "#7DD3FC"), Color(hex: "#0284C7")),
            (Color(hex: "#A7F3D0"), Color(hex: "#059669")),
            (Color(hex: "#FDE68A"), Color(hex: "#D97706")),
            (Color(hex: "#86FFB0"), Color(hex: "#16A34A")),
        ])
}

// MARK: - 主题管理

/// 主题选择存在 UserDefaults 里；单例，各页直接用，不走 environment（有的页
/// 是 sheet 里弹出来的，environment 传不到会闪退，单例最稳）。
final class ThemeManager: ObservableObject {
    static let shared = ThemeManager()

    enum ID: String, CaseIterable {
        case `default` = "default"
        case custom = "custom"
        case midnight = "midnight"
        case sunset = "sunset"
        case forest = "forest"

        var displayName: String {
            switch self {
            case .default: return "默认"
            case .custom: return "自定颜色"
            case .midnight: return "墨海夜幕"
            case .sunset: return "蜜桃晚霞"
            case .forest: return "青柠海岛"
            }
        }
    }

    @AppStorage("win97.theme.id") var themeIDRaw: String = ID.midnight.rawValue
    @AppStorage("win97.theme.customColor") var customColorHex: String = "#2F6BFF"
    @AppStorage("win97.theme.plainBackground") var plainBackground: Bool = false
    @AppStorage("win97.theme.colorfulCards") var colorfulCards: Bool = false
    /// 固定卡片颜色的 hex；空串 = 不固定，按主题色轮着来。
    @AppStorage("win97.theme.cardColor") var cardColorHex: String = ""

    var themeID: ID {
        get { ID(rawValue: themeIDRaw) ?? .midnight }
        set { themeIDRaw = newValue.rawValue }
    }

    var customColor: Color {
        get { Color(hex: customColorHex) }
        set { customColorHex = newValue.hexString }
    }

    var fixedCardColor: Color? {
        get { cardColorHex.isEmpty ? nil : Color(hex: cardColorHex) }
        set { cardColorHex = newValue?.hexString ?? "" }
    }

    /// 当前主题的定义（自定颜色是现算的：底用深蓝黑，光晕是自定颜色加透明度）。
    var currentDefinition: ThemeDefinition {
        switch themeID {
        case .default:
            // 默认不套主题：给一套 App 原来的深色，背景图那页自己处理。
            return ThemeDefinition(
                id: "default", name: "默认",
                dark: ThemeVariant(backgroundTop: Color(hex: "#1D2433"), backgroundBottom: Color(hex: "#141B2B"),
                                   glows: [Color(hex: "#2F6BFF8C"), Color(hex: "#00C2FF70"), Color(hex: "#7A5CFF61"), Color(hex: "#E05CFF47")],
                                   accent: Color(hex: "#0A84FF"), card: nil, plain: Color(hex: "#000000")),
                light: ThemeVariant(backgroundTop: .white, backgroundBottom: Color(hex: "#F2F2F7"),
                                    glows: [], accent: Color(hex: "#0A84FF"), card: nil, plain: .white),
                tiles: [])
        case .custom:
            let c = customColor
            return ThemeDefinition(
                id: "custom", name: "自定颜色",
                dark: ThemeVariant(backgroundTop: Color(hex: "#131C36"), backgroundBottom: Color(hex: "#0E1730"),
                                   glows: [c.opacity(0.76), c.opacity(0.58), c.opacity(0.50), c.opacity(0.38)],
                                   accent: c.readableOnDark, card: nil, plain: Color(hex: "#131C36")),
                light: ThemeVariant(backgroundTop: Color(hex: "#F2F4F8"), backgroundBottom: Color(hex: "#E8ECF2"),
                                    glows: [c.opacity(0.50), c.opacity(0.38), c.opacity(0.33), c.opacity(0.25)],
                                    accent: c, card: nil, plain: .white),
                tiles: (0..<8).map { i in
                    (c.lightened(by: 0.30 - Double(i) * 0.03), c)
                })
        case .midnight:
            return BuiltinThemes.midnight
        case .sunset:
            return BuiltinThemes.sunset
        case .forest:
            return BuiltinThemes.forest
        }
    }

    /// 当前深浅下的一套颜色（App 强制深色，实际走 dark；light 留着备用）。
    func colors(for scheme: ColorScheme) -> ThemeVariant {
        scheme == .dark ? currentDefinition.dark : currentDefinition.light
    }

    /// 卡片描边的渐变：固定了卡片颜色就用纯色，没固定就按主题 tiles 轮着来。
    /// id 用壁纸的 id，同一个壁纸每次算出来是同一个色（不会切页就变）。
    func cardGradient(forItemID id: String) -> LinearGradient {
        if let fixed = fixedCardColor {
            return LinearGradient(colors: [fixed, fixed], startPoint: .topLeading, endPoint: .bottomTrailing)
        }
        let tiles = currentDefinition.tiles
        guard !tiles.isEmpty else {
            let accent = currentDefinition.dark.accent
            return LinearGradient(colors: [accent, accent], startPoint: .topLeading, endPoint: .bottomTrailing)
        }
        var hash = 0
        for scalar in id.unicodeScalars {
            hash = (hash &* 31) &+ Int(scalar.value)
        }
        // 用掩码去符号位，不用 abs（hash 恰好是 Int.min 时 abs 会 trap）。
        let pair = tiles[(hash & 0x7FFFFFFF) % tiles.count]
        return LinearGradient(colors: [pair.0, pair.1], startPoint: .topLeading, endPoint: .bottomTrailing)
    }

    /// 卡片底色：主题自带 card 就用它，没有就用 accent 加透明度凑。
    func cardBackground(for scheme: ColorScheme) -> Color {
        let variant = colors(for: scheme)
        if let card = variant.card { return card }
        return variant.accent.opacity(0.14)
    }

    // 全 App 统一走主题风格：各页不再写死蓝/青，强调色、主按钮渐变、
    // 卡片底都从这里取，换主题整 App 一起换。App 强制深色，取 dark 那套。
    /// 当前主题强调色（图标、选中、链接、开关、进度）。
    var accentColor: Color { currentDefinition.dark.accent }
    /// 主按钮渐变：用主题卡片轮换的第一对色（不透明，白字清楚）；
    /// 默认/自定没有或现算时退回强调色到光晕色。
    var accentGradient: LinearGradient {
        if let pair = currentDefinition.tiles.first {
            return LinearGradient(colors: [pair.0, pair.1],
                                  startPoint: .leading, endPoint: .trailing)
        }
        let variant = currentDefinition.dark
        let second = variant.glows.count > 1 ? variant.glows[1] : variant.accent
        return LinearGradient(colors: [variant.accent, second],
                              startPoint: .leading, endPoint: .trailing)
    }
    /// 轮换色第 i 个（分类小图标等）：跟主题 tiles 走，没有就用强调色。
    func tileColor(_ index: Int) -> Color {
        let tiles = currentDefinition.tiles
        guard !tiles.isEmpty else { return accentColor }
        return tiles[((index % tiles.count) + tiles.count) % tiles.count].0
    }
    /// 流动渐变色串（QQ 群/下载地址流动字）：主题轮换色首尾相接循环。
    var flowingColors: [Color] {
        let tiles = currentDefinition.tiles
        if !tiles.isEmpty {
            let colors = tiles.flatMap { [$0.0, $0.1] }
            return colors + [colors[0]]
        }
        let variant = currentDefinition.dark
        return [variant.accent] + variant.glows + [variant.accent]
    }
    /// 次渐变（唱片、波形等第二处显眼色）：轮换第二对，没有就用主渐变。
    var secondaryGradient: LinearGradient {
        let tiles = currentDefinition.tiles
        if tiles.count > 1 {
            return LinearGradient(colors: [tiles[1].0, tiles[1].1],
                                  startPoint: .topLeading, endPoint: .bottomTrailing)
        }
        return accentGradient
    }
}

// MARK: - 主题背景

/// 主题渐变 + 四团光晕。
/// 默认主题返回透明（外层 AppBackgroundView 会垫原来的背景图）。
struct ThemeBackgroundView: View {
    @ObservedObject private var theme = ThemeManager.shared
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        if theme.themeID == .default {
            Color.clear
        } else {
            let variant = theme.colors(for: scheme)
            GeometryReader { geo in
                ZStack {
                    if theme.plainBackground {
                        (variant.plain ?? variant.backgroundTop)
                    } else {
                        LinearGradient(
                            colors: [variant.backgroundTop, variant.backgroundBottom],
                            startPoint: .top, endPoint: .bottom)
                        // 彩色光晕衬液态玻璃：底太暗、光晕躲屏外时玻璃没东西可折射，
                        // 看着就是一块灰。光晕拉进屏内、放大糊开，中间再补一团淡的，
                        // 按钮走到哪都有颜色可透；浓度压住，别太亮抢字。
                        // 四团光晕：左上、右上、左下、右中。
                        glowCircle(variant.glows[0])
                            .position(x: 30, y: 80)
                        glowCircle(variant.glows[1])
                            .position(x: geo.size.width - 20, y: 180)
                        glowCircle(variant.glows[2])
                            .position(x: 20, y: geo.size.height - 70)
                        glowCircle(variant.glows[3])
                            .position(x: geo.size.width - 10, y: geo.size.height * 0.52)
                        // 屏中淡光：详情页安装按钮、歌单卡都在中下段，补一团才有折射。
glowCircle(variant.glows[1].opacity(0.55))
                            .position(x: geo.size.width * 0.52, y: geo.size.height * 0.62)
                        // 顶部一层极淡的亮，玻璃上沿的高光才接得住背景。
                        LinearGradient(colors: [.white.opacity(0.07), .clear],
                                       startPoint: .top, endPoint: .center)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .ignoresSafeArea()
        }
    }

    private func glowCircle(_ color: Color) -> some View {
        Circle()
            .fill(RadialGradient(colors: [color, color.opacity(0)],
                                 center: .center, startRadius: 0, endRadius: 260))
            .frame(width: 520, height: 520)
    }
}

// MARK: - 主题设置页

/// 状态页“主题”卡点进来的二级页（照确认过的预览画的）。
struct ThemeSettingsView: View {
    @ObservedObject private var theme = ThemeManager.shared
    @Environment(\.colorScheme) private var scheme

    private var accent: Color { theme.colors(for: scheme).accent }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                // 五项主题。
                VStack(spacing: 0) {
                    themeRow(id: .default, title: "默认", subtitle: "App 现在的样子，不套任何主题",
                             bar: LinearGradient(colors: [Color(hex: "#3A3F4A"), Color(hex: "#171A21")],
                                                 startPoint: .leading, endPoint: .trailing))
                    Divider().background(Color.white.opacity(0.08)).padding(.leading, 14)
                    customRow
                    Divider().background(Color.white.opacity(0.08)).padding(.leading, 14)
                    themeRow(id: .midnight, title: "墨海夜幕", subtitle: "内置 · 暗色",
                             bar: LinearGradient(colors: [Color(hex: "#081426"), Color(hex: "#2F7BFF"), Color(hex: "#00D4FF")],
                                                 startPoint: .leading, endPoint: .trailing))
                    Divider().background(Color.white.opacity(0.08)).padding(.leading, 14)
                    themeRow(id: .sunset, title: "蜜桃晚霞", subtitle: "内置 · 亮色",
                             bar: LinearGradient(colors: [Color(hex: "#FF4D8D"), Color(hex: "#FF7A59"), Color(hex: "#FFC24A")],
                                                 startPoint: .leading, endPoint: .trailing))
                    Divider().background(Color.white.opacity(0.08)).padding(.leading, 14)
                    themeRow(id: .forest, title: "青柠海岛", subtitle: "内置 · 亮色",
                             bar: LinearGradient(colors: [Color(hex: "#38BDF8"), Color(hex: "#2DD4BF"), Color(hex: "#A3E635")],
                                                 startPoint: .leading, endPoint: .trailing))
                }
                .background(theme.cardBackground(for: scheme), in: RoundedRectangle(cornerRadius: 16))
                .overlay(RoundedRectangle(cornerRadius: 16).stroke(.white.opacity(0.1), lineWidth: 1))

                Text("轻点主题即可使用。亮色是鲜亮彩底，液态玻璃折射更明显。")
                    .font(.caption).foregroundStyle(.secondary)
                    .padding(.horizontal, 4)

                // 三个开关。
                VStack(spacing: 0) {
                    Toggle(isOn: $theme.plainBackground) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("纯色背景").font(.headline)
                            Text("打开后背景用纯色，不用渐变和光晕").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .padding(14)
                    Divider().background(Color.white.opacity(0.08)).padding(.leading, 14)
                    Toggle(isOn: $theme.colorfulCards) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("彩色卡片").font(.headline)
                            Text("目录里的壁纸卡片带上主题色").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .padding(14)
                    Divider().background(Color.white.opacity(0.08)).padding(.leading, 14)
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("卡片颜色").font(.headline)
                            Text("每张卡片使用其图标的颜色").font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if theme.fixedCardColor != nil {
                            Button("恢复轮换") { theme.fixedCardColor = nil }
                                .font(.caption).foregroundStyle(accent)
                        }
                        ColorPicker("", selection: Binding(
                            get: { theme.fixedCardColor ?? theme.colors(for: scheme).accent },
                            set: { theme.fixedCardColor = $0 }
                        ), supportsOpacity: false)
                        .labelsHidden()
                    }
                    .padding(14)
                }
                .background(theme.cardBackground(for: scheme), in: RoundedRectangle(cornerRadius: 16))
                .overlay(RoundedRectangle(cornerRadius: 16).stroke(.white.opacity(0.1), lineWidth: 1))

                Text("挑一个固定颜色后，全部卡片都用这个颜色；不挑就按主题色轮着来。")
                    .font(.caption).foregroundStyle(.secondary)
                    .padding(.horizontal, 4)

                Text("主题只改 App 的样子，不改壁纸和安装。\n换主题立刻生效，不用重启 App。")
                    .font(.caption).foregroundStyle(.secondary)
                    .padding(.horizontal, 4)
            }
            .padding()
        }
        .tint(accent)
        .onChange(of: theme.themeIDRaw) { _, _ in PolishHaptic.tap() }
        .background(AppBackgroundView())
        .navigationTitle("主题")
        .navigationBarTitleDisplayMode(.inline)
    }

    /// 一行主题：名字、说明、右边色条、选中打勾。
    private func themeRow(id: ThemeManager.ID, title: String, subtitle: String, bar: LinearGradient) -> some View {
        Button {
            theme.themeID = id
        } label: {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.headline)
                    Text(subtitle).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                RoundedRectangle(cornerRadius: 8)
                    .fill(bar)
                    .frame(width: 56, height: 28)
                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(.white.opacity(0.25), lineWidth: 1))
                if theme.themeID == id {
                    Image(systemName: "checkmark")
                        .font(.headline).foregroundStyle(accent)
                } else {
                    // 占位，让没选中的行跟选中的行对齐。
                    Image(systemName: "checkmark")
                        .font(.headline).foregroundStyle(.clear)
                }
            }
            .padding(14)
            .contentShape(Rectangle())
        }
        .buttonStyle(PolishPressStyle())
        .background(theme.themeID == id ? accent.opacity(0.14) : Color.clear)
    }

    /// 自定颜色那行：右边是个取色器，点了就切到自定颜色。
    private var customRow: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("自定颜色").font(.headline)
                Text("自己挑一个颜色当主题色").font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            ColorPicker("", selection: Binding(
                get: { theme.customColor },
                set: {
                    theme.customColor = $0
                    theme.themeID = .custom
                }
            ), supportsOpacity: false)
            .labelsHidden()
            if theme.themeID == .custom {
                Image(systemName: "checkmark")
                    .font(.headline).foregroundStyle(accent)
            } else {
                Image(systemName: "checkmark")
                    .font(.headline).foregroundStyle(.clear)
            }
        }
        .padding(14)
        .contentShape(Rectangle())
        .onTapGesture { theme.themeID = .custom }
        .background(theme.themeID == .custom ? accent.opacity(0.14) : Color.clear)
    }
}

// MARK: - 全 App 统一打磨件（紧凑 + 交互）

/// 轻震动：点选、收藏、切换时给一下手感；系统关了触感就自然没反应。
enum PolishHaptic {
    static func tap() {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }
    static func success() {
        UINotificationFeedbackGenerator().notificationOccurred(.success)
    }
}

/// 统一按压：按下缩到 0.96、松开弹簧弹回（超调小，不夸张）。
/// 列表行、卡片、药丸按钮都套这个，不再各页 .plain 没反馈。
struct PolishPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.96 : 1.0)
            .opacity(configuration.isPressed ? 0.85 : 1.0)
            .animation(.spring(response: 0.32, dampingFraction: 0.62),
                       value: configuration.isPressed)
    }
}

/// 紧凑玻璃卡：跟主题页同款，清透不带底色，圆角 16。
/// 各页菜单行/信息区统一套，密度比原来 padding 16 的大卡紧一圈。
struct PolishCardModifier: ViewModifier {
    var cornerRadius: CGFloat = 16
    @ObservedObject private var theme = ThemeManager.shared
    func body(content: Content) -> some View {
        content
            // 照主题页的卡：只垫一层极淡的主题卡色，背景光晕透出来，
            // 不再压黑底、不加透镜高光——管理和状态页的卡原来比主题页
            // 实一截，就是黑底和高光叠出来的。细边跟主题页一样。
            .background(theme.cardBackground(for: .dark),
                        in: RoundedRectangle(cornerRadius: cornerRadius))
            .overlay(RoundedRectangle(cornerRadius: cornerRadius)
                        .stroke(LinearGradient(colors: [.white.opacity(0.55), Color(hex:"#8B7CFF").opacity(0.65), Color(hex:"#38D6FF").opacity(0.5), Color(hex:"#FF7AC8").opacity(0.45)], startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 1))
            .shadow(color: Color(hex:"#6E5CFF").opacity(0.18), radius: 10, y: 4)
    }
}

extension View {
    func polishCard(cornerRadius: CGFloat = 16) -> some View {
        modifier(PolishCardModifier(cornerRadius: cornerRadius))
    }

    /// 错峰浮现：按序号晚 40ms 一档淡入上移，只播一次；
    /// 开了「减弱动态效果」就直接显示，不动。
    func staggerAppear(index: Int) -> some View {
        modifier(StaggerAppearModifier(index: index))
    }
}

private struct StaggerAppearModifier: ViewModifier {
    let index: Int
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var shown = false

    func body(content: Content) -> some View {
        content
            .opacity(shown || reduceMotion ? 1 : 0)
            .offset(y: shown || reduceMotion ? 0 : 14)
            .onAppear {
                guard !shown, !reduceMotion else { shown = true; return }
                withAnimation(.spring(response: 0.45, dampingFraction: 0.82)
                    .delay(Double(min(index, 10)) * 0.04)) {
                    shown = true
                }
            }
    }
}

/// 菜单行图标块：图标放进带主题色淡底的圆角方块里，一排看过去有节奏。
struct PolishIconBadge: View {
    let systemName: String
    /// 不传就用主题强调色，各页菜单图标统一跟主题走。
    var tint: Color? = nil
    @ObservedObject private var theme = ThemeManager.shared
    var body: some View {
        let color = tint ?? theme.accentColor
        Image(systemName: systemName)
            .font(.system(size: 16, weight: .semibold))
            .foregroundStyle(color)
            .frame(width: 34, height: 34)
            .background(LinearGradient(colors:[color.opacity(0.32), Color(hex:"#7A5CFF").opacity(0.22)], startPoint:.topLeading, endPoint:.bottomTrailing), in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10)
                .stroke(color.opacity(0.28), lineWidth: 1))
    }
}

/// 空状态：图标 + 一句话 + 可选按钮，不再只剩一行灰字。
struct PolishEmptyState: View {
    let systemName: String
    let title: String
    var subtitle: String? = nil
    @ObservedObject private var theme = ThemeManager.shared
    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: systemName)
                .font(.system(size: 34, weight: .light))
                .foregroundStyle(theme.accentColor.opacity(0.85))
                .frame(width: 64, height: 64)
                .background(theme.accentColor.opacity(0.12), in: Circle())
                .overlay(Circle().stroke(theme.accentColor.opacity(0.25), lineWidth: 1))
            Text(title).font(.subheadline.weight(.semibold))
            if let subtitle {
                Text(subtitle)
                    .font(.caption).foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 28)
        .padding(.horizontal, 20)
    }
}

/// 骨架占位块：加载时先占住形状，扫光提示「在来」，布局不跳。
struct PolishSkeletonBlock: View {
    var cornerRadius: CGFloat = 16
    @ObservedObject private var theme = ThemeManager.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var sweep = false

    var body: some View {
        RoundedRectangle(cornerRadius: cornerRadius)
            .fill(theme.accentColor.opacity(0.10))
            .overlay {
                if !reduceMotion {
                    GeometryReader { geo in
                        LinearGradient(colors: [.clear, .white.opacity(0.13), .clear],
                                       startPoint: .leading, endPoint: .trailing)
                            .frame(width: geo.size.width * 0.6)
                            .offset(x: sweep ? geo.size.width : -geo.size.width * 0.6)
                    }
                    .clipShape(RoundedRectangle(cornerRadius: cornerRadius))
                }
            }
            .overlay(RoundedRectangle(cornerRadius: cornerRadius)
                .stroke(.white.opacity(0.08), lineWidth: 1))
            .onAppear {
                guard !reduceMotion else { return }
                withAnimation(.easeInOut(duration: 1.15).repeatForever(autoreverses: false)) {
                    sweep = true
                }
            }
            .accessibilityHidden(true)
    }
}

// MARK: - 真液态玻璃（清透折射 + 透镜高光 + 边缘游移）

/// 真液态玻璃按钮：底是系统透明玻璃（iOS 26+ 自带折射，背景在胶囊里
/// 被透镜弯折、放大，里边不填色、不染色），上面叠三层光学件：
/// ① 透镜亮斑：径向高光停左上，手指拖动跟到指尖下，整块朝指尖轻倾；
/// ② 厚度内沿：内侧一圈糊开的亮沿 + 上沿镜面线 + 下沿回光，
///    像玻璃有厚度、光在边缘折射（只给按钮，卡片不描边，免得一圈太亮）；
/// ③ 边缘游移：一段亮弧沿边缘慢慢绕圈走，手指按住时亮弧转到指尖方向。
/// interactive=false 只留静态高光且绝不挂拖动手势（滚动里的满宽按钮用，
/// 挂手势会吃掉上滑，状态页实测）；wandering 只给少数显眼按钮，
/// 满屏小圆钮不逐个跑动画，免得费电发热。
/// 高光不挡点按；开了「减弱动态效果」不跟手、不倾斜、亮弧停住。
struct LensGlassModifier<S: Shape>: ViewModifier {
    let shape: S
    var interactive: Bool = true
    /// 按钮才开：厚度内沿 + 上沿镜面 + 下沿回光。
    var rimmed: Bool = false
    /// 显眼按钮才开：亮弧沿边缘游移绕圈。
    var wandering: Bool = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// 指尖在块内的位置（0~1）；nil = 没碰，高光回左上。
    @State private var touch: UnitPoint?
    /// 块的尺寸：把指尖坐标换算成 0~1 用。
    @State private var size: CGSize = .zero

    private var dx: CGFloat { touch.map { ($0.x - 0.5) * 2 } ?? 0 }
    private var dy: CGFloat { touch.map { ($0.y - 0.5) * 2 } ?? 0 }

    /// 亮弧角度：手指按住时指向指尖，没碰时慢慢绕圈（约 9 秒一圈）。
    private func arcAngle(at date: Date) -> Angle {
        if touch != nil {
            return .radians(atan2(Double(dy), Double(dx)))
        }
        let t = date.timeIntervalSinceReferenceDate
        return .degrees(t.truncatingRemainder(dividingBy: 9) / 9 * 360 - 120)
    }

    /// 边缘亮弧：一小段亮、其余近乎透明，糊开一层当透光光晕。
    private func edgeArc(angle: Angle) -> some View {
        let arc = AngularGradient(
            gradient: Gradient(stops: [
                .init(color: .white.opacity(0.85), location: 0),
                .init(color: .white.opacity(0.25), location: 0.08),
                .init(color: .white.opacity(0.04), location: 0.22),
                .init(color: .white.opacity(0.04), location: 0.78),
                .init(color: .white.opacity(0.25), location: 0.92),
                .init(color: .white.opacity(0.85), location: 1),
            ]),
            center: .center, angle: angle)
        return ZStack {
            shape.stroke(arc, lineWidth: 3).blur(radius: 3).opacity(0.4)
            shape.stroke(arc, lineWidth: 1.4)
        }
        .allowsHitTesting(false)
    }

    func body(content: Content) -> some View {
        content
            // 透镜亮斑：一团径向亮斑，中心跟指尖走，裁进形状里。
            // 按钮版压淡一点，折射交给系统玻璃，亮斑只当镜面反光。
            .overlay {
                shape.fill(RadialGradient(
                    colors: [.white.opacity(touch == nil ? (rimmed ? 0.10 : 0.16) : 0.32),
                             .white.opacity(0.04), .clear],
                    center: touch ?? UnitPoint(x: 0.35, y: 0.12),
                    startRadius: 0, endRadius: 170))
                    .allowsHitTesting(false)
            }
            // 厚度内沿：内侧糊亮沿 + 上沿镜面线 + 下沿回光。
            .overlay {
                if rimmed {
                    ZStack {
                        shape.stroke(.white.opacity(0.30), lineWidth: 5)
                            .blur(radius: 5)
                            .clipShape(shape)
                        shape.stroke(
                            LinearGradient(colors: [.white.opacity(0.55),
                                                    .white.opacity(0.06),
                                                    .white.opacity(0.22)],
                                           startPoint: .top, endPoint: .bottom),
                            lineWidth: 1)
                    }
                    .allowsHitTesting(false)
                }
            }
            // 边缘游移亮弧。
            .overlay {
                if rimmed && wandering && !reduceMotion {
                    TimelineView(.animation(minimumInterval: 1.0 / 20.0)) { timeline in
                        edgeArc(angle: arcAngle(at: timeline.date))
                    }
                } else if rimmed {
                    edgeArc(angle: .degrees(-120))
                }
            }
            // 轮廓偏折：朝指尖轻倾 + 微移，幅度小不夸张。
            .rotation3DEffect(.degrees(touch == nil ? 0 : 4),
                              axis: (x: -dy, y: dx, z: 0), perspective: 0.6)
            .offset(x: dx * 2, y: dy * 1.5)
            .animation(.spring(response: 0.38, dampingFraction: 0.62),
                       value: touch == nil)
            .background {
                GeometryReader { geo in
                    Color.clear
                        .onAppear { size = geo.size }
                        .onChange(of: geo.size) { _, newSize in size = newSize }
                }
            }
            // 静态玻璃（滚动里的卡片/满宽按钮）绝不挂拖动手势：满宽件一挂
            // 手势，手指落在哪儿滚动就被它吃掉，整页上滑失效（状态页实测）。
            // including .none 时手势根本不参与识别，滚动照常。
            // 只有 interactive 的小件/固定栏才跟指尖。
            .simultaneousGesture(
                DragGesture(minimumDistance: 8, coordinateSpace: .local)
                    .onChanged { value in
                        guard size.width > 0, size.height > 0 else { return }
                        touch = UnitPoint(
                            x: min(max(value.location.x / size.width, 0), 1),
                            y: min(max(value.location.y / size.height, 0), 1))
                    }
                    .onEnded { _ in
                        withAnimation(.spring(response: 0.42, dampingFraction: 0.60)) {
                            touch = nil
                        }
                    },
                including: interactive && !reduceMotion ? .all : .none)
    }
}

/// 真液态玻璃按钮底：系统透明玻璃折射 + 透镜高光 + 厚度内沿 + 边缘游移。
/// iOS 26+ 用可交互的透明系统玻璃：按下时玻璃本身会形变、折射跟着变，
/// 里边不填色，背景原样透出来被弯折。低版本回退极淡白底 + 同套高光。
struct LiquidGlassButtonModifier<S: Shape>: ViewModifier {
    let shape: S
    var interactive: Bool = true
    var wandering: Bool = false

    func body(content: Content) -> some View {
        Group {
            if #available(iOS 26.0, *) {
                // interactive=false 时系统玻璃也不能带交互：之前不管传啥都写死
                // .interactive()，套在按钮上会跟按钮自己的点按抢，标题栏左上角
                // 切换钮真机点不动就是这个根子。静态玻璃只折射、不抢点按。
                content.glassEffect(interactive ? .clear.interactive() : .clear, in: shape)
            } else {
                // 26 以下退回 18 原生主题：简单半透明底 + 发丝边，
                // 不叠透镜高光/blur 描边/游移亮弧（lensGlass 低版本直接放行）。
                content.background(Color.white.opacity(0.08), in: shape)
                    .overlay(shape.stroke(Color.white.opacity(0.18), lineWidth: 0.8))
            }
        }
        .lensGlass(shape, interactive: interactive, rimmed: true, wandering: wandering)
    }
}

/// 真液态玻璃填充件：当 background 用（选中药丸、安装按钮底），
/// 尺寸跟被垫的标签走，里边完全清透，只有折射和高光。
struct LiquidGlassFill<S: Shape>: View {
    let shape: S
    var wandering: Bool = false

    var body: some View {
        shape.fill(Color.clear)
            .liquidGlassButton(shape, interactive: false, wandering: wandering)
    }
}

extension View {
    /// 套透镜玻璃高光：形状跟玻璃底一致，指尖拖动高光跟随偏折。
    func lensGlass<S: Shape>(_ shape: S, interactive: Bool = true,
                             rimmed: Bool = false, wandering: Bool = false) -> some View {
        // 透镜高光/厚度内沿/游移亮弧只给 26+ 液态玻璃；26 以下走
        // 18 原生主题，自画玻璃整套不挂，固定处靠系统原生材质。
        Group {
            if #available(iOS 26.0, *) {
                modifier(LensGlassModifier(shape: shape, interactive: interactive,
                                           rimmed: rimmed, wandering: wandering))
            } else {
                self
            }
        }
    }

    /// 套真液态玻璃按钮底：清透折射 + 透镜高光 + 边缘游移。
    func liquidGlassButton<S: Shape>(_ shape: S, interactive: Bool = true,
                                     wandering: Bool = false) -> some View {
        modifier(LiquidGlassButtonModifier(shape: shape, interactive: interactive,
                                           wandering: wandering))
    }
}


// MARK: - 轻量玻璃组件（V3.2.3）

/// 小玻璃下载胶囊：固定尺寸、等宽数字、超999显999+，新和次数一起显。
/// 「新」是小圆点写新、贴在胶囊右上边上，无高光无白边，不参与布局。
/// 卡片按钮深色半透明磨砂原生玻璃（照桌面文件夹质感，iOS 26 glassEffect regular 深色衬底非交互，低版本系统磨砂材质加深色衬底），透出封面颜色、白字清楚、无灰实底无白描边。
/// 轻微磨砂原生玻璃：不填灰实底、不描白边，透出底下封面又保白字可读。
/// 非交互版，不抢按钮点按和目录滑动；低版本回退极淡透明底。
/// 滚动卡片内按钮/胶囊专用静态磨砂（build65 掉帧修复）：半透明深色底加细亮边，
/// 不用原生 glassEffect 实时磨砂模糊——满屏卡片每张四处实时模糊真机掉帧。
/// 视觉照桌面文件夹磨砂：透出封面颜色、白字清楚、无灰实底无白描边。
/// 真原生玻璃只留顶栏/分类/搜索/底栏/详情等固定处（NativeClearGlass）。
struct StaticFrostedGlass<S: Shape>: ViewModifier {
    let shape: S
    func body(content: Content) -> some View {
        content
            .background(Color.black.opacity(0.32), in: shape)
            .overlay(shape.stroke(Color.white.opacity(0.28), lineWidth: 0.8))
    }
}

struct NativeClearGlass<S: Shape>: ViewModifier {
    let shape: S
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content.glassEffect(.regular.tint(.black.opacity(0.30)), in: shape)
        } else {
            content.background(.ultraThinMaterial, in: shape).background(Color.black.opacity(0.18), in: shape)
        }
    }
}

struct DownloadCountCapsule: View {
    let count: Int
    let isNew: Bool
    var compact: Bool = false
    var body: some View {
        ZStack(alignment: .topTrailing) {
            HStack(spacing: compact ? 2 : 4) {
                // 下载图标：白色实心圆里向下箭头挖空透明、透出底下封面（哥哥 2026-12-29 定），静态绘制不加模糊。
                ZStack {
                    Circle().fill(.white)
                    Image(systemName: "arrow.down")
                        .font(.system(size: compact ? 7 : 9, weight: .black))
                        .blendMode(.destinationOut)
                }
                .compositingGroup()
                .frame(width: compact ? 14 : 17, height: compact ? 14 : 17)
                Text(count > 999 ? "999+" : "\(count)")
                    .font(.system(size: compact ? 10 : 12, weight: .bold)).monospacedDigit()
                    .lineLimit(1).minimumScaleFactor(0.8)
            }
            .foregroundStyle(.white)
            .frame(width: compact ? 42 : 50, height: compact ? 22 : 28)
            .modifier(StaticFrostedGlass(shape: Capsule()))
            if isNew {
                Text("新")
                    .font(.system(size: compact ? 8 : 10, weight: .bold)).foregroundStyle(.white)
                    .frame(width: compact ? 16 : 20, height: compact ? 16 : 20)
                    .background(Color(hex:"#F46096"), in: Circle())
                    .offset(x: compact ? 6 : 8, y: compact ? -6 : -8)
            }
        }
        .accessibilityLabel(isNew ? "新上架，下载 \(count) 次" : "下载 \(count) 次")
    }
}

/// 卡片边缘恢复以前清爽样子（哥哥 2026-12-28 定）：不要白边描边，
/// 只保留圆角裁剪和很轻的阴影。原生玻璃只放顶栏/搜索/分类/底栏/按钮/详情页等固定处。
struct ClearGlassEdge: ViewModifier {
    var cornerRadius: CGFloat = 20
    func body(content: Content) -> some View {
        // build65：整卡阴影去掉，满屏卡片逐张算阴影也是滚动成本。
        content
    }
}
extension View {
    func clearGlassEdge(cornerRadius: CGFloat = 20) -> some View {
        modifier(ClearGlassEdge(cornerRadius: cornerRadius))
    }
}
