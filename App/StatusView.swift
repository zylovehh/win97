// StatusView.swift
// 状态：卡片点进二级页看详情（回环 VPN、配对记录、已安装记录、诊断日志），主页面只做菜单。

import SwiftUI
import UIKit

/// 液态透明按钮样式：iOS 26+ 用透明系统玻璃，低版本回退半透明白胶囊。
struct GlassButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.subheadline.weight(.semibold))
            // #02：玻璃胶囊是透明的，字色不写死就是系统默认色，浅色模式下黑字
            // 在黑底上看不见（QQ 群“加入 QQ 群”按钮就是这么糊住的）。写死白字。
            .foregroundStyle(.white)
            .padding(.horizontal, 20)
            .frame(minHeight: 44)
            // 真液态玻璃：清透折射 + 边缘亮弧；按钮在二级页滚动里，
            // 不挂拖动手势，挂了会吃掉上滑。
            .liquidGlassButton(Capsule(), interactive: false)
            // 点动特效：点下缩一点、松开弹簧弹回，跟底部 dock 栏的点动一样。
            .scaleEffect(configuration.isPressed ? 0.97 : 1.0)
            .animation(.spring(response: 0.35, dampingFraction: 0.55), value: configuration.isPressed)
            .opacity(configuration.isPressed ? 0.85 : 1.0)
    }
}

/// 流光渐变文字：彩虹色从左往右流动循环（原来 QQ 群条那套效果）。
/// 色序首尾是同一个青色、渐变正好跨一个字宽，phase 从 1 回到 0 时颜色完全接上，没有跳变。
struct FlowingGradientText: View {
    let text: String

    var body: some View {
        // 静态渐变字，不跑 TimelineView 常驻动画：管理/状态页各一份 60fps
        // 重绘，iPad 横屏切页时叠加目录重算会拖死主线程（build65 卡死）。
        Text(text)
            .font(.subheadline.weight(.light))
            .foregroundStyle(
                LinearGradient(colors: ThemeManager.shared.flowingColors,
                               startPoint: .leading, endPoint: .trailing))
    }
}

/// QQ 群条：左边蓝色企鹅图标 + 紧贴着的“壁纸交流群”流光字，点整条都进群。
struct QQGroupBar: View {
    @Environment(\.openURL) private var openURL

    var body: some View {
        HStack(spacing: 10) {
        Button {
            if let url = URL(string: "mqqapi://card/show_pslcard?src_type=internal&version=1&uin=153226955&card_type=group&source=qrcode") {
                openURL(url)
            }
        } label: {
            HStack(spacing: 8) {
                Image("QqPenguinBlue")
                    .resizable()
                    .scaledToFit()
                    .frame(width: 28, height: 28)
                FlowingGradientText(text: "壁纸交流群")
            }
            // 与下载地址按钮同等大小：等宽平分一行、等高 44，图标同为 28。
            .frame(maxWidth: .infinity)
            .frame(height: 44)
            .polishCard(cornerRadius: 12)
        }
        .buttonStyle(PolishPressStyle())
        Button {
            openURL(UpdateChecker.downloadPageURL)
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "arrow.down.circle")
                    .font(.system(size: 24))
                    .frame(width: 28, height: 28)
                FlowingGradientText(text: "下载地址")
            }
            .frame(maxWidth: .infinity)
            .frame(height: 44)
            .polishCard(cornerRadius: 12)
        }
        .buttonStyle(PolishPressStyle())
        }
    }
}

