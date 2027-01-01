// Win97App.swift
// 复刻版 App 壳：SwiftUI 入口（干净重写，无广告 SDK、无会员逻辑）。
// V6 四个页签：目录 → 导入 → 深景 → 状态（安装并进导入详情页）。

import SwiftUI
import UIKit

@main
struct Win97App: App {
    @StateObject private var state = AppState()

    init() {
        // 留住 Grappa 令牌函数：安装时 Rust 层靠 dlsym 找这个符号，
        // 没有它，图书同步拿不到令牌，手机会回同步失败。
        _ = ALGetGrappaToken(0, 0, 0, nil, 0, nil, nil, 0)
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(state)
                // #02：全 App 强制深色。背景是深色涂鸦图（AppBackgroundView），
                // 浅色模式的黑字/深灰字在黑底上看不见——Duo 截图里标题、次要文字、
                // 没选中的安装方式、底部页签全是这么糊住的。深色下标题白字、
                // 次要文字浅灰、玻璃按钮白字，全部可读；系统浅色/深色切换不再影响。
                .preferredColorScheme(.dark)
                // 分享进来的文件：包（.tendies / .tendiesx / .tendiex）
                // 和预览视频（.mp4 / .mov）。
                // 查看器分享时包在前、视频在后，系统会逐个调 onOpenURL：
                // 包到了先等 2.5 秒看视频来不来，来了就凑成一套去上传页（先按包去重），
                // 没来也去上传页（没视频也能传，封面从包里自动抠）；包同时进导入库，
                // 上传页取消了也能从导入页安装。单独一个包（从文件 App 分享）也一样。
                .onOpenURL { url in
                    Task { @MainActor in
                        let ext = url.pathExtension.lowercased()
                        let didAccess = url.startAccessingSecurityScopedResource()
                        defer { if didAccess { url.stopAccessingSecurityScopedResource() } }
                        guard let data = try? Data(contentsOf: url) else { return }
                        let fileName = url.deletingPathExtension().lastPathComponent
                        let name = fileName.isEmpty ? url.lastPathComponent : fileName
                        if ext == "mp4" || ext == "mov" {
                            state.receiveSharedVideo(data: data, name: name)
                            return
                        }
                        guard ext == "tendies" || ext == "tendiesx" || ext == "tendiex" else { return }
                        state.receiveSharedPackage(data: data, displayName: name)
                    }
                }
        }
    }
}

// Grappa 令牌函数在 GrappaHelper.m 里实现（随包编译进程序）；
// 这里只声明签名，让编译器留住这个符号，Rust 层才能靠 dlsym 找到它。
@_silgen_name("ALGetGrappaToken")
func ALGetGrappaToken(
    _ inVersion: UInt32,
    _ inDeviceType: UInt32,
    _ inProtocolVersion: UInt32,
    _ outBuf: UnsafeMutablePointer<UInt8>?,
    _ maxLen: Int,
    _ outLen: UnsafeMutablePointer<Int>?,
    _ errBuf: UnsafeMutablePointer<CChar>?,
    _ errLen: Int
) -> Int32

/// 全页背景：仓库里 App/app-background.jpg（网页上传的原图），
/// 各页根视图垫在它上面，卡片用半透明底，背景才透得出来。
/// 必须挂在 ScrollView / 页面根视图上，不能挂滚动内容里的 VStack：
/// 背景只铺满挂载视图的大小，挂内层内容上就会变成一条窄带、两边黑边。
/// 找不到图时回退深蓝渐变 + 光晕，不会闪白屏。
/// 图只解一次：static 只初始化一次，第一次用到时解开，之后各页复用同一张，
/// 不再每次 body 都重新读盘解图（切页签时主线程上不再重复解图）。
struct AppBackgroundView: View {
    /// 背景图缓存：只解一次，之后直接复用；图找不到时是 nil，走纯黑回退。
    private static let backgroundImage: UIImage? = {
        guard let url = Bundle.main.url(forResource: "app-background", withExtension: "jpg"),
              let data = try? Data(contentsOf: url) else { return nil }
        return UIImage(data: data)
    }()

    @ObservedObject private var theme = ThemeManager.shared

    var body: some View {
        if theme.themeID != .default {
            // 非默认主题：主题渐变 + 光晕（ThemeBackgroundView 里画）。
            ThemeBackgroundView()
        } else {
            // 默认主题：深蓝底 + 彩色光晕垫在下边，图案图用滤色叠在最上边。
            // 图是黑底线条，滤色时黑底透掉、线条原样显出来，不再被光晕盖成雾，
            // 图案清楚，按钮也有颜色可折射。图找不到时同一套底兜底。
            ZStack {
                LinearGradient(colors: [Color(hex: "#0C1734"), Color(hex: "#15264C")],
                               startPoint: .top, endPoint: .bottom)
                GeometryReader { geo in
                    // 光晕用径向渐变画，不用大半径模糊：iPad 横屏整屏五团 blur(85+)
                    // 每页一份、切页时两页叠着算，主线程/GPU 被拖死（build65 iPad 卡死）。
                    glow(Color(hex: "#2F6BFF8C")).position(x: 30, y: 80)
                    glow(Color(hex: "#00C2FF70")).position(x: geo.size.width - 20, y: 180)
                    glow(Color(hex: "#7A5CFF61")).position(x: 20, y: geo.size.height - 70)
                    glow(Color(hex: "#E05CFF47")).position(x: geo.size.width - 10, y: geo.size.height * 0.52)
                    glow(Color(hex: "#00C2FF40")).position(x: geo.size.width * 0.52, y: geo.size.height * 0.62)
                }
                if let image = Self.backgroundImage {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                        .opacity(0.55)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipped()
            .ignoresSafeArea()
            .allowsHitTesting(false)
        }
    }

    private func glow(_ color: Color) -> some View {
        Circle()
            .fill(RadialGradient(colors: [color, color.opacity(0)],
                                 center: .center, startRadius: 0, endRadius: 260))
            .frame(width: 520, height: 520)
    }
}

/// 进软件流程：Hello 动画 → 直接进主界面（别人不用登入）。
/// 登入入口在目录页右上角人头按钮，只给管理员（改置顶、增删）用。
private enum AppPhase {
    case hello, main
}

struct ContentView: View {
    @EnvironmentObject private var state: AppState
    @ObservedObject private var theme = ThemeManager.shared
    @StateObject private var accountStore = AccountStore()
    @State private var phase: AppPhase = .hello
    /// 有新版时这里有值，弹检查更新弹窗；没有新版是 nil。
    @State private var updateSheetRemote: RemoteVersion?
    @State private var showUpdateSheet = false
    @Environment(\.scenePhase) private var scenePhase
    /// 上次查更新没连上时记下来，回前台再试一次（只在失败后重试，弹过提示框的不再打扰）。
    @State private var lastUpdateCheckFailed = false

    var body: some View {
        ZStack {
            switch phase {
            case .hello:
                HelloView()
                    .transition(.opacity)
            case .main:
                mainTabs
            }
        }
        .task {
            // Hello 动画 3 秒，播完渐退直接进主界面（别人不用登入）。
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            withAnimation(.easeOut(duration: 0.5)) {
                phase = .main
            }
            // 进软件自动播只在这里触发一次（没手动暂停过才接着听）。
            // 不挂目录页 onAppear：之后切页、点目录按钮回页都不再自动开播。
            CatalogMusicPlayer.shared.autoplayIfNeeded()
            // 等切页动画落稳了再查更新（动画没完就弹提示框，iPad 上可能弹不出来）。
            try? await Task.sleep(nanoseconds: 600_000_000)
            // 进主界面后查一次更新：有新版就弹检查更新弹窗，点“保存或分享安装包”直接下包。
            // 没连上就记下来，回前台再试一次，不直接打扰。
            switch await UpdateChecker.checkForUpdate() {
            case .available(let remote):
                updateSheetRemote = remote
                showUpdateSheet = true
                lastUpdateCheckFailed = false
            case .upToDate:
                lastUpdateCheckFailed = false
            case .failed:
                lastUpdateCheckFailed = true
            }
        }
        .overlay {
            if showUpdateSheet, let remote = updateSheetRemote {
                CenteredUpdatePopup(remote: remote, isPresented: $showUpdateSheet)
            }
        }
        // 全 App 统一主题风格：开关、链接、进度、选中态都跟主题强调色走。
        .tint(theme.accentColor)
        .animation(.spring(response: 0.42, dampingFraction: 0.78), value: showUpdateSheet)
        .onChange(of: scenePhase) { newPhase in
            guard newPhase == .active, phase == .main, lastUpdateCheckFailed else { return }
            Task {
                switch await UpdateChecker.checkForUpdate() {
                case .available(let remote):
                    updateSheetRemote = remote
                    showUpdateSheet = true
                    lastUpdateCheckFailed = false
                case .upToDate:
                    lastUpdateCheckFailed = false
                case .failed:
                    break
                }
            }
        }
    }

    /// 底栏页签选择：点已经选中的“目录”就切换网格/列表（图标跟着换成当前模式那个），
    /// 不在目录页时点目录就切回目录页。TabView 点已选中的页签也会写一次 binding，
    /// 所以这里能收到“再点一次”。
    private var tabSelection: Binding<Int> {
        Binding(
            get: { state.selectedTab },
            set: { newValue in
                if newValue == 0 && state.selectedTab == 0 {
                    // 布局切换不带动画（同左上角切换钮，真机动画收不了尾会乱）。
                    state.cycleCatalogLayout()
                } else {
                    state.selectedTab = newValue
                }
            }
        )
    }

    private var mainTabs: some View {
        Group {
            if UIDevice.current.userInterfaceIdiom == .pad {
                // iPad：不用 TabView——系统顶栏药丸（iPadOS 18 浮动 tab bar）藏不住。
                // `.toolbar(.hidden)` 切页后会重新冒出来（已知 bug），
                // `.toolbarVisibility(.hidden)` 在 V2 真机上也证实不管用（mollyiv.dev：
                // “没有官方 API 能藏住默认 tab bar”）。而且 V2 在 iPad 上点导入/
                // 深景/状态会整 App 卡死、只有目录能点——三页进页时做的事都不会
                // 冻主线程（导入没配对文件直接返回，深景只是渐变文字动画，状态
                // 只是读个 plist），卡死只能是 TabView 编程式切页签那一步本身
                // 在 iPadOS 18 上的毛病。顶栏还在和切页卡死是同一个根因。
                // 改用自定义容器：四个页按 selectedTab 显示，没有 TabView 就没有
                // 系统顶栏、也没有 TabView 切页那步，两处一起治。底部药丸自己切页。
                // 只渲染当前选中的一页：之前四个页都留在层级里（只改透明度和可点），
                // 藏着的页也在跑东西——深景页的 TimelineView(.animation) 每秒刷 60 次、
                // 导入页的 List、状态页的内容全在后台跑，点着点着主线程就被拖死了，
                // V6 真机上深景/导入就是这么卡住的。只留选中页，藏着的页彻底拿掉，
                // 不跑动画、不跑任务。切页会重建页面（@State 会丢），但重要数据都在
                // AppState 里（包数据、包信息），重进还在。iPhone 不动，走原来的 TabView。
                ZStack(alignment: .bottom) {
                    // 不透明底：切页瞬间旧页没退干净也不透出目录卡片叠成一团。
                    AppBackgroundView()
                    Group {
                        switch state.selectedTab {
                        case 0:
                            CatalogView()
                        case 1:
                            ImportView()
                        case 2:
                            DepthView()
                        case 3:
                            StatusView()
                        default:
                            CatalogView()
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    FloatingTabPill()
                }
            } else {
                TabView(selection: tabSelection) {
                    CatalogView()
                        // 底下目录按钮只留一个图标：网格模式显示网格图标，
                        // 列表模式显示列表图标，点一下切换、图标跟着换成当前模式那个。
                        .tabItem { Label("目录", systemImage: state.catalogLayoutIcon) }
                        .tag(0)
                    ImportView()
                        .tabItem { Label("导入", systemImage: "square.and.arrow.down") }
                        .tag(1)
                    DepthView()
                        .tabItem { Label("管理", systemImage: "moon.stars") }
                        .tag(2)
                    StatusView()
                        .tabItem { Label("状态", systemImage: "info.circle") }
                        .tag(3)
                }
                // dock 不透字：系统液态玻璃太透，底下封面的下载字会透进来叠字。
                // 换最厚磨砂打底糊掉底下内容，dock 还是玻璃、字透不进来。
                .toolbarBackground(.ultraThickMaterial, for: .tabBar)
                .toolbarBackground(.visible, for: .tabBar)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .environmentObject(accountStore)
        // 小屏手机开大字体时界面会被撑大挤爆：字号封顶到标准档，
        // 布局按设计尺寸走，不随系统大字体放大。
        .dynamicTypeSize(.small ... .large)
    }
}

/// iPad 底部浮动药丸：四个字横排，选中的那段底色稍亮一点。
/// 点哪个就把 selectedTab 设成对应序号（0 目录、1 导入、2 深景、3 状态）。
private struct FloatingTabPill: View {
    @EnvironmentObject private var state: AppState
    @ObservedObject private var theme = ThemeManager.shared
    @Namespace private var pillNS

    private let labels = ["目录", "导入", "管理", "状态"]
    private let icons = ["square.grid.2x2", "square.and.arrow.down", "moon.stars", "info.circle"]

    var body: some View {
        HStack(spacing: 4) {
            ForEach(0..<labels.count, id: \.self) { index in
                Button {
                    if index == 0 && state.selectedTab == 0 {
                        // 已在目录页：点目录按钮就切换网格/列表，图标跟着换成当前模式那个。
                        // 布局切换不带动画（同左上角切换钮）。
                        state.cycleCatalogLayout()
                        } else {
                        // iPad 切页不带动画：整页切换动画会让旧页和新页叠着渲染，
                        // 目录页两百多张卡一起重算，横屏直接卡死（build65 真机）。
                        state.selectedTab = index
                        PolishHaptic.tap()
                    }
                } label: {
                    // 目录图标跟着当前布局走，其余三页图标+字，一排齐整。
                    Label(labels[index],
                          systemImage: index == 0 ? state.catalogLayoutIcon : icons[index])
                        .labelStyle(.titleAndIcon)
                }
                .font(.subheadline.weight(state.selectedTab == index ? .semibold : .regular))
                .foregroundStyle(state.selectedTab == index ? .white : .white.opacity(0.7))
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
                .background {
                    if state.selectedTab == index {
                        Capsule()
                            .fill(theme.accentGradient)
                            .shadow(color: theme.accentColor.opacity(0.35), radius: 8, y: 3)
                            .matchedGeometryEffect(id: "tabPill", in: pillNS)
                    }
                }
                .buttonStyle(PolishPressStyle())
                .contentShape(Capsule())
                .accessibilityAddTraits(state.selectedTab == index ? .isSelected : [])
            }
        }
        .padding(4)
        // 药丸底改实在：深色不透底 + 细白边，任何背景上都一眼能看清、字能读清。
        // V1 的白 0.06 在深色涂鸦底上几乎隐形；glassEffect(.clear) 在 26 上也太透，都不用了。
        .background {
            Capsule()
                .fill(Color.black.opacity(0.72))
                .overlay(Capsule().fill(theme.cardBackground(for: .dark)))
                .overlay(Capsule().stroke(Color.white.opacity(0.35), lineWidth: 1))
        }
        .padding(.bottom, 16)
    }
}

// ---- 检查更新（原 UpdateChecker.swift 并进来：新文件不进工程会编不到） ----
/// 远端 version.json 的结构（放在下载页 docs/version.json 里）。
struct RemoteVersion: Decodable {
    let tag: String
    let number: Double
    let url: String
    /// 安装器那节（可选）：安装包直链 + 构建号。
    /// 老 version.json 没有这节也能解（全是可选字段）。
    let installer: AppRelease?
    /// 镜像列表（服务器配置，挂了改这里不用发新版）；没有就用 App 内置兜底。
    let mirrors: MirrorList?
    /// 注册/登录/投稿服务器地址（服务器配置，换域名改这里不用发新版）；
    /// 没有就用 App 内置兜底。老 version.json 没有这节也能解。
    let api: [String]?
    /// 钥匙助手那节（可选）：助手包直链，换助手只改服务器配置。
    let helper: AppRelease?
    /// 目录歌曲（服务器配置，换歌改这里不用发新版）；没有就用内置歌兜底。
    let music: [MusicConfigTrack]?
    /// 下载页地址（服务器配置，换地址改这里不用发新版）；没有就用根地址兜底。
    let downloadPage: String?
    /// 版本对照表（服务器配置，支持范围变了改这里不用发新版）；没有就用内置表兜底。
    let support: [SupportRangeRow]?
    /// 教学视频（服务器配置，换视频改这里不用发新版）；没有就引导进群看。
    let tutorial: TutorialVideoConfig?
    /// 目录配置（线路/包地址/钥匙规则/管理第二线，改配置不用编 App）。
    let catalog: CatalogConfig?
    /// 音源脚本（服务器配置，换源改这里不用发新版）；没有就用内置落雪兜底。
    let musicSource: MusicSourceConfig?

    struct MirrorList: Decodable {
        let proxy: [String]?
        let cdn: [String]?
        let names: [String]?
    }

    struct AppRelease: Decodable {
        let tag: String?
        let number: Double?
        /// 未签名 IPA 直链；没有就不出下载按钮（等这一版编好再填）。
        let ipa: String?
        /// 构建号（有才显示“（构建 N）”）。
        let build: Int?
    }
}

/// 查更新的结果：有新版 / 已是最新 / 没连上（几条线路都拉不到 version.json）。
enum UpdateCheckResult {
    case available(RemoteVersion)
    case upToDate
    case failed
}

enum UpdateChecker {
    /// 下载页上的 version.json 地址。
    static let versionURL = URL(string: "https://zylovehh.github.io/win97/version.json")!
    /// 点“去下载”跳去的下载页。
    static var downloadPageURL: URL { URL(string: MirrorConfig.downloadPage) ?? URL(string: MirrorConfig.fallbackDownloadPage)! }
    /// version.json 的几个地址（多镜像，按地区排，见 MirrorRoutes）：
    /// 国内优先走代理镜像，国外优先走下载页直链和原站，一条通了就行。
    /// 下载页直链（GitHub Pages）国外放最前面、国内放最后面。
    static var versionURLs: [String] {
        var urls = MirrorRoutes.repoFileURLs(slug: "zylovehh/win97", branch: "main", path: "docs/version.json")
            .map(\.absoluteString)
        let page = "https://zylovehh.github.io/win97/version.json"
        if MirrorRoutes.prefersCNMirror {
            urls.append(page)
        } else {
            urls.insert(page, at: 0)
        }
        return urls
    }

    /// 从 BuildInfo.tag（比如 "V1.5 正式版"、"V2.9.1"、"V3.1.9.2"）里抠出版本号数字。
    /// 按段解析：主 + 次/10 + 补丁/1000 + 第四段/10000
    /// （"V2.9"→2.9、"V2.9.1"→2.901、"V3.1.9.2"→3.1092），
    /// Double("2.9.1") 是 nil，不能直接转。
    /// 第四段不能丢：丢了 V3.1.9.1 本地只算 3.109，和远端 3.1092
    /// 转整数码同码，查更新会误判已是最新（2026-12-26 实锤）。
    static func localVersionNumber() -> Double {
        let tag = BuildInfo.tag
        // 找 "V" 后面的数字，一直读到空格或非数字/点为止。
        guard let vRange = tag.range(of: "V") else { return 0 }
        var numStr = ""
        for ch in tag[vRange.upperBound...] {
            if ch.isNumber || ch == "." {
                numStr.append(ch)
            } else {
                break
            }
        }
        let parts = numStr.split(separator: ".").compactMap { Double($0) }
        guard let major = parts.first else { return 0 }
        let minor = parts.count > 1 ? parts[1] : 0
        let patch = parts.count > 2 ? parts[2] : 0
        let sub = parts.count > 3 ? parts[3] : 0
        return major + minor / 10 + patch / 1000 + sub / 10000
    }

    /// 版本号转整数码：2.902→29020，3.1092→31092。Double 直接比会出浮点误差
    /// （本地 2 + 9/10 + 2/1000 算出来是 2.9019999999999997，比表里的
    /// 2.902 小一个最小单位，目录门会把 V2.9.2 自己拦在外面），先 round
    /// 再比整数码就没这个毛病。乘 10000 是为了第四段不丢：
    /// 乘 1000 时 3.1091 和 3.1092 同码 3109，四段版查不到更新。
    static func versionCode(_ number: Double) -> Int { Int(round(number * 10000)) }

    /// 版本号转显示串：2.902→"2.9.2"，2.9→"2.9"，3.1092→"3.1.9.2"。
    /// 走整数码拆段，不用浮点减法（2.902 - 2.9 = 0.0019999…，截断会得 1）。
    static func versionString(_ number: Double) -> String {
        let code = versionCode(number)
        let major = code / 10000
        let minor = (code % 10000) / 1000
        let patch = (code % 1000) / 10
        let sub = code % 10
        if sub != 0 { return "\(major).\(minor).\(patch).\(sub)" }
        if patch == 0 { return "\(major).\(minor)" }
        return "\(major).\(minor).\(patch)"
    }

    /// 拉 version.json，比版本号。几条线路都拉不到就报 failed（调用方决定要不要提示）。
    /// 多线并行拉、按 number 取最高那份：CDN 缓存刷新有先有后，串行
    /// 第一条成功就认会拿到旧缓存判已是最新（jsDelivr 对 ?ts= 查询串
    /// 不敏感、仍回旧文件，2026-12-26 实锤）。单线 5 秒超时，死线
    /// 快速放弃不拖住；时间戳破缓存照旧带。取最高那份存服务器配置。
    /// 查更新节流：10 分钟内拉过直接用上次结果，多处同时触发只拉一趟。
    /// 手动检查 force 绕过节流。状态页来回切不再多线全拉。
    private static var lastRemoteVersion: RemoteVersion?
    private static var lastRemoteVersionAt: Date?
    private static var remoteVersionTask: Task<RemoteVersion?, Never>?

    static func fetchRemoteVersion(force: Bool = false) async -> RemoteVersion? {
        if !force, let lastRemoteVersion, let lastRemoteVersionAt,
           Date().timeIntervalSince(lastRemoteVersionAt) < 600 {
            return lastRemoteVersion
        }
        if let remoteVersionTask {
            return await remoteVersionTask.value
        }
        let task = Task { await fetchRemoteVersionImpl() }
        remoteVersionTask = task
        let result = await task.value
        remoteVersionTask = nil
        if let result {
            lastRemoteVersion = result
            lastRemoteVersionAt = Date()
        }
        return result
    }

    private static func fetchRemoteVersionImpl() async -> RemoteVersion? {
        let urls: [URL] = versionURLs.compactMap { urlString in
            guard var components = URLComponents(string: urlString) else { return nil }
            components.queryItems = [URLQueryItem(name: "ts", value: String(Int(Date().timeIntervalSince1970)))]
            return components.url
        }
        let best = await withTaskGroup(of: RemoteVersion?.self) { group in
            for url in urls {
                group.addTask {
                    var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
                    request.timeoutInterval = 5
                    guard let (data, _) = try? await URLSession.shared.data(for: request) else { return nil }
                    return try? JSONDecoder().decode(RemoteVersion.self, from: data)
                }
            }
            var best: RemoteVersion?
            for await remote in group {
                guard let remote else { continue }
                // 同 number 取舍：先认带 musicSource 节的那份（只改音源
                // 不升 number 时别被旧镜像盖掉），再比 cdn 条数。
                let sameNumber = best != nil
                    && versionCode(remote.number) == versionCode(best!.number)
                let winsOnMusicSource = sameNumber
                    && remote.musicSource != nil && best!.musicSource == nil
                let winsOnCDN = sameNumber
                    && (remote.musicSource != nil) == (best!.musicSource != nil)
                    && (remote.mirrors?.cdn?.count ?? 0) > (best!.mirrors?.cdn?.count ?? 0)
                if best == nil || versionCode(remote.number) > versionCode(best!.number)
                    || winsOnMusicSource || winsOnCDN {
                    best = remote
                }
            }
            return best
        }
        if let best {
            MirrorConfig.save(proxy: best.mirrors?.proxy, cdn: best.mirrors?.cdn, names: best.mirrors?.names, api: best.api, music: best.music, downloadPage: best.downloadPage, support: best.support, tutorial: best.tutorial, catalog: best.catalog, musicSource: best.musicSource)
        }
        return best
    }

    static func checkForUpdate(force: Bool = false) async -> UpdateCheckResult {
        let local = localVersionNumber()
        guard let remote = await fetchRemoteVersion(force: force) else { return .failed }
        // 整数码比较：Double 直接比有浮点误差（V2.9.2 的本地
        // 2.9019999… < 远端 2.902，会误报有新版）。
        if UpdateChecker.versionCode(remote.number) > UpdateChecker.versionCode(local) {
            return .available(remote)
        }
        return .upToDate
    }
}

/// 检查更新弹窗（自家样式）：当前/最新两行卡片 + “保存或分享安装包”大按钮，
/// 像系统弹窗那样居中显示（不是从底部滑上来的 sheet）。
/// 旧的 alert 退役：有新版不再弹“去下载”跳下载页，改成在这张弹窗里
/// 直接把未签名 IPA 下到手机里、再弹分享去签名工具装（2026-11-17 定过的待加功能）。
struct CenteredUpdatePopup: View {
    let remote: RemoteVersion
    @Binding var isPresented: Bool

    var body: some View {
        ZStack {
            Color.black.opacity(0.5)
                .ignoresSafeArea()
                .onTapGesture { isPresented = false }
            UpdateSheet(remote: remote, onClose: { isPresented = false })
                .frame(maxWidth: 420, maxHeight: 560)
                .clipShape(RoundedRectangle(cornerRadius: 24))
                .overlay(RoundedRectangle(cornerRadius: 24).stroke(.white.opacity(0.18), lineWidth: 1))
                .shadow(color: .black.opacity(0.5), radius: 28, y: 12)
                .padding(.horizontal, 32)
                .transition(.scale(scale: 0.92).combined(with: .opacity))
        }
        .ignoresSafeArea()
    }
}

struct UpdateSheet: View {
    @State private var remote: RemoteVersion
    /// 点“关闭”时调（居中弹窗里 dismiss 不管用，得靠这个关）。
    let onClose: () -> Void
    /// 下好的 IPA 文件（下完才有值，有了就弹分享）。
    @State private var downloadedIPA: URL?
    @State private var downloading = false
    @State private var downloadError: String?

    init(remote: RemoteVersion, onClose: @escaping () -> Void) {
        _remote = State(initialValue: remote)
        self.onClose = onClose
    }

    /// 最新版本那行：“壁纸匣 V2.9.5”，有构建号再加“（构建 2）”。
    private var latestVersionText: String {
        var text = "壁纸匣 \(remote.tag)"
        if let build = remote.installer?.build {
            text += "（构建 \(build)）"
        }
        return text
    }

    /// 安装包直链（version.json 里 installer.ipa）；没有就下不了。
    private var ipaURL: URL? {
        guard let ipa = remote.installer?.ipa, let url = URL(string: ipa) else { return nil }
        return url
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    Text("检查更新").font(.headline)
                    Spacer()
                    Button("关闭") { onClose() }
                        .font(.subheadline).foregroundStyle(.secondary)
                }
                // 版本卡：当前 / 最新两行。
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("当前版本").foregroundStyle(.secondary)
                        Spacer()
                        Text("壁纸匣 \(BuildInfo.tag)")
                    }
                    Divider().background(.white.opacity(0.1))
                    HStack {
                        Text("最新版本").foregroundStyle(.secondary)
                        Spacer()
                        Text(latestVersionText)
                    }
                }
                .padding()
                .polishCard()
                // 保存或分享安装包：按钮只包着字，不拉满宽，居中放。
                HStack {
                    Spacer()
                    Button {
                        Task { await downloadAndShare() }
                    } label: {
                        Label(downloading ? "正在下载…" : "保存或分享安装包",
                              systemImage: "square.and.arrow.up")
                    }
                    .buttonStyle(GlassButtonStyle())
                    .disabled(downloading || ipaURL == nil)
                    Spacer()
                }
                if ipaURL == nil {
                    Text("安装包链接还没发布，等这一版编好再来。")
                        .font(.caption).foregroundStyle(.secondary)
                } else {
                    Text("下的是未签名 IPA，保存或分享到签名工具里，签好再装。")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if let downloadError {
                    Text(downloadError).font(.caption).foregroundStyle(.red)
                }
            }
            .padding()
        }
        .background(AppBackgroundView())
        .sheet(isPresented: Binding(
            get: { downloadedIPA != nil },
            set: { if !$0 { downloadedIPA = nil } }
        )) {
            if let file = downloadedIPA {
                UpdateShareSheet(fileURL: file)
            }
        }
    }

    /// 按 version.json 里的安装包直链把未签名 IPA 下到手机本地，
    /// 下完弹系统分享（保存或分享到签名工具里）。
    private func downloadAndShare() async {
        guard let url = ipaURL else { return }
        downloading = true
        downloadError = nil
        defer { downloading = false }
        let fileName = url.lastPathComponent
        // 按服务器配置里的包地址拆镜像列表逐条试，配置换地址/镜像都不用发新版。
        var urls = MirrorRoutes.mirrorURLs(for: url.absoluteString)
        for extra in MirrorRoutes.repoFileURLs(slug: "zylovehh/win97", branch: "main", path: "docs/\(fileName)")
        where !urls.contains(extra) { urls.append(extra) }
        if !urls.contains(url) { urls.insert(url, at: 0) }
        var lastError: Error?
        for candidate in await MirrorRoutes.fastestFirst(urls) {
            do {
                var request = URLRequest(url: candidate)
                request.timeoutInterval = 60
                let (data, response) = try await URLSession.shared.data(for: request)
                guard (response as? HTTPURLResponse)?.statusCode == 200, data.count > 100_000 else { continue }
                let dest = FileManager.default.temporaryDirectory
                    .appendingPathComponent("Win97-\(remote.tag)-unsigned.ipa")
                try data.write(to: dest, options: .atomic)
                downloadedIPA = dest
                return
            } catch { lastError = error }
        }
        downloadError = "安装包没下下来：\(lastError?.localizedDescription ?? "所有线路都不可用")，稍后再试。"
    }
}

/// 系统分享（UIActivityViewController；iPad 上锚在主窗口中央，免得没锚点闪退）。
private struct UpdateShareSheet: UIViewControllerRepresentable {
    let fileURL: URL

    func makeUIViewController(context: Context) -> UIActivityViewController {
        let controller = UIActivityViewController(activityItems: [fileURL], applicationActivities: nil)
        if let popover = controller.popoverPresentationController {
            let keyWindow = UIApplication.shared.connectedScenes
                .compactMap { $0 as? UIWindowScene }
                .flatMap { $0.windows }
                .first { $0.isKeyWindow }
            if let window = keyWindow {
                popover.sourceView = window.rootViewController?.view
                popover.sourceRect = CGRect(x: window.bounds.midX, y: window.bounds.midY, width: 0, height: 0)
                popover.permittedArrowDirections = []
            }
        }
        return controller
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}