struct StatusView: View {
    @EnvironmentObject private var state: AppState
    @Environment(\.openURL) private var openURL
    /// 主题（V2.9）：主题卡副标题要跟着当前主题名变。
    @ObservedObject private var theme = ThemeManager.shared
    // 内置 VPN 实例放主页面持有，二级页只观察，避免每次进二级页重建导致状态不对。
    @StateObject private var vpn = VPNManager()
    @State private var host = "10.7.0.1"
    @State private var portText = "62078"
    /// 手动查更新：有新版时这里有值，弹检查更新弹窗。
    @State private var updateSheetRemote: RemoteVersion?
    @State private var showUpdateSheet = false
    /// 查完没新版时显示“已经是最新版了。”。
    @State private var updateCheckMessage: String?
    // QQ 卡渐变文字：细体，从左往右流动循环。
    /// 导入令牌卡片副标题：进状态页和从二级页回来时刷新。
    @State private var tokenStored = false
    /// 下载令牌助手：下载中标记和结果提示。
    @State private var helperDownloading = false
    @State private var helperMessage: String?
    @State private var checkingUpdate = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 10) {
                    // 作者入口：圆形头像 + 名字，点进去是作者页（抖音主页）。
                    NavigationLink(destination: AuthorPage()) {
                        HStack {
                            Image("AuthorAvatar")
                                .resizable()
                                .scaledToFill()
                                .frame(width: 44, height: 44)
                                .clipShape(Circle())
                            VStack(alignment: .leading, spacing: 4) {
                                Text("作者").font(.headline)
                                Text("王炸奓").font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Image(systemName: "chevron.right").foregroundStyle(.secondary).font(.caption)
                        }
                        .padding(12)
                        .polishCard()
                    }
                    .buttonStyle(PolishPressStyle())
                    NavigationLink(destination: RouteStatusPage()) {
                        HStack {
                            PolishIconBadge(systemName: "antenna.radiowaves.left.and.right")
                            VStack(alignment: .leading, spacing: 4) {
                                Text("线路测速").font(.headline)
                                Text("看各线路快慢，自己选优先").font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Image(systemName: "chevron.right").foregroundStyle(.secondary).font(.caption)
                        }
                        .padding(12)
                        .polishCard()
                    }
                    .buttonStyle(PolishPressStyle())
                    NavigationLink(destination: StatusVPNPage(vpn: vpn, host: $host, portText: $portText)) {
                        HStack {
                            PolishIconBadge(systemName: "network")
                            VStack(alignment: .leading, spacing: 4) {
                                Text("回环 VPN").font(.headline)
                                Text("内置 VPN 开关与回环连通检查").font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Image(systemName: "chevron.right").foregroundStyle(.secondary).font(.caption)
                        }
                        .padding(12)
                        .polishCard()
                    }
                    .buttonStyle(PolishPressStyle())
                    NavigationLink(destination: StatusPairingPage()) {
                        HStack {
                            PolishIconBadge(systemName: "key")
                            VStack(alignment: .leading, spacing: 4) {
                                Text("配对记录").font(.headline)
                                Text(state.pairingLoaded ? "已导入" : "未导入").font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Image(systemName: "chevron.right").foregroundStyle(.secondary).font(.caption)
                        }
                        .padding(12)
                        .polishCard()
                    }
                    .buttonStyle(PolishPressStyle())
                    // 导入令牌：状态页入口，装包时优先用导入令牌写容器目录。
                    NavigationLink(destination: StatusTokenPage()) {
                        HStack {
                            PolishIconBadge(systemName: "square.and.arrow.down.on.square")
                            VStack(alignment: .leading, spacing: 4) {
                                Text("导入令牌").font(.headline)
                                Text(tokenStored ? "已存令牌，装包时优先用" : "未导入").font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Image(systemName: "chevron.right").foregroundStyle(.secondary).font(.caption)
                        }
                        .padding(12)
                        .polishCard()
                    }
                    .buttonStyle(PolishPressStyle())
                    // 下载令牌助手：一键下助手包，弹分享用签名软件安装（证书包名签）。
                    Button {
                        downloadHelper()
                    } label: {
                        HStack {
                            PolishIconBadge(systemName: "arrow.down.app")
                            VStack(alignment: .leading, spacing: 4) {
                                Text("下载令牌助手").font(.headline)
                                Text(helperMessage ?? "下好弹分享，用签名软件改证书包名安装").font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            if helperDownloading {
                                ProgressView()
                            } else {
                                Image(systemName: "square.and.arrow.up").foregroundStyle(.secondary).font(.caption)
                            }
                        }
                        .padding(12)
                        .polishCard()
                    }
                    .buttonStyle(PolishPressStyle())
                    .disabled(helperDownloading)
                    NavigationLink(destination: StatusHistoryPage()) {
                        HStack {
                            PolishIconBadge(systemName: "archivebox")
                            VStack(alignment: .leading, spacing: 4) {
                                Text("已安装记录").font(.headline)
                                Text(state.installHistory.isEmpty ? "还没有成功安装的记录" : "共 \(state.installHistory.count) 条").font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Image(systemName: "chevron.right").foregroundStyle(.secondary).font(.caption)
                        }
                        .padding(12)
                        .polishCard()
                    }
                    .buttonStyle(PolishPressStyle())
                    // 主题（V2.9）：调色板卡片，副标题显示当前主题名，点进主题设置页。
                    NavigationLink(destination: ThemeSettingsView()) {
                        HStack {
                            PolishIconBadge(systemName: "paintpalette")
                            VStack(alignment: .leading, spacing: 4) {
                                Text("主题").font(.headline)
                                Text("当前：\(theme.themeID.displayName)").font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Image(systemName: "chevron.right").foregroundStyle(.secondary).font(.caption)
                        }
                        .padding(12)
                        .polishCard()
                    }
                    .buttonStyle(PolishPressStyle())
                    // 导出已装壁纸已搬到管理页，这里不再放入口。
                    NavigationLink(destination: StatusLogPage()) {
                        HStack {
                            PolishIconBadge(systemName: "doc.text.magnifyingglass")
                            VStack(alignment: .leading, spacing: 4) {
                                Text("应用失败异常诊断日志").font(.headline)
                                Text("查看和导出最近的安装记录").font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Image(systemName: "chevron.right").foregroundStyle(.secondary).font(.caption)
                        }
                        .padding(12)
                        .polishCard()
                    }
                    .buttonStyle(PolishPressStyle())
                    // QQ 群：蓝色企鹅图标 + “壁纸交流群”流光字，点整条都进群。
                    QQGroupBar()
                    Text("说明：本 App 不含广告、不含会员与解锁逻辑；配对记录文件只存在 App 沙盒内，不会发给任何人。")
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    // 说明最底下：App 版本号，跟目录页角标同一个来源，改版号只改一处。
                    Text("版本：\(AppBuild.tag)")
                        .font(.caption).foregroundStyle(.secondary)
                        .textSelection(.enabled)
                    // 手动查更新：点一下拉 version.json，有新版弹更新弹窗、
                    // 没新版就地显示“已经是最新版了。”、没连上显示“没连上，稍后再试。”。
                    Button {
                        checkingUpdate = true
                        Task {
                            defer { checkingUpdate = false }
                            switch await UpdateChecker.checkForUpdate(force: true) {
                            case .available(let remote):
                                updateCheckMessage = nil
                                updateSheetRemote = remote
                                showUpdateSheet = true
                            case .upToDate:
                                updateCheckMessage = "已经是最新版了。"
                            case .failed:
                                updateCheckMessage = "没连上，稍后再试。"
                            }
                        }
                    } label: {
                        HStack(spacing: 8) {
                            if checkingUpdate { ProgressView().tint(.white).controlSize(.small) }
                            Text(checkingUpdate ? "正在检查…" : "检查更新")
                        }
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 20).padding(.vertical, 10)
                            .background(Capsule().fill(.white.opacity(0.06)))
                    }
                    .buttonStyle(PolishPressStyle())
                    if let updateCheckMessage {
                        Text(updateCheckMessage)
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                .padding()
                .frame(maxWidth: UIDevice.current.userInterfaceIdiom == .pad ? 760 : .infinity)
                .frame(maxWidth: .infinity)
                .navigationTitle("状态")
                .onAppear {
                    Task {
                        _ = await UpdateChecker.fetchRemoteVersion()
                    }
                    state.refreshPairingStatus()
                    tokenStored = UniversalChannel.importedToken != nil
                    // 进状态页不再自动连内置 VPN：需要时去“回环 VPN”页手动点“开启内置 VPN”。
                }
            }
            .background(AppBackgroundView())
            .overlay {
                if showUpdateSheet, let remote = updateSheetRemote {
                    CenteredUpdatePopup(remote: remote, isPresented: $showUpdateSheet)
                }
            }
        }
    }

    /// 下载令牌助手包到临时目录，弹系统分享，用签名软件打开安装。
    /// 地址走国内镜像，跟下载页同一条路。
    private func downloadHelper() {
        guard !helperDownloading else { return }
        helperDownloading = true
        helperMessage = "正在下载…"
        Task {
            defer { helperDownloading = false }
            // 先拉服务器配置：助手包地址和镜像列表都以服务器为准，拉不到走内置兜底。
            var urls: [URL] = []
            if let remote = await UpdateChecker.fetchRemoteVersion(),
               let ipa = remote.helper?.ipa {
                urls = MirrorRoutes.mirrorURLs(for: ipa)
            }
            for extra in MirrorRoutes.repoFileURLs(slug: "zylovehh/win97", branch: "main", path: "docs/TokenHelper-unsigned.ipa")
            where !urls.contains(extra) { urls.append(extra) }
            var data: Data?
            for url in await MirrorRoutes.fastestFirst(urls) {
                if let (d, r) = try? await URLSession.shared.data(from: url),
                   (r as? HTTPURLResponse)?.statusCode == 200, d.count > 100000 { data = d; break }
            }
            do {
                guard let data else { throw URLError(.badServerResponse) }
                let file = FileManager.default.temporaryDirectory.appendingPathComponent("TokenHelper-unsigned.ipa")
                try data.write(to: file, options: .atomic)
                helperMessage = "下好了，选签名软件打开安装（改证书包名）。"
                let sheet = UIActivityViewController(activityItems: [file], applicationActivities: nil)
                UIApplication.shared.connectedScenes
                    .compactMap { $0 as? UIWindowScene }
                    .flatMap { $0.windows }
                    .first { $0.isKeyWindow }?
                    .rootViewController?
                    .present(sheet, animated: true)
            } catch {
                helperMessage = "下载失败，检查网络再试。"
            }
        }
    }
}

private struct StatusVPNPage: View {
    @EnvironmentObject private var state: AppState
    @ObservedObject var vpn: VPNManager
    @Binding var host: String
    @Binding var portText: String
    @State private var vpnResult = ""
    @State private var checking = false
    // 配对操作从配对记录页移过来：先连通 VPN 才能配对，放一页顺手。
    @ObservedObject private var pairingHost = PairingHost.shared
    @State private var generating = false
    @State private var generateResult = ""
    @State private var pairingCheckResult = ""
    @State private var pairingChecking = false

    var body: some View {
        // 背景单独铺满整屏垫最下层，内容在上边滚，内容短也不缩成一小块。
        ZStack {
            AppBackgroundView()
            ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                // 卡片 1：内置 VPN
                VStack(alignment: .leading, spacing: 12) {
                    Text("内置 VPN").font(.headline)
                    Text(vpn.statusText).font(.caption).foregroundStyle(.secondary)
                    Text("第一次开启会弹系统提示，点“允许”。内置 VPN 只连本机（10.7.0.1），流量不出手机。开起来后，下面的检查和配对就能直接用。")
                        .font(.caption)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                    if vpn.isConnected {
                        Button { vpn.stop() } label: {
                            Text("关闭内置 VPN").frame(maxWidth: .infinity)
                        }.buttonStyle(GlassButtonStyle())
                    } else {
                        Button { Task { await vpn.start() } } label: {
                            Text("开启内置 VPN").frame(maxWidth: .infinity)
                        }.buttonStyle(GlassButtonStyle())
                    }
                    if !vpn.lastError.isEmpty {
                        Text(vpn.lastError).font(.caption).foregroundStyle(.red)
                            .fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled)
                    }
                }
                .padding(12)
                .polishCard()
                // 卡片：旧格式壁纸包自动转换
                VStack(alignment: .leading, spacing: 12) {
                    Text("旧格式壁纸包自动转换").font(.headline)
                    Toggle("旧格式壁纸包自动转换", isOn: $state.autoConvertOldFormat)
                        .font(.subheadline)
                    Text("打开时，旧格式（WWDC22 布局）包在 iOS 27 上装之前会转成新格式、并按这台手机的屏幕放大；每个包第一次装时会问你转还是按原样，答案会记住。关掉后，一律按原样装、不转换。iOS 26 能直接读旧包，不用转、也不会弹询问。")
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(12)
                .polishCard()
                // 卡片 2：回环 VPN 连通
                VStack(alignment: .leading, spacing: 12) {
                    Text("回环 VPN 连通").font(.headline)
                    HStack(spacing: 10) {
                        TextField("管家地址", text: $host)
                            .padding(.horizontal, 12).padding(.vertical, 10)
                            .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
                        TextField("端口", text: $portText)
                            .keyboardType(.numberPad).frame(width: 90)
                            .padding(.horizontal, 12).padding(.vertical, 10)
                            .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
                    }
                    Button { Task { await check() } } label: {
                        Text("检查").frame(maxWidth: .infinity)
                    }.buttonStyle(GlassButtonStyle())
                    if checking {
                        ProgressView().frame(maxWidth: .infinity, alignment: .center)
                    }
                    if !vpnResult.isEmpty {
                        Text(vpnResult).font(.caption)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(12)
                .polishCard()
                // 卡片 3：配对
                VStack(alignment: .leading, spacing: 12) {
                    Text("配对").font(.headline)
                    // 两个配对按钮并排、等宽，排版对齐。
                    HStack(spacing: 12) {
                        Button {
                            Task { await generate() }
                        } label: {
                            Text("生成配对文件").frame(maxWidth: .infinity)
                        }
                        .disabled(generating)
                        Button {
                            Task { await checkPairing() }
                        } label: {
                            Text("检查配对状态").frame(maxWidth: .infinity)
                        }
                        .disabled(pairingChecking)
                    }.buttonStyle(GlassButtonStyle())
                    if generating || pairingChecking {
                        ProgressView().frame(maxWidth: .infinity, alignment: .center)
                    }
                    if pairingHost.running {
                        Button { pairingHost.softCancel() } label: {
                            Text("取消").frame(maxWidth: .infinity)
                        }.buttonStyle(GlassButtonStyle())
                    }
                    if let pin = pairingHost.pairingPIN {
                        Text("配对 PIN：\(pin)")
                            .font(.title2.bold())
                            .fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled)
                        Text("去“设置 › 隐私与安全 › 开发者模式 › 与壁纸匣配对”输入上面这串数字。")
                            .font(.caption)
                            .fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled)
                    }
                    if !pairingHost.pairingStatus.isEmpty && pairingHost.pairingStatus != "未开始" {
                        Text(pairingHost.pairingStatus).font(.caption)
                            .fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled)
                    }
                    if !generateResult.isEmpty {
                        Text(generateResult).font(.caption)
                            .fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled)
                    }
                    if !pairingCheckResult.isEmpty {
                        Text(pairingCheckResult).font(.caption)
                            .fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled)
                    }
                }
                .padding(12)
                .polishCard()
            }
            .padding()
            .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .navigationTitle("回环 VPN")
    }

    private func check() async {
        checking = true
        defer { checking = false }
        let port = UInt16(portText) ?? 62078
        let ok = await state.checkVPN(host: host, port: port)
        vpnResult = ok ? "通：管家地址可达。" : "不通：请先确认回环 VPN 已安装并连接。"
    }

    /// 生成配对文件：先复用检查按钮的 VPN 连通逻辑，没连 VPN 就不配对；
    /// 连通才启动本机配对主机（后台等握手），不自动跳设置。
    /// PIN 出现后显示在本页，用户自己去“设置 › 隐私与安全 › 开发者模式”，
    /// 点“与壁纸匣配对”输 PIN。成功刷新状态，失败报真实原因。
    private func generate() async {
        guard !generating else { return }
        generating = true
        generateResult = "正在检查回环 VPN…"
        let port = UInt16(portText) ?? 62078
        let vpnOK = await state.checkVPN(host: host, port: port)
        guard vpnOK else {
            generating = false
            generateResult = "没连上回环 VPN：请先在上面开启内置 VPN，或连上 LocalDevVPN，再点生成。"
            return
        }
        generateResult = "正在启动本机配对…PIN 出现后按提示去设置里输。"
        Task {
            do {
                _ = try await pairingHost.startAndWait()
                state.refreshPairingStatus()
                generateResult = "生成成功：配对文件已存好，可以去安装了。"
            } catch {
                generateResult = "生成失败：\(error.localizedDescription)"
            }
            generating = false
        }
    }

    /// 检查配对状态：用配对文件实打实连一次管家服务找容器，
    /// 只读不写。通说明配对本身没问题，安装失败就不是配对的事。
    private func checkPairing() async {
        guard !pairingChecking else { return }
        pairingChecking = true
        defer { pairingChecking = false }
        guard state.hasPairingFile else {
            pairingCheckResult = "没有配对记录文件：先点“生成配对文件”或导入一个。"
            return
        }
        do {
            _ = try await AirliftInstaller.checkPairing(
                pairingPath: state.pairingFileURL.path, targetHost: host)
            pairingCheckResult = "配对有效：能连上管家服务并找到 PosterBoard 容器。"
        } catch {
            pairingCheckResult = "配对无效：\(error.localizedDescription)"
        }
    }
}

struct StatusPairingPage: View {
    @EnvironmentObject private var state: AppState
    @Environment(\.openURL) private var openURL
    @State private var showPairingPicker = false

    var body: some View {
        // 背景单独铺满整屏垫最下层：这页内容又短又窄，背景挂滚动容器上
        // 会跟着内容缩成一小块、不全屏。内容在背景上边滚。
        ZStack {
            AppBackgroundView()
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 10) {
                            PolishIconBadge(systemName: "key")
                            Text(state.pairingLoaded ? "已导入" : "未导入")
                                .font(.headline)
                            Spacer()
                            Image(systemName: state.pairingLoaded ? "checkmark.circle.fill" : "exclamationmark.circle")
                                .foregroundStyle(state.pairingLoaded ? .green : .orange)
                        }
                        Text(state.pairingDescription).font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .polishCard()
                    HStack(spacing: 12) {
                        Button { showPairingPicker = true } label: {
                            Text("导入配对记录文件").frame(maxWidth: .infinity)
                        }
                        Button { state.removePairingFile() } label: {
                            Text("删除").frame(maxWidth: .infinity)
                        }
                    }.buttonStyle(GlassButtonStyle())
                    Button {
                        if let url = URL(string: "https://apps.apple.com/us/app/localdevvpn/id6755608044") {
                            openURL(url)
                        }
                    } label: {
                        Text("下载 LocalDevVPN").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(GlassButtonStyle())
                }
                .padding()
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .navigationTitle("配对记录")
        .sheet(isPresented: $showPairingPicker) {
            DocumentPicker(contentTypes: [.propertyList]) { url in
                showPairingPicker = false
                Task { @MainActor in
                    state.importPairingFile(from: url)
                }
            }
        }
    }
}

/// 导入令牌页：粘贴令牌助手复制来的令牌，存好后装包时优先用。
/// 支持合并格式（每行一条 container=/media=/fid=/library=，粘贴一次四条全导入）
/// 和旧格式（单个原始令牌串，当容器路令牌存）。
struct StatusTokenPage: View {
    @State private var tokenText = ""
    @State private var message = ""
    @State private var presence: (container: Bool, media: Bool, fid: Bool, library: Bool) = (false, false, false, false)

    var body: some View {
        // 背景单独铺满整屏垫最下层，内容在上边滚，内容短也不缩成一小块。
        ZStack {
            AppBackgroundView()
            ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 12) {
                    Text("怎么拿令牌").font(.headline)
                    Text("打开「令牌助手」App → 点「拿令牌」→ 点「复制」，回到这里点「从剪贴板粘贴」再「保存」。粘贴一次，四条令牌全导入、分开存。装包时优先用容器路令牌写容器目录，没生效依次退照片路、索引路的令牌；全失效或没导入时，自动走原有领权。")
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(12)
                .polishCard()

                VStack(alignment: .leading, spacing: 12) {
                    Text("令牌").font(.headline)
                    VStack(alignment: .leading, spacing: 6) {
                        Text("容器路：\(presence.container ? "已存（装包优先用）" : "没有")")
                        Text("照片路：\(presence.media ? "已存（后备）" : "没有")")
                        Text("索引路：\(presence.fid ? "已存（后备）" : "没有")")
                        Text("Library路：\(presence.library ? "已存（后备）" : "没有")")
                    }
                    .font(.caption).foregroundStyle(.secondary)
                    Button("从剪贴板粘贴") {
                        tokenText = UIPasteboard.general.string ?? ""
                        if tokenText.isEmpty { message = "剪贴板是空的，先去令牌助手点「复制」。" }
                    }
                    .buttonStyle(GlassButtonStyle())
                    TextField("粘贴令牌", text: $tokenText)
                        .font(.system(.caption, design: .monospaced))
                        .padding(.horizontal, 12).padding(.vertical, 10)
                        .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
                    HStack(spacing: 12) {
                        Button("保存") { save() }.buttonStyle(GlassButtonStyle())
                        Button("清除令牌") {
                            UniversalChannel.clearImportedToken()
                            presence = (false, false, false, false)
                            message = "令牌已清除，装包会走原有领权。"
                        }
                        .buttonStyle(GlassButtonStyle())
                        .disabled(!(presence.container || presence.media || presence.fid || presence.library))
                    }
                    if !message.isEmpty {
                        Text(message).font(.caption).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled)
                    }
                }
                .padding(12)
                .polishCard()
            }
            .padding()
            .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .navigationTitle("导入令牌")
        .onAppear { presence = UniversalChannel.importedTokenPresence }
    }

    private func save() {
        if let err = UniversalChannel.saveImportedToken(tokenText) {
            message = err
        } else {
            tokenText = ""
            presence = UniversalChannel.importedTokenPresence
            let count = [presence.container, presence.media, presence.fid, presence.library].filter { $0 }.count
            message = "已存好（\(count)/4 条），下次装包优先用导入令牌。"
        }
    }
}

struct StatusHistoryPage: View {
    @EnvironmentObject private var state: AppState

    var body: some View {
        // 背景单独铺满整屏垫最下层：没记录时内容就一行字，背景挂滚动容器上
        // 会跟着内容缩成一小块、不全屏。内容在背景上边滚。
        ZStack {
            AppBackgroundView()
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if state.installHistory.isEmpty {
                        PolishEmptyState(systemName: "archivebox",
                                         title: "还没有成功安装的记录",
                                         subtitle: "装好一张壁纸后，这里会留下记录。")
                            .polishCard()
                    } else {
                        VStack(alignment: .leading, spacing: 0) {
                            ForEach(Array(state.installHistory.enumerated()), id: \.element) { index, uuid in
                                HStack(spacing: 10) {
                                    PolishIconBadge(systemName: "checkmark.circle")
                                    Text(uuid)
                                        .font(.system(.caption, design: .monospaced))
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                        .textSelection(.enabled)
                                    Spacer()
                                }
                                .padding(.vertical, 10)
                                if index < state.installHistory.count - 1 {
                                    Divider().background(Color.white.opacity(0.08))
                                }
                            }
                        }
                        .padding(.horizontal, 14)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .polishCard()
                        Text("共 \(state.installHistory.count) 条")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                .padding()
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .navigationTitle("已安装记录")
    }
}

private struct StatusLogPage: View {
    @EnvironmentObject private var state: AppState

    /// 页面上显示的日志（最近 60 行）；分享文件生成失败时也退回分享这份文本。
    private var logText: String { InstallLog.shared.tail(60) }
    /// 分享出去的 .txt 日志文件（完整日志）；进页面时生成，生成不了为 nil。
    @State private var logFileURL: URL?
    @State private var showUploadConfirm = false
    @State private var uploading = false
    @State private var uploadMessage: String?

    var body: some View {
        // 背景单独铺满整屏垫最下层，内容在上边滚，内容短也不缩成一小块。
        ZStack {
            AppBackgroundView()
            ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if !state.statusMessage.isEmpty {
                    Text(state.statusMessage).foregroundStyle(.red).font(.caption)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }
                HStack(spacing: 12) {
                    Text("安装日志（可长按复制）").font(.headline)
                    Spacer()
                    Button(uploading ? "上传中…" : "上传日志") { showUploadConfirm = true }
                        .font(.subheadline.weight(.semibold))
                        .disabled(uploading || logText.isEmpty)
                }
                if let uploadMessage {
                    Text(uploadMessage).font(.caption).foregroundStyle(.secondary)
                }
                Text(logText)
                    .font(.system(.caption, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding()
            .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .navigationTitle("应用失败异常诊断日志")
        .alert("上传日志？", isPresented: $showUploadConfirm) {
            Button("取消", role: .cancel) {}
            Button("上传") { uploadLog() }
        } message: {
            Text("把这份诊断日志传给开发者，只用来排查问题。不带账号、密码和令牌。")
        }
        .onAppear {
            logFileURL = InstallLog.shared.makeShareableLogFile()
        }
            // 右上角一键分享：以 .txt 文件形式把完整日志发出去（发给妹妹看也行）；
            // 文件生成不了时退回分享页面上显示的文本，不让按钮变哑巴。
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    if let logFileURL {
                        ShareLink(item: logFileURL) {
                            Label("分享日志", systemImage: "square.and.arrow.up")
                        }
                        .disabled(logText.isEmpty)
                    } else {
                        ShareLink(item: logText) {
                            Label("分享日志", systemImage: "square.and.arrow.up")
                        }
                        .disabled(logText.isEmpty)
                    }
                }
            }
    }

    /// 上传日志：完整日志 + 版本/系统/机型，逐个接口地址试，成一个就停。
    private func uploadLog() {
        uploading = true
        uploadMessage = nil
        Task {
            let info = Bundle.main.infoDictionary
            let version = info?["CFBundleShortVersionString"] as? String ?? "?"
            let build = info?["CFBundleVersion"] as? String ?? "?"
            let head = "壁纸匣 V\(version) (build \(build)) · iOS \(UIDevice.current.systemVersion) · \(UIDevice.current.model)\n\n"
            var body = head + InstallLog.shared.tail(400)
            if body.utf8.count > 1_500_000 { body = String(body.suffix(400_000)) }
            var ok = false
            for host in MirrorConfig.api {
                guard let url = URL(string: host + "/log-upload") else { continue }
                var request = URLRequest(url: url)
                request.httpMethod = "POST"
                request.setValue("text/plain; charset=utf-8", forHTTPHeaderField: "Content-Type")
                request.timeoutInterval = 20
                if let (_, response) = try? await URLSession.shared.upload(for: request, from: Data(body.utf8)),
                   (response as? HTTPURLResponse)?.statusCode == 200 {
                    ok = true
                    break
                }
            }
            uploading = false
            uploadMessage = ok ? "日志已上传，谢谢反馈。" : "上传没成，检查网络后再试，或用右上角分享日志。"
        }
    }

}

/// 作者页：大圆头像 + 名字王炸奓 + 蓝色“抖音主页”按钮，点按钮跳用户自己的抖音主页。
/// 二维码那块用户没给图，先不做。
private struct AuthorPage: View {
    @Environment(\.openURL) private var openURL

    var body: some View {
        // 背景单独铺满整屏垫最下层，内容在上边滚，内容短也不缩成一小块。
        ZStack {
            AppBackgroundView()
            ScrollView {
            VStack(spacing: 24) {
                Image("AuthorAvatar")
                    .resizable()
                    .scaledToFill()
                    .frame(width: 140, height: 140)
                    .clipShape(Circle())
                Text("王炸奓")
                    .font(.title2.bold())
                Button {
                    if let url = URL(string: "https://v.douyin.com/cXKCgf4lvc8/") {
                        openURL(url)
                    }
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "music.note")
                        Text("抖音主页")
                    }
                    .font(.headline)
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 14)
                    .background(ThemeManager.shared.accentGradient, in: Capsule())
                }
                .buttonStyle(PolishPressStyle())
            }
            .padding()
            .frame(maxWidth: .infinity)
            }
        }
        .navigationTitle("作者")
    }
}

struct RouteStatusPage: View {
    @AppStorage("win97-preferred-route") private var preferred = ""
    @State private var results: [String: String] = [:]
    @State private var delays: [String: Int] = [:]
    @State private var testing = false
    @State private var testTask: Task<Void, Never>?
    /// 线路列表读服务器配置（version.json mirrors），新加的线重开 App 就出现，不写死；
    /// 七牛/原站是内置兜底线，配置里没有也保留。
    // 每条线：名字、域名、探针地址、唯一键（名字+探针地址）。
    // 香港线和包缓存线现在同域名，键必须带名字和地址，不然列表
    // 会把两条当一条、名字和结果串行（build70 真机截图就是这样）。
    var routes: [(String,String,String,String)] {
        // 探针只打公开可达的小文件：香港线打 version.json 直接测
        // 香港延迟（目录文件要登入、打它会误判不通）；封面缓存
        // 保持原探针；包缓存打真实密文文件的一小段，不打目录路径。
        var list: [(String, String, String, String)] = [
            ("香港", MirrorConfig.hongKongHost,
             "https://\(MirrorConfig.hongKongHost)/version.json", ""),
            ("封面缓存", URL(string: MirrorConfig.assetBase)?.host ?? "cdn",
             MirrorConfig.assetBase + "/catalog.json", ""),
            ("包缓存", URL(string: MirrorConfig.packageCacheBase)?.host ?? "dl",
             MirrorConfig.packageCacheBase + MirrorConfig.probePackage, ""),
        ]
        for i in list.indices { list[i].3 = list[i].0 + "|" + list[i].2 }
        var seen = Set<String>()
        list = list.filter { seen.insert($0.3).inserted }
        return list
    }
    var body: some View {
        // 背景单独铺满整屏垫最下层，内容在上边滚，内容短也不缩成一小块。
        ZStack {
            AppBackgroundView()
            ScrollView { VStack(spacing: 10) {
            Button {
                if testing {
                    testTask?.cancel()
                } else {
                    test()
                }
            } label: {
                HStack(spacing: 8) {
                    if testing { ProgressView().tint(.white).controlSize(.small) }
                    Text(testing ? "测速中…点按取消" : "测一下各线路")
                }
                .font(.subheadline.weight(.semibold)).foregroundStyle(.white)
                .frame(maxWidth: .infinity).padding(.vertical, 12)
                .background(ThemeManager.shared.accentGradient, in: Capsule())
            }
            .buttonStyle(PolishPressStyle())
            ForEach(Array(routes.enumerated()), id: \.element.3) { index, r in
                Button { preferred = r.3; PolishHaptic.tap() } label: {
                    VStack(alignment: .leading, spacing: 7) {
                        HStack(spacing: 10) {
                            Circle().fill(routeColor(r.3)).frame(width: 10, height: 10)
                                .shadow(color: routeColor(r.3).opacity(0.8), radius: 4)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(r.0).font(.subheadline.weight(.semibold))
                                Text(results[r.3] ?? (r.2.isEmpty ? r.1 : "未测"))
                                    .font(.caption).foregroundStyle(routeColor(r.3))
                                    .contentTransition(.numericText())
                            }
                            Spacer()
                            if preferred == r.3 {
                                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                                    .transition(.scale.combined(with: .opacity))
                            }
                        }
                        // 延时条：越短越快，3000 毫秒封顶；没测/不通不显示。
                        if let ms = delays[r.3], ms >= 0 {
                            GeometryReader { geo in
                                ZStack(alignment: .leading) {
                                    Capsule().fill(.white.opacity(0.08))
                                    Capsule().fill(routeColor(r.3))
                                        .frame(width: geo.size.width * min(CGFloat(ms) / 3000, 1))
                                }
                            }
                            .frame(height: 5)
                            .animation(.spring(response: 0.5, dampingFraction: 0.85), value: ms)
                        }
                    }
                    .padding(12)
                    .polishCard(cornerRadius: 14)
                    .overlay {
                        if preferred == r.3 {
                            RoundedRectangle(cornerRadius: 14)
                                .stroke(Color.green.opacity(0.55), lineWidth: 1.5)
                        }
                    }
                }
                .buttonStyle(PolishPressStyle())
                .staggerAppear(index: index)
                .accessibilityAddTraits(preferred == r.3 ? .isSelected : [])
            }
        }.padding() }
        }
        .navigationTitle("线路测速")
        .onDisappear { testTask?.cancel() }
    }
    func routeColor(_ key: String) -> Color {
        guard let ms = delays[key] else { return .gray }
        if ms < 0 { return .gray }
        if ms > 3000 { return .red }
        if ms > 1500 { return .yellow }
        return .green
    }
    /// 测速只拉 1KB 小探针（Range），连测 3 次取中位，总时限 8 秒可取消。
    /// 以前整份目录下完计时，数字混着冷连接和整表传输，忽高忽低不像延迟。
    func test() {
        testing = true
        testTask = Task {
            defer { testing = false }
            for r in routes where !r.2.isEmpty && r.2.hasPrefix("http") {
                var samples: [Int] = []
                for _ in 0..<3 {
                    if Task.isCancelled { return }
                    let start = Date()
                    var req = URLRequest(url: URL(string: r.2)!,
                                         cachePolicy: .reloadIgnoringLocalCacheData)
                    req.timeoutInterval = 8
                    req.setValue("bytes=0-1023", forHTTPHeaderField: "Range")
                    // 探针目标全是公开文件，不带登入令牌，免得令牌发去缓存线。
                    // 总时限封顶：服务器慢速滴水也不能拖过 8 秒。
                    let probe = Task { try? await URLSession.shared.data(for: req) }
                    let deadline = Task {
                        try? await Task.sleep(nanoseconds: 8_000_000_000)
                        probe.cancel()
                    }
                    let outcome = await withTaskCancellationHandler {
                        await probe.value
                    } onCancel: {
                        probe.cancel()
                    }
                    deadline.cancel()
                    if Task.isCancelled { return }
                    if let (_, resp) = outcome,
                       [200, 206].contains((resp as? HTTPURLResponse)?.statusCode ?? 0) {
                        samples.append(Int(Date().timeIntervalSince(start) * 1000))
                    }
                }
                if samples.isEmpty {
                    delays[r.3] = -1
                    results[r.3] = "不通"
                } else {
                    let median = samples.sorted()[samples.count / 2]
                    delays[r.3] = median
                    results[r.3] = String(format: "通 · %d 毫秒", median)
                }
            }
        }
    }
}
