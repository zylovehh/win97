// ImportView.swift
// V6 导入安装合并页：导入库 + 详情二级页，不再单独占安装页签。
// 导入库：导过的包都存下来排成卡片（封面、名字、大小、日期），点应用打开详情安装，
// 点垃圾桶删掉本机存的这份；底部是导入壁纸和获取更多壁纸。
// 详情：壁纸包信息、图层信息、深景状态、开启深景、安装壁纸。
// 安装：装完不重启桌面、不闪屏、不黑屏；写盘返回成功不代表图库已列出，
// 诊断区显示逐目录结果、读回核对（HouseArrest 通道）、登记条数与进程刷新。

import Foundation
import SwiftUI
import UIKit
import UniformTypeIdentifiers
import WebKit

/// 真液态玻璃胶囊：清透折射 + 透镜高光 + 边缘亮弧游移，里边不填色。
/// 满宽胶囊在详情滚动里：不挂拖动手势，不抢上滑，亮弧自己慢慢绕。
private struct LiquidGlassCapsule: ViewModifier {
    func body(content: Content) -> some View {
        content.liquidGlassButton(Capsule(), interactive: false, wandering: true)
    }
}

/// 暗胶囊：详情页除安装方式外的按钮用。之前真液态玻璃高光+亮弧太亮，
/// 改暗色半透底+淡淡发丝边，静止不游移；安装方式选中药丸保持原样。
private struct ClearGlassCapsule: ViewModifier {
    func body(content: Content) -> some View {
        content
            .background(Capsule().fill(.black.opacity(0.28)))
            .overlay(Capsule().stroke(.white.opacity(0.14), lineWidth: 1))
    }
}

/// 暗胶囊底：安装壁纸按钮用，跟上边暗胶囊同款，不再清透发亮。
private struct DimCapsuleFill: View {
    var body: some View {
        Capsule().fill(.black.opacity(0.28))
            .overlay(Capsule().stroke(.white.opacity(0.14), lineWidth: 1))
    }
}

private extension View {
    func glassCapsule() -> some View { modifier(LiquidGlassCapsule()) }
    func clearGlassCapsule() -> some View { modifier(ClearGlassCapsule()) }
}

/// 玻璃流光边：一条亮光沿胶囊边缘绕圈走，外加一层同色光晕，
/// 落在哪个选项上，哪个选项的边缘就被流光环绕。
/// 开了「减弱动态效果」就停在固定角度，只留静态玻璃边。
private struct FlowingGlassEdge: View {
    /// 两个主色（首尾同色接上，绕圈没有跳变）。
    let colors: [Color]
    /// 绕一圈的秒数。
    var period: Double = 3.2
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        // 流光自画动画只给 26+；26 以下走 18 原生主题，静态发丝边。
        if #available(iOS 26.0, *) {
            flowingEdge
        } else {
            Capsule().stroke(Color.white.opacity(0.35), lineWidth: 1)
                .allowsHitTesting(false)
        }
    }

    private var flowingEdge: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: reduceMotion)) { timeline in
            let t = reduceMotion ? 0 : timeline.date.timeIntervalSinceReferenceDate
            let angle = Angle.degrees(t.truncatingRemainder(dividingBy: period) / period * 360)
            let flow = AngularGradient(
                gradient: Gradient(stops: [
                    .init(color: colors[0].opacity(0.18), location: 0),
                    .init(color: .white, location: 0.10),
                    .init(color: colors[1], location: 0.22),
                    .init(color: colors[0].opacity(0.28), location: 0.45),
                    .init(color: .white.opacity(0.75), location: 0.62),
                    .init(color: colors[1].opacity(0.22), location: 0.80),
                    .init(color: colors[0].opacity(0.18), location: 1),
                ]),
                center: .center,
                angle: angle)
            ZStack {
                // 光晕层：粗一点、糊开，玻璃边缘透光的感觉。
                Capsule().stroke(flow, lineWidth: 3)
                    .blur(radius: 3).opacity(0.35)
                // 清晰边：真正环绕的那道流光。
                Capsule().stroke(flow, lineWidth: 1.4)
                // 顶部固定高光：光源在上，玻璃上沿永远亮一线。
                Capsule().stroke(
                    LinearGradient(colors: [.white.opacity(0.55), .white.opacity(0.05)],
                                   startPoint: .top, endPoint: .bottom),
                    lineWidth: 1)
                    .padding(1)
            }
        }
        .allowsHitTesting(false)
    }
}

/// 真液态玻璃胶囊底：里边完全清透不填色，背景透出来被透镜折射，
/// 边缘亮弧游移。选中药丸和安装按钮共用；选中药丸已有流光环绕，
/// 那里传 wandering=false，免得两圈光打架。
private struct ClearGlassCapsuleFill: View {
    var wandering: Bool = true
    var body: some View {
        LiquidGlassFill(shape: Capsule(), wandering: wandering)
    }
}

/// 点动特效：点下缩一点、松开弹簧弹回，跟底部 dock 栏的点动一样。
private struct PressBounceButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.93 : 1.0)
            .animation(.spring(response: 0.35, dampingFraction: 0.55), value: configuration.isPressed)
    }
}

struct ImportView: View {
    @EnvironmentObject private var state: AppState
    @State private var showPicker = false
    @State private var message = ""
    @State private var showPairingPicker = false
    @State private var pairingMessage = ""
    @State private var clearing = false
    @State private var clearResult = ""
    @State private var showDetail = false
    @State private var showClearConfirm = false
    @State private var pkgToDelete: ImportedPackage?

    /// 容器格式导入：待拆的原包 + 拆出来的壁纸列表 + 勾上的 UUID。
    /// 一张的直接拆了导，多张的弹选择页让用户勾。
    @State private var containerPendingData: Data?
    @State private var containerOptions: [TendiesPackage.ContainerWallpaper] = []
    @State private var containerSelection: Set<String> = []
    @State private var showContainerPicker = false
    @State private var containerBusy = false

    /// 列数：卡片缩小一圈——iPhone 3 列，iPad 横屏 8 列、竖屏 6 列，
    /// 一屏能多看几张，不再两张大卡占满屏。
    /// 横竖屏按容器宽度判断（宽 > 900 算横屏），转屏时自动重算。
    private func columnCount(for width: CGFloat) -> Int {
        guard UIDevice.current.userInterfaceIdiom == .pad else { return 3 }
        return width > 900 ? 8 : 6
    }

    /// 卡片每张的宽：容器宽 − 左右各 16 边距 − 列间 12 间距，再按列数平分。
    /// 直接算死宽度，不靠 flexible 分（实测 flexible 在这页会分出宽窄不一的两列，
    /// 左边贴边、右边出边）。iPad 横屏 6 列约 181pt、竖屏 4 列约 188pt，跟目录卡一样大。
    private func cardWidth(for width: CGFloat) -> CGFloat {
        let cols = columnCount(for: width)
        return (width - 32 - CGFloat(cols - 1) * 10) / CGFloat(cols)
    }

    var body: some View {
        NavigationStack {
            GeometryReader { geo in
                VStack(spacing: 0) {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 12) {
                            // 配对文件下载/导入入口：17/18/26 的手机自己生成不了配对文件才显示，27 能自配对不显示。
                            if showsPairingSection {
                                pairingSection
                            }
                            if state.importedPackages.isEmpty {
                                PolishEmptyState(
                                    systemName: "square.and.arrow.down",
                                    title: "还没导入包",
                                    subtitle: "点下面“导入壁纸”选本地 .tendies，没加密的自动转加密版、加密的自动解密检查。导过的包都存在这一页，随时能看、随时能装。")
                            } else {
                                LazyVGrid(columns: Array(repeating: GridItem(.fixed(cardWidth(for: geo.size.width)), spacing: 10), count: columnCount(for: geo.size.width)), spacing: 10) {
                                    ForEach(Array(state.importedPackages.enumerated()), id: \.element.id) { index, pkg in
                                        ImportedPackageCard(
                                            pkg: pkg,
                                            thumbURL: state.importedThumbURL(pkg),
                                            cardWidth: cardWidth(for: geo.size.width),
                                            onApply: { applyPackage(pkg) },
                                            onDelete: { pkgToDelete = pkg }
                                        )
                                        .staggerAppear(index: index)
                                    }
                                }
                            }
                            if !clearResult.isEmpty {
                                Text(clearResult).font(.caption)
                            }
                            if let err = state.packageError {
                                Text(err).foregroundStyle(.red).font(.caption)
                            }
                            // 远端旧导入页底部的署名，合并页保留，不丢。
                            Text("王炸奓制作")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, alignment: .center)
                            if !message.isEmpty {
                                Text(message).foregroundStyle(.red).font(.caption)
                            }
                        }
                        .padding()
                    }
                    // 底部两个按钮：导入新的、去目录找更多。
                    HStack(spacing: 12) {
                        Button { showPicker = true; PolishHaptic.tap() } label: {
                            Label("导入壁纸", systemImage: "plus")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.white)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 12)
                                .background(ThemeManager.shared.accentGradient, in: Capsule())
                                .shadow(color: ThemeManager.shared.accentColor.opacity(0.4), radius: 10, y: 4)
                        }
                        .buttonStyle(PolishPressStyle())
                        Button("获取更多壁纸") { state.selectedTab = 0; PolishHaptic.tap() }
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 12)
                            .glassCapsule()
                            .buttonStyle(PressBounceButtonStyle())
                    }
                        .padding(.horizontal)
                        .padding(.vertical, 8)
                        .padding(.bottom, UIDevice.current.userInterfaceIdiom == .pad ? 76 : 0)
                }
            }
            .background(AppBackgroundView())
            .navigationTitle("已导入壁纸包")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        showClearConfirm = true
                    } label: {
                        if clearing {
                            ProgressView().controlSize(.small)
                        } else {
                            Text("清除已安装")
                        }
                    }
                    .disabled(clearing)
                }
            }
            .sheet(isPresented: $showPicker) {
                DocumentPicker(contentTypes: AppUTTypes.wallpaperPackage) { url in
                    showPicker = false
                    Task { @MainActor in
                        do {
                            let data = try Data(contentsOf: url)
                            let fileName = url.deletingPathExtension().lastPathComponent
                            let name = fileName.isEmpty ? url.lastPathComponent : fileName
                            // 容器格式（原机 PosterBoard 整包拷贝）：一个文件里可能多张壁纸，
                            // 先拆出来让用户选要哪几张；只有一张就直接拆了导，不弹选择。
                            if TendiesPackage.isContainerFormat(data, zip: ZipFoundationAdapter()),
                               let options = try? TendiesPackage.containerWallpapers(data, zip: ZipFoundationAdapter()),
                               !options.isEmpty {
                                containerPendingData = data
                                containerOptions = options
                                containerSelection = Set(options.map(\.descriptorUUID))
                                if options.count == 1 {
                                    confirmContainerImport()
                                } else {
                                    showContainerPicker = true
                                }
                                return
                            }
                            state.setPackage(data, displayName: fileName.isEmpty ? nil : fileName)
                            // 存进导入库：包文件 + 封面图存沙盒，记录记下来，下次打开还在。
                            if let stored = state.packageData {
                                let thumb = ImportThumbnailMaker.make(from: stored)
                                state.addImportedPackage(data: stored, displayName: name, thumbnail: thumb)
                            }
                        } catch {
                            message = "读文件失败：\(error.localizedDescription)"
                        }
                    }
                }
            }
            .sheet(isPresented: $showContainerPicker) {
                NavigationStack {
                    List {
                        Section {
                            ForEach(containerOptions) { opt in
                                Button {
                                    if containerSelection.contains(opt.descriptorUUID) {
                                        containerSelection.remove(opt.descriptorUUID)
                                    } else {
                                        containerSelection.insert(opt.descriptorUUID)
                                    }
                                } label: {
                                    HStack {
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(opt.displayName).font(.subheadline)
                                                .lineLimit(1).truncationMode(.middle)
                                            Text(opt.wallpaperDirectory)
                                                .font(.caption).foregroundStyle(.secondary)
                                                .lineLimit(1).truncationMode(.middle)
                                        }
                                        Spacer()
                                        Image(systemName: containerSelection.contains(opt.descriptorUUID)
                                              ? "checkmark.circle.fill" : "circle")
                                            .foregroundStyle(containerSelection.contains(opt.descriptorUUID) ? ThemeManager.shared.accentColor : .secondary)
                                            .contentTransition(.symbolEffect(.replace))
                                    }
                                }
                                .buttonStyle(PolishPressStyle())
                            }
                        } header: {
                            Text("这个包是原机容器格式，里面有 \(containerOptions.count) 张壁纸，勾上要导入的。")
                        }
                        Section {
                            Button("全选") { containerSelection = Set(containerOptions.map(\.descriptorUUID)) }
                            Button("全不选") { containerSelection.removeAll() }
                        }
                    }
                    .navigationTitle("选要导入的壁纸")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("取消") {
                                showContainerPicker = false
                                containerPendingData = nil
                            }
                            .disabled(containerBusy)
                        }
                        ToolbarItem(placement: .confirmationAction) {
                            Button("导入所选（\(containerSelection.count)）") { confirmContainerImport() }
                                .disabled(containerSelection.isEmpty || containerBusy)
                        }
                    }
                    .overlay {
                        if containerBusy {
                            ProgressView("正在拆包…")
                                .padding()
                                .modifier(LiquidGlassCard(cornerRadius: 12))
                        }
                    }
                }
            }
            .sheet(isPresented: $showPairingPicker) {
                DocumentPicker(contentTypes: [.propertyList]) { url in
                    showPairingPicker = false
                    Task { @MainActor in
                        pairingMessage = ""
                        state.importPairingFile(from: url)
                        if state.pairingLoaded {
                            pairingMessage = "配对文件导入，可以装壁纸了。"
                        } else if !state.statusMessage.isEmpty {
                            pairingMessage = state.statusMessage
                        } else {
                            pairingMessage = "配对文件导入失败，请确认选的是电脑上生成的配对文件（.plist）。"
                        }
                    }
                }
            }
            .navigationDestination(isPresented: $showDetail) {
                // 按包换身份：返回再点另一个包，详情页状态（安装结果/日志等）
                // 跟着换新，不串上一个包的；包信息本身走 AppState 当前包。
                ImportDetailView()
                    .id("\(state.packageInfo?.descriptorUUID ?? "none")|\(state.packageDisplayName ?? "")|\(state.packageData?.count ?? 0)")
            }
            .onChange(of: state.showImportDetail) { _, newValue in
                // 深景页“设为当前包并去安装”置的旗：跳到壁纸详情页（安装页）去装，消费后清旗，免得回来看又跳一次。
                if newValue {
                    showDetail = true
                    state.showImportDetail = false
                }
            }
            .onAppear {
                // 分享进来的包：冷启动时 Hello 页挡着，showImportDetail 置 true 时导入页还没出来，
                // onChange 收不到；进页面时直接打开详情页（安装页），消费后清旗。
                if state.showImportDetail {
                    showDetail = true
                    state.showImportDetail = false
                }
            }
            .alert("清除已安装记录？", isPresented: $showClearConfirm) {
                Button("清除", role: .destructive) { Task { await clearInstalled() } }
                Button("取消", role: .cancel) {}
            } message: {
                Text("只重索引，不直接删系统里的壁纸。先在锁屏图库删掉那张，再点它刷新。")
            }
            .alert("删除这张导入的壁纸包？", isPresented: Binding(
                get: { pkgToDelete != nil },
                set: { if !$0 { pkgToDelete = nil } }
            )) {
                Button("删除", role: .destructive) {
                    if let pkg = pkgToDelete { state.removeImportedPackage(pkg) }
                    pkgToDelete = nil
                }
                Button("取消", role: .cancel) { pkgToDelete = nil }
            } message: {
                Text("只删本机存的这份包，目录里的壁纸不受影响。")
            }
        }
    }

    /// 配对文件导入区：17/18/26 的手机自己生成不了配对文件，27 能自配对不显示。
    private var pairingSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("配对文件（17/18/26 系统用）").font(.headline)
            Button("下载配置文件") { showPairingPicker = true }
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 28).padding(.vertical, 12)
                .glassCapsule()
                .buttonStyle(PressBounceButtonStyle())
            Text("17/18/26 的手机自己生成不了配对文件：先在电脑上连 USB 生成，传到手机上（隔空投送，或存到文件 App），再点上面按钮选那个 .plist 导进来。手机上没有电脑时，也可以用本机配对工具生成配对文件再导入。")
                .font(.caption).foregroundStyle(.secondary)
            if state.pairingLoaded {
                Text("配对文件已导入：\(state.pairingDescription)")
                    .font(.caption)
            } else if !pairingMessage.isEmpty {
                Text(pairingMessage).foregroundStyle(.red).font(.caption)
            }
        }
    }

    /// 应用一张导入的包：设为当前包，打开安装详情页。
    private func applyPackage(_ pkg: ImportedPackage) {
        guard let data = state.importedPackageData(pkg) else {
            message = "这个包的文件找不到了，重新导一次。"
            return
        }
        message = ""
        state.setPackage(data, displayName: pkg.displayName)
        showDetail = true
    }

    /// 容器格式确认导入：把勾上的每张壁纸拆成标准单张包，走老路
    ///（setPackage 加密 + 检查 + 进导入库）。拆包是重活，放后台线程做，
    ///只把拆好的包拿回主线程；一次导多张时 setPackage 连调几次，
    ///最后那张是当前包——跟连续导几个包一样。
    private func confirmContainerImport() {
        guard let data = containerPendingData, !containerSelection.isEmpty else { return }
        containerBusy = true
        let selected = containerOptions.filter { containerSelection.contains($0.descriptorUUID) }
        Task { @MainActor in
            var imported = 0
            var firstError: String?
            for opt in selected {
                let result = await Task.detached(priority: .userInitiated) {
                    Result {
                        try TendiesPackage.extractContainerWallpaper(
                            data, descriptorUUID: opt.descriptorUUID, zip: ZipFoundationAdapter())
                    }
                }.value
                switch result {
                case .success(let normalized):
                    state.setPackage(normalized, displayName: opt.displayName)
                    if let stored = state.packageData {
                        let thumb = ImportThumbnailMaker.make(from: stored)
                        state.addImportedPackage(data: stored, displayName: opt.displayName, thumbnail: thumb)
                    }
                    imported += 1
                case .failure(let error):
                    if firstError == nil { firstError = error.localizedDescription }
                }
            }
            containerBusy = false
            showContainerPicker = false
            containerPendingData = nil
            if imported > 0 {
                // 成功不用写字：新卡片已经排到导入库最上面，用户一眼就能看到；
                // message 那行是红字，只留给失败用。
                message = ""
            } else {
                message = "拆包失败：\(firstError ?? "原因不明")，换个包试试。"
            }
        }
    }

    /// 17/18/26 的手机显示配对文件导入入口：这些系统自己生成不了配对文件，
    /// 27 的手机能自己生成（开发者模式里的自配对入口 18 起才有，17 也算进来），
    /// 不需要这步。用本机系统版本判断（App 就跑在这台手机上），
    /// 不走 deviceInfo（没配对文件时读不到）。
    private var showsPairingSection: Bool {
        ProcessInfo.processInfo.operatingSystemVersion.majorVersion != 27
    }

    /// 清除已安装：只重索引，不直接删系统描述符文件。
    /// 先让用户在锁屏图库删掉那张再点它，图库才会刷新掉。
    private func clearInstalled() async {
        clearing = true
        clearResult = ""
        defer { clearing = false }
        if await state.clearInstalledRecords(host: "10.7.0.1") {
            clearResult = state.statusMessage.isEmpty ? "已重索引：先在锁屏图库删掉那张再点它，去图库看看那张还在不在。" : state.statusMessage
        } else {
            clearResult = state.statusMessage.isEmpty ? "重索引未完成，去图库看看；还不行把日志发出来查。" : state.statusMessage
        }
    }
}

/// 导入库里一张卡：封面、名字、大小和日期，下面是删除圆钮和应用胶囊。
/// 点封面就应用这张（打开安装详情页）。
private struct ImportedPackageCard: View {
    let pkg: ImportedPackage
    let thumbURL: URL?
    let cardWidth: CGFloat
    let onApply: () -> Void
    let onDelete: () -> Void

    @State private var thumbImage: UIImage?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Button(action: onApply) {
                Group {
                    if let thumbImage {
                        Image(uiImage: thumbImage)
                            .resizable().scaledToFill()
                    } else {
                        placeholder
                    }
                }
                // 卡片就是锁屏本身的比例 9:19.5，.fill 硬撑满这个框：
                // 锁屏上看到什么样，卡片里就是什么样，整张底图都看得到，
                // 不再只裁中间一段（9:11 裁掉山坡和人）。
                // .fill 不是 .fit：.fit 在滚动列表里按封面原图比例走，图有横有竖、
                // 卡片就高矮不一排不齐。
                // 宽高直接按传进来的卡片宽算死，不用 maxWidth + aspectRatio：
                // 那组在 Button 里会让图按原图尺寸撑，宽窄不一还贴边出边。
                .frame(width: cardWidth, height: cardWidth * 19.5 / 9)
                .clipped()
                .clipShape(RoundedRectangle(cornerRadius: 14))
            }
            .buttonStyle(PolishPressStyle())
            .contentShape(Rectangle())
            .accessibilityLabel("应用 \(pkg.displayName)")
            .overlay(alignment: .topTrailing) {
                Button(action: onDelete) {
                    Image(systemName: "trash")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.white)
                        .frame(width: 30, height: 30)
                        .background(.black.opacity(0.45), in: Circle())
                        .overlay(Circle().stroke(.white.opacity(0.25), lineWidth: 1))
                }
                .buttonStyle(PolishPressStyle())
                .padding(6)
                .accessibilityLabel("删除 \(pkg.displayName)")
            }
            Text(pkg.displayName)
                .font(.caption).bold()
                .lineLimit(1)
                .truncationMode(.middle)
            Text("\(sizeText(pkg.size)) · \(dateText(pkg.importedAt))")
                .font(.caption2).foregroundStyle(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
            // 点封面就是应用，不再单独放应用按钮行，卡片更矮；
            // 删除钮悬浮在封面右上角（见封面 overlay），确认弹窗兜底防误触。
        }
        .frame(width: cardWidth, alignment: .leading)
        .contentShape(Rectangle())
        .task(id: pkg.id) {
            if let thumbURL, let data = try? Data(contentsOf: thumbURL),
               let image = UIImage(data: data) {
                withAnimation(.easeOut(duration: 0.25)) { thumbImage = image }
            }
        }
    }

    private var placeholder: some View {
        RoundedRectangle(cornerRadius: 16)
            .fill(.quaternary)
            .overlay { Image(systemName: "photo").foregroundStyle(.secondary) }
    }

    private func sizeText(_ bytes: Int) -> String {
        if bytes >= 1_000_000 { return String(format: "%.1f MB", Double(bytes) / 1_000_000.0) }
        return "\(bytes) 字节"
    }

    private func dateText(_ date: Date) -> String {
        let f = DateFormatter()
        f.dateFormat = "M/d H:mm"
        return f.string(from: date)
    }
}

/// 从壁纸包里抠一张封面图（给导入库的卡片用）：封面尽量是锁屏上看到的全貌。
/// 包是 ZYLOVEv1 加密包先解密再翻；最长边压到 720。
/// 目录下载也用它从包里抠封面（不另外走网络），所以不加 private。
enum ImportThumbnailMaker {
    /// 封面尽量是锁屏全貌：1. 先试锁屏合成，把 Background / Floating /
    /// Foreground 三个画布按锁屏状态合起来（底图 + 人物、贴纸这些漂浮层），
    /// 就是锁屏上看到的样子；2. 合成不出来（老包没 .ca、解析失败）就退回
    /// 单张锁屏底图：背景画布里的图就是锁屏底图，挑其中最像的；没有背景画布
    ///（整包都在 Floating 里）就挑 assets 里最像的；连 assets 都没有，翻全包挑。
    /// “最像” = 像素最大那批里最亮的那张：整幅场景图几乎总是最大的，
    /// 人物抠图、装饰小图都比它小；白天那张底图又总比夜里那张亮
    ///（波妞：白天蓝天和夜里星空一样大，亮度一比就分出来了；
    /// 之前按顺序拿，第一张是人物抠图，白底两小孩）。
    static func make(from packageData: Data) -> Data? {
        let zip = ZipFoundationAdapter()
        let plain: Data
        if ZyLoveCrypto.isZyLove(packageData) {
            guard let decrypted = try? ZyLoveCrypto.decrypt(packageData) else { return nil }
            plain = decrypted
        } else {
            plain = packageData
        }
        guard let entries = try? zip.listEntries(in: plain) else { return nil }
        // 系统原生包没有图片、画面由系统引擎按颜色标识现渲染：先认原生，
        // 直接按标识配色画封面。不先认的话合成器会拿纯色层画出一张黑图，
        // 导入列表里就是黑块/空白，看着像没显示。
        if isNativePackage(entries: entries, zip: zip, plain: plain) {
            return compress(nativeCover(entries: entries, zip: zip, plain: plain))
        }
        if let composite = LockScreenCompositor.make(from: plain) {
            return compress(composite)
        }
        let imageExts = ["jpeg", "jpg", "png", "heic", "heif", "webp", "tiff", "bmp", "gif"]
        let isImageEntry = { (path: String) -> Bool in
            imageExts.contains((path as NSString).pathExtension.lowercased())
        }
        let assetImages = entries.filter { isImageEntry($0) && $0.lowercased().contains("assets") }
        if let image = bestLockScreenImage(in: assetImages.filter { $0.lowercased().contains("background") }, zip: zip, plain: plain) {
            return compress(image)
        }
        if let image = bestLockScreenImage(in: assetImages, zip: zip, plain: plain) {
            return compress(image)
        }
        if let image = bestLockScreenImage(in: entries.filter(isImageEntry), zip: zip, plain: plain) {
            return compress(image)
        }
        // 系统原生包没有图片（画面由系统引擎按颜色标识现渲染），
        // 按标识配色画一张抽象封面，导入列表不再是空白占位。
        return compress(nativeCover(entries: entries, zip: zip, plain: plain))
    }

    /// 认系统原生包（跟安装备料同一口径）：建议元数据里写着系统环境扩展，
    /// 或描述符身份是非数字文本（普通包是纯数字编号）。
    static func isNativePackage(entries: [String], zip: ZipFoundationAdapter, plain: Data) -> Bool {
        for path in entries where path.hasSuffix("identifierURL.suggestionMetadata.plist") {
            if let data = try? zip.readEntry(path, in: plain),
               let text = String(data: data, encoding: .isoLatin1),
               text.contains("MercuryPoster") { return true }
        }
        for path in entries where path.hasSuffix("descriptor.identifier") {
            if let data = try? zip.readEntry(path, in: plain),
               let text = String(data: data, encoding: .utf8) {
                let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty, Int(trimmed) == nil { return true }
            }
        }
        return false
    }

    /// 当前包（可能是加密版）是不是系统原生包：详情页深景入口先问它，
    /// 原生包跳过深景、不误报「找不到壁纸清单」。
    static func isNativePackage(packageData: Data) -> Bool {
        let plain: Data
        if ZyLoveCrypto.isZyLove(packageData) {
            guard let decrypted = try? ZyLoveCrypto.decrypt(packageData) else { return false }
            plain = decrypted
        } else {
            plain = packageData
        }
        let zip = ZipFoundationAdapter()
        guard let entries = try? zip.listEntries(in: plain) else { return false }
        return isNativePackage(entries: entries, zip: zip, plain: plain)
    }

    private static func nativeCover(entries: [String], zip: ZipFoundationAdapter, plain: Data) -> UIImage {
        var identity = ""
        for path in entries where path.hasSuffix("descriptor.identifier") {
            if let data = try? zip.readEntry(path, in: plain),
               let text = String(data: data, encoding: .utf8) {
                identity = text.trimmingCharacters(in: .whitespacesAndNewlines)
                break
            }
        }
        let palette: [(CGFloat, CGFloat, CGFloat)]
        switch identity {
        case "v6x.colorA": palette = [(0.92,0.92,0.94),(0.75,0.76,0.80),(0.55,0.56,0.62)]
        case "v6x.colorB": palette = [(0.16,0.16,0.18),(0.08,0.08,0.10),(0.30,0.30,0.34)]
        case "v6x.colorC": palette = [(0.72,0.74,0.98),(0.55,0.58,0.95),(0.38,0.42,0.88)]
        case "v6x.colorD": palette = [(0.85,0.42,0.52),(0.68,0.26,0.38),(0.45,0.14,0.24)]
        default: palette = [(0.10,0.22,0.38),(0.05,0.12,0.24),(0.20,0.38,0.58)]
        }
        let size = CGSize(width: 540, height: 1170)
        return UIGraphicsImageRenderer(size: size).image { ctx in
            let cg = ctx.cgContext
            cg.setFillColor(UIColor(red: palette[1].0, green: palette[1].1, blue: palette[1].2, alpha: 1).cgColor)
            cg.fill(CGRect(origin: .zero, size: size))
            for i in 0..<4 {
                let c = palette[i % palette.count]
                cg.setFillColor(UIColor(red: c.0, green: c.1, blue: c.2, alpha: 0.92).cgColor)
                let y = CGFloat(i) * 300 - 60
                let rect = CGRect(x: i % 2 == 0 ? -80 : 40, y: y, width: 620, height: 330)
                cg.addPath(UIBezierPath(roundedRect: rect, cornerRadius: 150).cgPath)
                cg.fillPath()
                cg.setStrokeColor(UIColor.white.withAlphaComponent(0.55).cgColor)
                cg.setLineWidth(3)
                cg.addPath(UIBezierPath(roundedRect: rect, cornerRadius: 150).cgPath)
                cg.strokePath()
            }
        }
    }

    /// 在一串图片里挑最像锁屏底图的那张：先按像素筛出最大那批（不小于最大的一半），
    /// 再在其中挑最亮的——白天那张底图总比夜里那张亮。
    private static func bestLockScreenImage(in paths: [String], zip: ZipFoundationAdapter, plain: Data) -> UIImage? {
        var sized: [(image: UIImage, pixels: CGFloat)] = []
        var maxPixels: CGFloat = 0
        for path in paths {
            guard let data = try? zip.readEntry(path, in: plain),
                  let image = UIImage(data: data) else { continue }
            let pixels = image.size.width * image.size.height * image.scale
            maxPixels = max(maxPixels, pixels)
            sized.append((image, pixels))
        }
        guard maxPixels > 0 else { return nil }
        var best: UIImage?
        var bestLuma: CGFloat = -1
        for (image, pixels) in sized where pixels >= maxPixels * 0.5 {
            let luma = meanLuminance(image)
            if luma > bestLuma { bestLuma = luma; best = image }
        }
        return best ?? sized.max(by: { $0.pixels < $1.pixels })?.image
    }

    /// 平均亮度：缩到 32×32 再取平均，够分白天黑夜就行。
    /// 透明的地方算黑，所以人物抠图（大面积透明）亮度天然就低。
    private static func meanLuminance(_ image: UIImage) -> CGFloat {
        let w = 32, h = 32
        guard let cg = image.cgImage else { return 0 }
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                  space: colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return 0 }
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        guard let data = ctx.data else { return 0 }
        let ptr = data.bindMemory(to: UInt8.self, capacity: w * h * 4)
        var sum: CGFloat = 0
        for i in 0..<(w * h) {
            let r = CGFloat(ptr[i * 4]), g = CGFloat(ptr[i * 4 + 1]), b = CGFloat(ptr[i * 4 + 2])
            sum += 0.2126 * r + 0.7152 * g + 0.0722 * b
        }
        return sum / CGFloat(w * h) / 255.0
    }

    /// 最长边压到 720，控制封面图体积。
    private static func compress(_ image: UIImage) -> Data? {
        let maxSide: CGFloat = 720
        let size = image.size
        let longest = max(size.width, size.height)
        let scale = min(1, maxSide / max(longest, 1))
        let scaled = UIGraphicsImageRenderer(size: CGSize(width: size.width * scale, height: size.height * scale)).image { _ in
            image.draw(in: CGRect(x: 0, y: 0, width: size.width * scale, height: size.height * scale))
        }
        return scaled.jpegData(compressionQuality: 0.85)
    }
}

/// 锁屏合成 v2（V1.4）：把包里所有 .ca 画布按锁屏状态合成一张图，就是锁屏上看到的全貌。
/// 相对 V1.3 的改进：
/// 1. 纯色层：backgroundColor 画成色块（五只狗子的蓝/绿底不再全黑）。
/// 2. 状态值容错：跳过 filters.* 等非数字值（蜡笔小新不崩）。
/// 3. 单画布包也认：wallpaper.ca（陈平安只有一个画布）。
/// 4. 画布按根 bounds 来，不再写死 390×844（莉卡 390×692 不留黑边）。
/// 5. 选状态：按画布内实际铺满面积打分，锁屏状态打底，其它状态赢 10% 以上才换
///    （之前只按 bounds 面积算，画布外的大帽子会把 Sleep 顶上来）。
/// 6. 路飞特例：分件深景按锁屏实拍摆（场景铺满、头接身子、大帽子在上）。
/// 7. 先画父层后画子层（XMLParser 本来就是这个顺序），带底色的父层不盖子层
///    （陈平安原来全灰，就是父层底色盖住了子层图）。
/// 8. 状态值认 transform.rotation.z（疯狂动物城 Locked 下背景不转，不认就全是横的）。
/// 合成不出来（老包没 .ca、解析失败、没图层）就返回 nil，调用方退回单图。
enum LockScreenCompositor {
    private static let statePreference = ["Locked Light", "Locked", "Unlock Light", "Unlock", "Sleep Light", "Sleep"]

    /// 路飞分件深景特例：包里同时有这四张图且画布是 390×844 时生效。
    /// 位置和尺寸是按用户锁屏实拍手调的（场景铺满、头接身子、大帽子在上），
    /// 不再叠加 CAML 里的旋转角；第二顶小帽子藏起来。
    private static let luffySet: Set<String> = ["wutou_233_.png", "toutoutou.png", "maozi8.png", "maozi9.png"]

    /// 入参是解密后的 zip 数据（ZYLOVEv1 先解开再传进来）。
    static func make(from plainZip: Data) -> UIImage? {
        let adapter = ZipFoundationAdapter()
        guard let entries = try? adapter.listEntries(in: plainZip) else { return nil }
        let camlPaths = entries.filter { $0.hasSuffix("main.caml") && !$0.contains("__MACOSX") }
        guard !camlPaths.isEmpty else { return nil }
        // 按 .wallpaper 文件夹分组，优先 versions/1（其次 versions/0）。
        var byDir: [String: [String]] = [:]
        for path in camlPaths {
            if let dir = wallpaperDir(of: path) {
                byDir[dir, default: []].append(path)
            }
        }
        guard !byDir.isEmpty else { return nil }
        let sortedDirs = byDir.keys.sorted { a, b in
            let a1 = a.contains("/versions/1/") ? 0 : 1
            let b1 = b.contains("/versions/1/") ? 0 : 1
            if a1 != b1 { return a1 < b1 }
            return a < b
        }
        let wpDir = sortedDirs[0]
        let paths = byDir[wpDir]!.sorted { caOrder($0) < caOrder($1) }
        var docs: [(dir: String, doc: CAMLDocument)] = []
        for path in paths {
            guard let data = try? adapter.readEntry(path, in: plainZip) else { continue }
            let dir = (path as NSString).deletingLastPathComponent + "/"
            docs.append((dir, CAMLDocument(data: data)))
        }
        guard !docs.isEmpty else { return nil }
        // 画布按第一个 .ca 的根 bounds，取不到就用 390×844。
        var canvasSize = docs[0].doc.rootBounds.size
        if canvasSize.width <= 0 || canvasSize.height <= 0 {
            canvasSize = CGSize(width: 390, height: 844)
        }
        let state = pickState(docs: docs.map { $0.doc }, canvasSize: canvasSize)
        let allNames = Set(docs.flatMap { $0.doc.layers.compactMap { ($0.contents as NSString?)?.lastPathComponent } })
        let isLuffy = luffySet.isSubset(of: allNames)
            && abs(canvasSize.width - 390) < 1 && abs(canvasSize.height - 844) < 1

        let format = UIGraphicsImageRendererFormat()
        format.scale = 2
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: canvasSize, format: format)
        var drewAnything = false
        let image = renderer.image { ctx in
            (docs[0].doc.rootBackgroundColor ?? UIColor.black).setFill()
            ctx.fill(CGRect(origin: .zero, size: canvasSize))
            for (dir, doc) in docs {
                var layers = doc.layers(applyingState: state)
                if isLuffy { layers = applyLuffyOverride(layers: layers) }
                for layer in layers {
                    guard layer.opacity > 0 else { continue }
                    let w = layer.bounds.width
                    let h = layer.bounds.height
                    guard w > 0 && h > 0 else { continue }
                    let rect = CGRect(
                        x: layer.position.x - layer.anchor.x * w + layer.bounds.origin.x,
                        y: layer.position.y - layer.anchor.y * h + layer.bounds.origin.y,
                        width: w,
                        height: h)
                    // 纯色层先画色块。
                    if let bg = layer.bgcolor {
                        ctx.cgContext.saveGState()
                        ctx.cgContext.setAlpha(layer.opacity)
                        bg.setFill()
                        ctx.cgContext.fill(rect)
                        ctx.cgContext.restoreGState()
                        drewAnything = true
                    }
                    guard let src = layer.contents else { continue }
                    guard let imgData = try? adapter.readEntry(dir + src, in: plainZip),
                          let img = UIImage(data: imgData) else { continue }
                    ctx.cgContext.saveGState()
                    ctx.cgContext.setAlpha(layer.opacity)
                    if layer.rotation != 0 {
                        let center = CGPoint(x: rect.midX, y: rect.midY)
                        ctx.cgContext.translateBy(x: center.x, y: center.y)
                        ctx.cgContext.rotate(by: layer.rotation)
                        ctx.cgContext.translateBy(x: -center.x, y: -center.y)
                    }
                    img.draw(in: rect)
                    ctx.cgContext.restoreGState()
                    drewAnything = true
                }
            }
        }
        return drewAnything ? image : nil
    }

    /// 从 main.caml 路径抠出它所属的 .wallpaper 文件夹（到 ".wallpaper/" 为止）。
    private static func wallpaperDir(of path: String) -> String? {
        guard let range = path.range(of: ".wallpaper/") else { return nil }
        return String(path[..<range.upperBound])
    }

    /// 画布顺序：Background、Floating、Foreground、wallpaper.ca、其它。
    private static func caOrder(_ path: String) -> Int {
        if path.contains("_Background-") { return 0 }
        if path.contains("_Floating-") { return 1 }
        if path.contains("_Foreground-") { return 2 }
        if path.contains("/wallpaper.ca/") { return 3 }
        return 4
    }

    /// 选状态：按画布内实际铺满面积打分（层矩形裁到画布内再算，不算画布外的部分）；
    /// 锁屏状态（Locked Light / Locked）打底，其它状态要赢 10% 以上才换。
    private static func pickState(docs: [CAMLDocument], canvasSize: CGSize) -> String {
        var allNames: [String] = []
        for doc in docs {
            for name in doc.stateNames where !allNames.contains(name) {
                allNames.append(name)
            }
        }
        var ordered = statePreference.filter { allNames.contains($0) }
        ordered += allNames.filter { !ordered.contains($0) }
        guard !ordered.isEmpty else { return "Locked Light" }

        func score(_ name: String) -> CGFloat {
            var best: CGFloat = 0
            for doc in docs {
                for layer in doc.layers(applyingState: name) {
                    guard layer.contents != nil, layer.opacity > 0 else { continue }
                    let w = layer.bounds.width
                    let h = layer.bounds.height
                    guard w > 0 && h > 0 else { continue }
                    let x = layer.position.x - layer.anchor.x * w + layer.bounds.origin.x
                    let y = layer.position.y - layer.anchor.y * h + layer.bounds.origin.y
                    let ix = max(0, min(x + w, canvasSize.width) - max(x, 0))
                    let iy = max(0, min(y + h, canvasSize.height) - max(y, 0))
                    best = max(best, ix * iy)
                }
            }
            return best
        }

        let lockedNames = ["Locked Light", "Locked"].filter { ordered.contains($0) }
        let base = lockedNames.map { score($0) }.max() ?? 0
        var bestName = lockedNames.first ?? ordered[0]
        var bestScore = base
        for name in ordered where !lockedNames.contains(name) {
            let s = score(name)
            if s > base * 1.10 && s > bestScore {
                bestScore = s
                bestName = name
            }
        }
        return bestName
    }

    /// 路飞特例：按锁屏实拍摆。位置和尺寸是手调的，不再叠加 CAML 旋转角。
    private static func applyLuffyOverride(layers: [CAMLDocument.Layer]) -> [CAMLDocument.Layer] {
        var result = layers
        for i in result.indices {
            guard let src = result[i].contents else { continue }
            let base = (src as NSString).lastPathComponent
            switch base {
            case "wutou_233_.png":
                result[i].position = CGPoint(x: 186, y: 422)
                result[i].bounds.size = CGSize(width: 631, height: 844)
                result[i].rotation = 0
            case "toutoutou.png":
                result[i].position = CGPoint(x: 180, y: 495)
                result[i].bounds.size = CGSize(width: 99, height: 99)
                result[i].rotation = 0
            case "maozi8.png":
                result[i].position = CGPoint(x: 270, y: -129)
                result[i].bounds.size = CGSize(width: 1158, height: 2507)
                result[i].rotation = 0
            case "maozi9.png":
                result[i].opacity = 0
            default:
                break
            }
        }
        return result
    }
}

/// CAML 解析：只抠图层、根画布和状态覆盖三样东西。
/// 图层按文档顺序记（XMLParser 见到开始标签就记，父层天然在子层前面，
/// 画的时候按这个顺序叠，先画的在底下——带底色的父层不会盖住子层）。
/// 状态覆盖按目标 id + keyPath 记，合成时按锁屏状态套上去。
private final class CAMLDocument: NSObject, XMLParserDelegate {
    struct Layer {
        var id = ""
        var bounds = CGRect.zero
        var position = CGPoint.zero
        var opacity: CGFloat = 1
        var anchor = CGPoint(x: 0.5, y: 0.5)
        var rotation: CGFloat = 0
        var contents: String?
        /// 纯色层：backgroundColor 三个 0–1 的数，没有就是 nil。
        var bgcolor: UIColor?
    }

    private(set) var layers: [Layer] = []
    /// 根画布：__capRootLayer__ 的 bounds，取不到就用 390×844。
    private(set) var rootBounds = CGRect(x: 0, y: 0, width: 390, height: 844)
    /// 根画布底色：__capRootLayer__ 的 backgroundColor，没有就是 nil（画黑底）。
    private(set) var rootBackgroundColor: UIColor?
    /// 状态名 -> 目标 id -> keyPath -> 值
    private var states: [String: [String: [String: CGFloat]]] = [:]
    private var layerStack: [Int] = []
    private var sawCapRoot = false
    private var currentState: String?
    private var currentTarget: String?
    private var currentKeyPath: String?

    /// 出现过的所有状态名（按文档顺序）。
    var stateNames: [String] {
        var names: [String] = []
        for (name, _) in states where !names.contains(name) {
            names.append(name)
        }
        return names
    }

    init(data: Data) {
        super.init()
        let parser = XMLParser(data: data)
        parser.delegate = self
        _ = parser.parse()
    }

    /// 指定状态那一刻的图层：先找这个状态名本身，没有就找它去掉深浅后缀的
    ///（Locked Light 没有就用 Locked），再没有就用底稿（不套任何覆盖）。
    /// 覆盖认 opacity、position、bounds、transform.rotation.z；filters.* 等
    /// 非数字值解析时就跳过了，不会进到这里。
    func layers(applyingState stateName: String) -> [Layer] {
        var result = layers
        let overrides = overrides(for: stateName)
        var indexById: [String: Int] = [:]
        for (i, layer) in result.enumerated() { indexById[layer.id] = i }
        for (targetId, keyPaths) in overrides {
            guard let i = indexById[targetId] else { continue }
            for (keyPath, value) in keyPaths {
                switch keyPath {
                case "opacity": result[i].opacity = value
                case "position.x": result[i].position.x = value
                case "position.y": result[i].position.y = value
                case "bounds.size.width": result[i].bounds.size.width = value
                case "bounds.size.height": result[i].bounds.size.height = value
                case "bounds.origin.x": result[i].bounds.origin.x = value
                case "bounds.origin.y": result[i].bounds.origin.y = value
                case "transform.rotation.z": result[i].rotation = value
                default: break
                }
            }
        }
        return result
    }

    /// 状态覆盖的查找顺序：全名、去掉深浅后缀（取第一个词）、底稿（空）。
    private func overrides(for stateName: String) -> [String: [String: CGFloat]] {
        if let ov = states[stateName] { return ov }
        let base = stateName.split(separator: " ").first.map(String.init) ?? stateName
        if base != stateName, let ov = states[base] { return ov }
        return [:]
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
        switch elementName {
        case "CALayer":
            var layer = Layer()
            layer.id = attributeDict["id"] ?? ""
            let b = CAMLDocument.floats(attributeDict["bounds"])
            if b.count == 4 { layer.bounds = CGRect(x: b[0], y: b[1], width: b[2], height: b[3]) }
            let p = CAMLDocument.floats(attributeDict["position"])
            if p.count == 2 { layer.position = CGPoint(x: p[0], y: p[1]) }
            if let o = attributeDict["opacity"], let d = Double(o) { layer.opacity = CGFloat(d) }
            let a = CAMLDocument.floats(attributeDict["anchorPoint"])
            if a.count == 2 { layer.anchor = CGPoint(x: a[0], y: a[1]) }
            if let r = attributeDict["transform.rotation.z"], let d = Double(r) { layer.rotation = CGFloat(d) }
            if let bg = CAMLDocument.color(attributeDict["backgroundColor"]) { layer.bgcolor = bg }
            if layer.id == "__capRootLayer__" {
                rootBounds = layer.bounds
                rootBackgroundColor = layer.bgcolor
                sawCapRoot = true
            } else if !sawCapRoot && layerStack.isEmpty {
                // 兜底：没有 __capRootLayer__ 时，用最外层 CALayer 的 bounds 当画布。
                rootBounds = layer.bounds
                rootBackgroundColor = layer.bgcolor
            }
            layers.append(layer)
            layerStack.append(layers.count - 1)
        case "CGImage":
            if let top = layerStack.last, let src = attributeDict["src"] {
                layers[top].contents = src
            }
        case "LKState":
            currentState = attributeDict["name"]
        case "LKStateSetValue":
            currentTarget = attributeDict["targetId"]
            currentKeyPath = attributeDict["keyPath"]
        case "value":
            if let state = currentState, let target = currentTarget, let keyPath = currentKeyPath,
               !keyPath.hasPrefix("filters."),
               let v = attributeDict["value"], let d = Double(v) {
                states[state, default: [:]][target, default: [:]][keyPath] = CGFloat(d)
            }
        default:
            break
        }
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        switch elementName {
        case "CALayer":
            _ = layerStack.popLast()
        case "LKState":
            currentState = nil
        case "LKStateSetValue":
            currentTarget = nil
            currentKeyPath = nil
        default:
            break
        }
    }

    /// "0 0 390 847" 这种空格隔开的数字串转成一组数。
    private static func floats(_ s: String?) -> [CGFloat] {
        guard let s = s else { return [] }
        return s.split(separator: " ").compactMap { Double(String($0)) }.map { CGFloat($0) }
    }

    /// "0.5176 0.8235 0.9725" 这种 0–1 的 RGB 转成 UIColor，不够三个数就是 nil。
    private static func color(_ s: String?) -> UIColor? {
        let c = floats(s)
        guard c.count >= 3 else { return nil }
        let clamp: (CGFloat) -> CGFloat = { min(1, max(0, $0)) }
        return UIColor(red: clamp(c[0]), green: clamp(c[1]), blue: clamp(c[2]), alpha: 1)
    }
}

private struct ImportDetailView: View {
    @EnvironmentObject private var state: AppState
    @State private var installing = false
    @State private var installResult = ""
    @State private var installReport: InstallReport?
    /// 备份路这次失败的原因（没失败就是 nil）：核对区失败那版用它写，
    /// 成功那版不沾它。直写那条路不走它，原样不动。
    @State private var installFailedReason: String?
    @State private var installLogText = ""
    @State private var showFullLog = false
    @State private var showFullResult = false
    @State private var showFullVerify = false
    @State private var installStep = "正在安装…"
    @State private var desktopRefreshNote = ""
    /// 手动刷新 PosterBoard：装完海报卡片没出来时点一下（跟管理页同款做法）。
    @State private var refreshBusy = false
    @State private var refreshNote = ""
    @State private var installProgress = 0.0
    /// 正在跑的安装任务，进度框里的"停止"按钮用它取消。
    @State private var installTask: Task<Void, Never>?
    /// 开启深景的结果提示（成功/失败都显示在本页，不跳深景页）。
    @State private var depthMessage = ""
    @State private var depthBusy = false
    /// 版本范围小窗：点“版本范围”按钮时从按钮上方冒出来，显示三个安装方式的支持范围。
    @State private var showSupportRange = false
    /// 旧格式转换询问：第一次装旧格式包时弹，问转还是按原样；答案记住后不再问。
    @State private var showConvertPrompt = false
    @State private var convertPromptDescriptor = ""
    /// iPad 预览图：当前包的锁屏全貌小图（手机竖屏比例），后台生成；iPhone 不用。
    @State private var previewImage: UIImage?

    /// 安装方式（分段控件）：直刷=逃逸直写；隧道=配对隧道写盘（27.2 上要先开好回环 VPN）；
    /// 通用=沙盒逃逸直写（iOS 17.0–27.3，26/27 未实测）；内核=内核链直写
    ///（iOS 17.0–17.7.x、18.0–18.7.1，留给其他设备或降级用）。
    private enum Method {
        case direct, tunnel, universal, kernel
    }
    @State private var method: Method = .direct
    @Namespace private var methodNS
    @State private var copiedDescriptor = false
    /// 图层信息默认折叠，点标题展开。
    @State private var showLayers = false
    @State private var methodBlockedNote = ""
    @State private var stoppingInstall = false

    /// iOS 27.3 起参照应用标「无可用通道」——直刷未必还走得通，只提醒不拦。
    private var directMayBeBlocked: Bool {
        let p = UIDevice.current.systemVersion.split(separator: ".").compactMap { Int($0) }
        guard p.count >= 2 else { return false }
        return p[0] > 27 || (p[0] == 27 && p[1] >= 3)
    }

    /// 本机系统版本号（27.2.1 → [27, 2, 1]）；读不到按空算。
    private var systemVersionParts: [Int] {
        UIDevice.current.systemVersion.split(separator: ".").compactMap { Int($0) }
    }

    /// 直刷支持 iOS 26.0–27.2（27.3 起参照应用标「无可用通道」）。
    /// 26.0–26.1 也能走：上游实现自述同款路子管 26.0–26.6.1，
    /// 咱家同款路子，门就从 26.2 放到 26.0。
    /// 27.2 beta 2 这个分界用版本号分不出来（beta 和正式版都是 27.2），
    /// 代码里按 27.3 起才算堵——27.2 上到底堵没堵，见上报里的不确定清单。
    private var directSupported: Bool {
        let p = systemVersionParts
        guard p.count >= 2 else { return false }
        if p[0] < 26 { return false }
        return !directMayBeBlocked
    }

    /// 隧道支持 iOS 18.0–27.2 beta 2，但 26.0–26.1 和 26.7.3 起（26 线内）不开。
    /// 他家 session 层就这么关的：26.0–26.1 是 local-only，26.7.3 上写进去
    /// 系统也不收录（实测 18 次都不生效）；17 上设备直接拒容器查找。
    /// 27.2 beta 3 起版本号分不出来（都是 27.2），代码里拦不住，表里写着。
    private var tunnelSupported: Bool {
        let p = systemVersionParts
        guard p.count >= 2 else { return false }
        if p[0] < 18 { return false }
        if p[0] > 27 { return false }
        if p[0] == 27 && p[1] >= 3 { return false }
        if p[0] == 26 && p[1] < 2 { return false }
        if p[0] == 26 && (p[1] > 7 || (p[1] == 7 && p.count >= 3 && p[2] >= 3)) { return false }
        return true
    }

    /// 通用支持 iOS 17.0–27.3（上游声明 15.0 起，App 最低 17.0；26/27 未实测）。
    /// 判定走安装入口那边的同一套，界面开不开跟装的时候认不认保持一致。
    private var universalSupported: Bool {
        KernelDirectInstaller.isUniversalSupported()
    }

    /// 各安装方式在本机系统版本上能不能用；不能用的带原因。
    /// 隧道有版本门（26.0–26.1、26.7.3 起不开），不在范围内的按灰。
    private func availability(of method: Method) -> (ok: Bool, reason: String?) {
        let version = UIDevice.current.systemVersion
        switch method {
        case .direct:
            if directSupported { return (true, nil) }
            if directMayBeBlocked {
                return (false, "直刷：本机 iOS \(version) 不支持直刷（iOS 27.3 起参照应用标「无可用通道」）。")
            }
            return (false, "直刷：本机 iOS \(version) 不支持直刷（直刷支持 iOS 26.0–27.2）。")
        case .tunnel:
            if tunnelSupported { return (true, nil) }
            return (false, "隧道：本机 iOS \(version) 不支持隧道（隧道支持 iOS 18.0–27.2 beta 2，26.0–26.1、26.7.3 起除外）。")
        case .universal:
            if universalSupported { return (true, nil) }
            return (false, "通用：本机 iOS \(version) 不支持通用通道（支持 iOS 17.0–27.3）。")
        case .kernel:
            if KernelExploit.isKernelChainSupported() { return (true, nil) }
            return (false, "内核：本机 iOS \(version) 不支持内核通道（支持 iOS 17.0–17.7.x、18.0–18.7.1）。")
        }
    }

    /// 分段下面的判定说明：每种方式两行——第一行是做法，第二行是支持范围。
    private var methodNote: String {
        let blocked = directMayBeBlocked
            ? "\n（注意：iOS 27.3 起参照应用标「无可用通道」，直刷未必装得上。）"
            : ""
        switch method {
        case .direct:
            return "直刷：不碰配对文件，不需要 VPN。\n支持：iOS 26.0–27.2" + blocked
        case .tunnel:
            let ready = state.hasPairingFile
                ? ""
                : "\n还没读到配对文件：先在状态页导入配对文件，再走隧道。"
            return "隧道：走配对隧道写盘，先开好回环 VPN 配对。\n支持：iOS 18.0–27.2 beta 2（26.0–26.1、26.7.3 起除外）" + ready
        case .universal:
            return "通用：沙盒逃逸直写，不用配对、不用 VPN。\n支持：iOS 17.0–27.3（26/27 未实测）"
        case .kernel:
            return "内核：内核链直写。\n支持：iOS 17.0–17.7.x、18.0–18.7.1"
        }
    }

    /// 图层行文案：认得出层名就显示层名；认不出但包里实际有 .ca 层，
    /// 就把真实文件列出来，不再报「无/空壳」；包里真没有才说没有。
    private func layerText(_ file: String?, emptyWord: String) -> String {
        if let file, !file.isEmpty { return file }
        let layers = state.packageInfo?.layerFiles ?? []
        if layers.isEmpty { return emptyWord }
        return "清单没写，包里实际有：" + layers.joined(separator: "、")
    }

    /// 备份路装完显示「刷新桌面」按钮（V2.7 起不再让用户重启手机：
    /// 装完自动注销桌面，没成再点这个手动刷）。
    private var showDesktopRefreshButton: Bool {
        installReport?.mode == .backup
    }

    /// 核对区折叠时只显示的一行摘要：描述符短号 + 注入/偏好/登记/刷新各一词。
    /// 备份路没有读回核对 / 登记那几项，折叠行只写模式；要不要重启看下面的结论行。
    private var verifySummaryLine: String {
        guard let report = installReport else { return "尚未安装，暂无核对结果。" }
        return "描述符 \(String(report.descriptorUUID.prefix(8))) · iOS \(UIDevice.current.systemVersion)"
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if let info = state.packageInfo {
                    if UIDevice.current.userInterfaceIdiom == .pad {
                        // iPad 预览：手机竖屏比例的小图居中放，不再铺满全屏。
                        Group {
                            if let previewImage {
                                Image(uiImage: previewImage)
                                    .resizable().scaledToFill()
                            } else {
                                RoundedRectangle(cornerRadius: 16)
                                    .fill(.quaternary)
                                    .overlay { Image(systemName: "photo").foregroundStyle(.secondary) }
                            }
                        }
                        .frame(width: 200, height: 200 * 19.5 / 9)
                        .clipShape(RoundedRectangle(cornerRadius: 16))
                        .frame(maxWidth: .infinity, alignment: .center)
                    }
                    VStack(alignment: .leading, spacing: 7) {
                        HStack {
                            Text("壁纸包信息").font(.subheadline.weight(.semibold))
                            Spacer()
                            Button {
                                UIPasteboard.general.string = info.descriptorUUID
                                copiedDescriptor = true
                                PolishHaptic.success()
                                Task {
                                    try? await Task.sleep(nanoseconds: 1_600_000_000)
                                    copiedDescriptor = false
                                }
                            } label: {
                                Label(copiedDescriptor ? "已复制" : "复制描述符",
                                      systemImage: copiedDescriptor ? "checkmark" : "doc.on.doc")
                                    .font(.caption2.weight(.semibold))
                                    .contentTransition(.symbolEffect(.replace))
                            }
                            .buttonStyle(PolishPressStyle())
                        }
                        row("名称", value(info))
                        row("文件大小", sizeText())
                        row("壁纸内容", "1 项")
                        row("导入时间", importDateText())
                        row("描述符", info.descriptorUUID)
                    }
                    .padding(12)
                    .polishCard()
                    .staggerAppear(index: 0)
                    VStack(alignment: .leading, spacing: 7) {
                        Button {
                            withAnimation(.spring(response: 0.38, dampingFraction: 0.82)) {
                                showLayers.toggle()
                            }
                        } label: {
                            HStack {
                                Text("图层信息").font(.subheadline.weight(.semibold))
                                Spacer()
                                Text(showLayers ? "收起" : "展开")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(.secondary)
                                Image(systemName: "chevron.down")
                                    .font(.caption2.weight(.bold))
                                    .foregroundStyle(.secondary)
                                    .rotationEffect(.degrees(showLayers ? 180 : 0))
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(PolishPressStyle())
                        if showLayers {
                            row("背景", layerText(info.backgroundFile, emptyWord: "无"))
                            row("漂浮", layerText(info.floatingFile, emptyWord: "无"))
                            row("前景", layerText(info.foregroundFile, emptyWord: "空壳"))
                        }
                    }
                    .padding(12)
                    .polishCard()
                    .staggerAppear(index: 1)
                    HStack(spacing: 8) {
                        Image(systemName: info.hasRenderingConfiguration ? "checkmark.seal.fill" : "seal")
                            .foregroundStyle(info.hasRenderingConfiguration ? .green : .secondary)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(info.hasRenderingConfiguration ? "已有深景开关" : "无深景开关")
                                .font(.caption.weight(.semibold))
                            Text(info.floatingHasClownfishPrefix ? "漂浮层已有深景前缀" : "漂浮层无深景前缀")
                                .font(.caption2).foregroundStyle(.secondary)
                        }
                        Spacer()
                    }
                    .padding(12)
                    .polishCard()
                    .staggerAppear(index: 2)

                    HStack(spacing: 10) {
                        Button(depthBusy ? "正在开启…" : "开启深景") { Task { await runEnableDepth() } }
                            .font(.subheadline.weight(.semibold)).foregroundStyle(.white)
                            .frame(maxWidth: .infinity).padding(.vertical, 11).clearGlassCapsule()
                            .buttonStyle(PolishPressStyle())
                            .disabled(state.packageData == nil || depthBusy)
                        Button("版本范围") { showSupportRange = true }
                            .font(.subheadline.weight(.semibold)).foregroundStyle(.white)
                            .frame(maxWidth: .infinity).padding(.vertical, 11).clearGlassCapsule()
                            .buttonStyle(PolishPressStyle())
                            .popover(isPresented: $showSupportRange) {
                                VersionRangeTableView()
                                    .presentationCompactAdaptation(.popover)
                            }
                    }
                    if !depthMessage.isEmpty {
                        Text(depthMessage)
                            .font(.caption).foregroundStyle(depthMessage.hasPrefix("开启失败") ? .red : .green)
                            .frame(maxWidth: .infinity, alignment: .center)
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        Text("安装方式").font(.subheadline.weight(.semibold))
                        HStack(spacing: 0) {
                            ForEach([(Method.direct, "直刷"), (.tunnel, "隧道"), (.universal, "通用"), (.kernel, "内核")], id: \.0) { item in
                                let ok = availability(of: item.0).ok
                                Button {
                                    if ok {
                                        // 液态切换：弹簧带一点过冲，药丸滑过去落稳时
                                        // 微微弹一下，像一滴玻璃滑到新选项上。
                                        withAnimation(.spring(response: 0.45, dampingFraction: 0.62)) {
                                            method = item.0
                                            methodBlockedNote = ""
                                        }
                                    } else {
                                        // 灰掉的也能点：只显示为什么不能用，不切换、不安装。
                                        methodBlockedNote = availability(of: item.0).reason ?? ""
                                    }
                                    PolishHaptic.tap()
                                } label: {
                                    Text(item.1)
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(ok ? (method == item.0 ? Color.white : Color.white.opacity(0.72)) : Color.gray)
                                        // 选中字微微放大，跟药丸滑动同一个弹簧。
                                        .scaleEffect(method == item.0 ? 1.06 : 1)
                                        .frame(maxWidth: .infinity)
                                        .frame(minHeight: 44)
                                        .background {
                                            if method == item.0 {
                                                // 选中药丸：清透无色玻璃，只有这里
                                                // 有光圈环绕，切换时整颗滑过去。
                                                ClearGlassCapsuleFill(wandering: false)
                                                    .overlay { FlowingGlassEdge(colors: [.white, .white]) }
                                                    .matchedGeometryEffect(id: "methodPill", in: methodNS)
                                            }
                                        }
                                        .contentShape(Capsule())
                                }
                                .buttonStyle(PolishPressStyle())
                                .accessibilityAddTraits(method == item.0 ? .isSelected : [])
                                .accessibilityHint(ok ? "" : "本机不支持，点看原因")
                            }
                        }
                        .padding(3)
                        // 分段外框里边完全透明：只留上亮下暗的镜面边认轮廓，
                        // 折射在选中药丸那颗透镜上，免得两层玻璃叠着发闷。
                        .overlay {
                            Capsule().stroke(
                                LinearGradient(colors: [.white.opacity(0.38),
                                                        .white.opacity(0.08),
                                                        .white.opacity(0.18)],
                                               startPoint: .top, endPoint: .bottom),
                                lineWidth: 1)
                        }
                        .onAppear {
                            // 默认选的是直刷；本机版本不支持直刷时，
                            // 一进来就换成第一个能用的，别停在灰掉的选项上。
                            if !availability(of: method).ok,
                               let first = [Method.direct, .tunnel, .universal, .kernel]
                                .first(where: { availability(of: $0).ok }) {
                                method = first
                            }
                        }
                        Text(methodBlockedNote.isEmpty ? methodNote : methodBlockedNote)
                            .font(.caption)
                            .foregroundStyle(methodBlockedNote.isEmpty ? Color.secondary : Color.orange)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(minHeight: 34, alignment: .topLeading)
                            .animation(.easeOut(duration: 0.2), value: methodBlockedNote)
                    }
                    Button {
                        installTask = Task { await runInstall() }
                        PolishHaptic.tap()
                    } label: {
                        HStack(spacing: 8) {
                            if installing {
                                ProgressView().tint(.white).controlSize(.small)
                                Text("正在安装…")
                            } else {
                                Image(systemName: "arrow.down.circle.fill")
                                Text("安装壁纸")
                            }
                        }
                        .font(.headline)
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 14)
                        // 安装按钮暗胶囊：跟详情页其他按钮一起调暗，
                        // 只有安装方式选中项保持清透流光。
                        .background { DimCapsuleFill() }
                        .opacity(state.packageData == nil ? 0.45 : 1)
                    }
                    .buttonStyle(PolishPressStyle())
                    // 不配对也能装：按钮只看包和安装状态。
                    .disabled(state.packageData == nil || installing)
                    Button {
                        runManualRefresh()
                    } label: {
                        Label(refreshBusy ? "正在刷新…" : "刷新 PosterBoard",
                              systemImage: "arrow.clockwise")
                            .font(.subheadline.weight(.semibold)).foregroundStyle(.white)
                            .frame(maxWidth: .infinity).padding(.vertical, 11).clearGlassCapsule()
                    }
                    .buttonStyle(PolishPressStyle())
                    .disabled(refreshBusy)
                    if !refreshNote.isEmpty {
                        Text(refreshNote)
                            .font(.caption).foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .center)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if !installResult.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Text("安装结果").font(.caption).foregroundStyle(.secondary)
                                Spacer()
                                Button(showFullResult ? "收起" : "展开全部") { withAnimation(.spring(response: 0.4, dampingFraction: 0.85)) { showFullResult.toggle() } }
                                    .font(.caption)
                            }
                            Text(installResult)
                                .font(.caption)
                                .lineLimit(showFullResult ? nil : 1)
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .padding(12)
                        .polishCard(cornerRadius: 12)
                    }
                    if !state.statusMessage.isEmpty {
                        Text(state.statusMessage).foregroundStyle(.red).font(.caption)
                            .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text("核对已安装").font(.headline)
                            Spacer()
                            Button(showFullVerify ? "收起" : "展开全部") { withAnimation(.spring(response: 0.4, dampingFraction: 0.85)) { showFullVerify.toggle() } }
                                .font(.caption)
                        }
                        if showFullVerify {
                        if let report = installReport {
                            Text("描述符：\(report.descriptorUUID)").font(.caption).textSelection(.enabled)
                            if let summary = report.backupSummary {
                                Text(summary).font(.caption).foregroundStyle(.secondary)
                            }
                            ForEach(report.injectResults.indices, id: \.self) { index in
                                let result = report.injectResults[index]
                                Text("\(shortTargetDir(result.targetParentDir))：\(result.ok ? "成功" : "失败")\(result.error.map { "（\($0)）" } ?? "")").font(.caption).textSelection(.enabled)
                            }
                            Text("偏好写入：\(report.preferencesWritten ? "成功" : "未写入")").font(.caption)
                            ForEach(report.verifyResults.indices, id: \.self) { index in
                                let v = report.verifyResults[index]
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("读回核对 \(shortTargetDir(v.targetParentDir))：").font(.caption).textSelection(.enabled)
                                    if v.channelUnavailable {
                                        Text("读回通道不可用（系统不放行容器直读），核对不到目标，不代表描述符缺失。\(v.error ?? "")").font(.caption).foregroundStyle(.secondary)
                                    } else {
                                        Text("描述符目录：\(v.descriptorDirExists ? "在" : "缺失")\(v.descriptorDirEntries.map { "（\($0) 项）" } ?? "")；Wallpaper.plist：\(v.wallpaperPlistExists ? "在" : "缺失")\(v.wallpaperPlistSize.map { "（\($0) 字节）" } ?? "")；标识文件：\(v.identifierExists ? "在" : "缺失")\(v.identifierContent.map { "（内容 \($0)）" } ?? "")").font(.caption).textSelection(.enabled)
                                        if let err = v.error {
                                            Text(err).font(.caption).foregroundStyle(.secondary)
                                        }
                                    }
                                }
                            }
                            if let reg = report.registration {
                                Text("登记：远程记录 \(reg.remoteRecords) 条、包记录 \(reg.packageRecords) 条、名称 \(reg.names) 条\(reg.error.map { "（\($0)）" } ?? "")").font(.caption)
                            }
                            if let refresh = report.refresh {
                                if refresh.confirmed {
                                    Text("进程刷新：已确认 PosterBoard 进程已重启（旧 pid \(refresh.oldPid.map { "\($0)" } ?? "?") → 新 pid \(refresh.newPid.map { "\($0)" } ?? "?")，重连验证 pid \(refresh.verifiedPid.map { "\($0)" } ?? "?")）。").font(.caption)
                                } else {
                                    Text("进程刷新：未确认\(refresh.error.map { "（\($0)）" } ?? "")").font(.caption).foregroundStyle(.secondary)
                                }
                                Text("图库里有没有：未验证——去锁屏长按进图库看，出现后再点设为墙纸组合。").font(.caption).foregroundStyle(.secondary)
                            }
                            if !report.verifyResults.isEmpty && report.verifyResults.allSatisfy({ $0.allPresent }) {
                                Text("已在设备上核对到：每个目标的描述符目录、Wallpaper.plist、标识文件均在。").font(.caption)
                            } else if report.verifyResults.contains(where: { !$0.channelUnavailable }) {
                                Text("读回核对有缺失：写盘成功不代表图库已列出，缺失项见上面。").font(.caption).foregroundStyle(.secondary)
                            }
                        } else {
                            Text("尚未安装，暂无核对结果。写盘成功不代表图库已列出。").font(.caption).foregroundStyle(.secondary)
                        }
                        // V3.0 起成功也铺日志：新通道未实测，测试时要对着看每一步。
                        if !installLogText.isEmpty {
                            VStack(alignment: .leading, spacing: 8) {
                                HStack {
                                    Text("安装日志（可长按复制）").font(.caption).foregroundStyle(.secondary)
                                    Spacer()
                                    Button("复制日志") {
                                        UIPasteboard.general.string = installLogText
                                        PolishHaptic.success()
                                    }
                                    .font(.caption)
                                    Button(showFullLog ? "收起" : "展开全部") { withAnimation(.spring(response: 0.4, dampingFraction: 0.85)) { showFullLog.toggle() } }
                                        .font(.caption)
                                }
                                Text(showFullLog ? installLogText : logPreviewText)
                                    .font(.caption)
                                    .textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .padding(12)
                            .polishCard(cornerRadius: 12)
                        }
                        } else {
                            Text(verifySummaryLine).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                    if showDesktopRefreshButton {
                        Text("安装成功，再去锁屏长按进图库核对新壁纸是否出现，出现后再点设为墙纸组合。")
                            .font(.caption).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        // V2.7 起装完不再让用户重启手机：装完已自动注销桌面一次，
                        // 没成（图库里还没出现）再点这个手动刷一次。
                        VStack(alignment: .leading, spacing: 8) {
                            Text("装完已自动刷新桌面。还没进图库就点「刷新桌面」，桌面会黑一下自己回来（App 闪退属正常），回来后锁屏长按进图库看。")
                                .font(.caption).foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                            HStack {
                                Button("刷新桌面") {
                                    desktopRefreshNote = "网页已加载，桌面马上会黑一下自己回来。20 秒后桌面还在的话就是这招没成，再点一次。"
                                    DesktopRestart.trigger()
                                }
                            }.buttonStyle(.bordered)
                            if !desktopRefreshNote.isEmpty {
                                Text(desktopRefreshNote).font(.caption)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .textSelection(.enabled)
                            }
                        }
                    } else if let reason = installFailedReason {
                        Text("安装失败：\(reason)。再去锁屏长按进图库核对新壁纸是否出现，出现后再点设为墙纸组合；没出现就把诊断区的结果和日志发来排查。")
                            .font(.caption).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    } else {
                        Text("去锁屏长按进图库核对新壁纸是否出现，出现后再点设为墙纸组合；没出现就把诊断区的结果和日志发来排查。")
                            .font(.caption).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                } else if state.packageData != nil {
                    // 选了包但检查没过：显示这个包的名字和检查结果，
                    // 不再误显「还没选包」。原生包已在检查层放行，不走这里。
                    VStack(alignment: .leading, spacing: 8) {
                        Text(state.packageDisplayName ?? "壁纸包").font(.headline)
                        Text(state.packageError ?? "这个包检查没过，换个包试试。")
                            .foregroundStyle(.red)
                    }
                    .padding(12)
                    .polishCard()
                } else {
                    Text("还没选包：先回列表导入一个包。").foregroundStyle(.secondary)
                }
            }
            .padding()
            .padding(.bottom, 96)
            // iPad 上内容收进 560 宽居中列；iPhone 不变。
            .frame(maxWidth: UIDevice.current.userInterfaceIdiom == .pad ? 560 : .infinity)
            .frame(maxWidth: .infinity)
        }
        .background(AppBackgroundView())
        .navigationTitle("壁纸包详情")
        .task(id: state.packageInfo?.descriptorUUID) {
            // iPad 预览图后台生成：只在 iPad 上生成，iPhone 不用。
            guard UIDevice.current.userInterfaceIdiom == .pad,
                  let data = state.packageData else { return }
            let thumb = await Task.detached { ImportThumbnailMaker.make(from: data) }.value
            if let thumb, let image = UIImage(data: thumb) {
                previewImage = image
            }
        }
        .overlay {
            if installing {
                ZStack {
                    Color.black.opacity(0.4).ignoresSafeArea()
                    VStack(spacing: 12) {
                        ProgressView(value: installProgress)
                            .frame(width: 200)
                        Text(installStep)
                            .foregroundStyle(.white)
                        Text("\(Int(installProgress * 100))%")
                            .contentTransition(.numericText())
                            // #02：弹窗里的百分比和提示原来是次要灰，灰底上看不清，写死浅白字。
                            .font(.caption).foregroundStyle(.white.opacity(0.85))
                        Text("请稍等，不要退出").font(.caption).foregroundStyle(.white.opacity(0.85))
                        Button(stoppingInstall ? "正在停止…" : "停止") {
                            stoppingInstall = true
                            installTask?.cancel()
                        }
                        .buttonStyle(.bordered)
                        .frame(minHeight: 44)
                        .disabled(stoppingInstall)
                    }
                    .padding(28)
                    .modifier(LiquidGlassCard(cornerRadius: 28))
                    .overlay(RoundedRectangle(cornerRadius: 28).stroke(.white.opacity(0.25), lineWidth: 1))
                    .shadow(radius: 20)
                    .transition(.scale(scale: 0.94).combined(with: .opacity))
                }
                .transition(.opacity)
            }
        }
        .animation(.spring(response: 0.4, dampingFraction: 0.8), value: installing)
        .alert("这个包是旧格式", isPresented: $showConvertPrompt) {
            Button("转成新格式") { Task { await proceedInstallAfterConvertChoice(convert: true) } }
            Button("按原样安装", role: .cancel) { Task { await proceedInstallAfterConvertChoice(convert: false) } }
        } message: {
            Text("老包用的是 WWDC22 时代的布局，iOS 27 读不了：不转直接装，不会报错，但永远不显示。转成新格式、并按这台手机的屏幕放大再装就能显示。以后这个包都按这次的选择来。")
        }
    }

    private func row(_ key: String, _ value: String) -> some View {
        HStack(alignment: .top) {
            Text(key).font(.caption).foregroundStyle(.secondary)
            Spacer()
            Text(value).font(.caption).lineLimit(2)
                .truncationMode(.middle)
                .multilineTextAlignment(.trailing).textSelection(.enabled)
        }
    }

    /// 名称行：目录下载的包直接显示中文名；直接导入的文件，清理包里的技术名再显示。
    private func value(_ info: TendiesPackageInfo) -> String {
        if let name = state.packageDisplayName, !name.isEmpty { return name }
        var name = (info.wallpaperDirectory as NSString).lastPathComponent
        if name.hasSuffix(".wallpaper") { name = String(name.dropLast(".wallpaper".count)) }
        // 去编号前缀：7926.SpiderManDepth-... -> SpiderManDepth-...
        if let dot = name.firstIndex(of: ".") {
            let head = name[name.startIndex..<dot]
            if head.allSatisfy({ $0.isNumber }) { name = String(name[name.index(after: dot)...]) }
        }
        // 去尺寸后缀：-390w-844h@3x~iphone
        if let range = name.range(of: "-\\d+w-\\d+h@\\dx~iphone$", options: .regularExpression) {
            name.removeSubrange(range)
        }
        // 去深景后缀：SpiderManDepth -> SpiderMan
        if name.hasSuffix("Depth") { name = String(name.dropLast("Depth".count)) }
        return name.isEmpty ? info.descriptorUUID : name
    }

    private func sizeText() -> String {
        let bytes = state.packageData?.count ?? 0
        if bytes >= 1_000_000 { return String(format: "%.1f MB", Double(bytes) / 1_000_000.0) }
        return "\(bytes) 字节"
    }

    private func importDateText() -> String {
        guard let date = state.packageImportedAt else { return "本次导入" }
        let f = DateFormatter()
        f.dateFormat = "yyyy年M月d日 H:mm"
        return f.string(from: date)
    }

    /// 详情页直接安装：装完不重启桌面、不闪屏、不黑屏；返回成功只代表
    /// 写盘函数返回成功，不代表图库已列出。成功文案分两档：第一档是写盘结果，
    /// 第二档（目标落地已核对）只有读回核对全部通过时才出现；通道不可用或
    /// 有缺失时，第二档不出现，页面如实写通道不可用或缺失。
    /// 本页直接开启深景：拿当前包生成深景版，设为当前包，本页深景状态就变成“已有深景开关”，
    /// 不跳深景页；成功/失败都在本页提示一句。
    private func runEnableDepth() async {
        guard let data = state.packageData else { return }
        // 系统原生包没有壁纸清单、也不用深景：直接跳过说明，不误报结构不对。
        if ImportThumbnailMaker.isNativePackage(packageData: data) {
            depthMessage = "系统原生壁纸不用开启深景，可以直接点“安装壁纸”了。"
            return
        }
        depthBusy = true
        defer { depthBusy = false }
        do {
            let plain: Data
            if ZyLoveCrypto.isZyLove(data) {
                plain = try ZyLoveCrypto.decrypt(data)
            } else {
                plain = data
            }
            let out = try DepthPackageBuilder.addingDepthConfiguration(to: plain, zip: ZipFoundationAdapter())
            state.setPackage(out, displayName: state.packageDisplayName)
            // 包里没有漂浮层也放行（只补渲染配置、跳过改名），提示里说清楚：
            // 开关是加上了，但没层就没有浮出来的效果。
            depthMessage = "深景已开启，可以直接点“安装壁纸”了。"
        } catch is ZyLoveCrypto.Error {
            depthMessage = "开启失败：这个包解不开了，重新导入一次原包再试。"
        } catch let error as DepthPackageBuilder.Error {
            switch error {
            case .missingWallpaperPlist:
                depthMessage = "开启失败：包里找不到壁纸清单，结构不对。"
            case .missingFloatingFile:
                depthMessage = "开启失败：包里读不到壁纸清单内容，做不了深景。"
            case .badTemplate:
                depthMessage = "开启失败：内置模板坏了，把这条发我，我来修。"
            }
        } catch let error as ZipFoundationAdapter.AdapterError {
            switch error {
            case .notAnArchive:
                depthMessage = "开启失败：这个包不是标准压缩包，解不开，重新导入一次试试。"
            case .entryNotFound(let path):
                depthMessage = "开启失败：包里缺文件（\(path)），换个包试试。"
            }
        } catch {
            depthMessage = "开启失败：\(error.localizedDescription)"
        }
    }

    /// 通用/内核两档的安装入口：详细日志版，方便真机测试对着看。
    /// 每一步都记：开始（方式/系统/包）、进度步骤、成功或失败与耗时；
    /// 失败时把阶段详情、错误域和错误码都写进日志，界面结果也分开说，
    /// 不糊成一句“失败”。
    /// 两个通道入口已拆开：通用只走新通道、内核只走内核链，互不兜底，
    /// 日志里写清实际走的是哪条、卡在哪一步。
    private func runChannelInstall(mode: Method) async {
        let modeName = mode == .universal ? "通用" : "内核"
        let started = Date()
        let version = UIDevice.current.systemVersion
        let uuid = state.packageInfo?.descriptorUUID ?? "未知"
        let size = state.packageData?.count ?? 0
        InstallLog.shared.append("—— \(modeName)通道安装开始 ——")
        InstallLog.shared.append("\(modeName)：系统 iOS \(version)，包 \(uuid)，大小 \(size) 字节。")
        do {
            let summary = try await KernelDirectInstaller.install(
                packageData: state.packageData ?? Data(),
                displayName: state.packageInfo?.descriptorUUID,
                channel: mode == .universal ? .universal : .kernelOnly,
                onProgress: { step, fraction in
                    Task { @MainActor in
                        InstallLog.shared.append("\(modeName)：\(step)（\(Int(fraction * 100))%）")
                        installStep = step
                        installProgress = fraction
                    }
                })
            let secs = String(format: "%.1f", Date().timeIntervalSince(started))
            InstallLog.shared.append("\(modeName)：安装完成，耗时 \(secs) 秒。结果：\(summary)")
            // V3.0：跟直刷一样，装完发通知让图库重读，再拉海报应用弹卡片；
            // 叫不动退 posterboard:// 暗号（此前通用/内核装完不弹不刷新）。
            let sent = await Task.detached(priority: .userInitiated) {
                RestoreTest.notifyPosterBoardReread()
            }.value
            InstallLog.shared.append("\(modeName)：装完已发图库重读通知（已发：\(sent)）。")
            if PosterBoardLauncher.launch() {
                installResult = "安装成功（\(modeName)）：海报界面拉起来了——上滑关掉卡片，锁屏长按进图库查看。"
            } else if let posterBoardURL = URL(string: "posterboard://") {
                InstallLog.shared.append("\(modeName)：装完私有接口没叫动海报应用，退 posterboard:// 暗号。")
                installResult = "安装成功（\(modeName)）：正在拉起海报界面…"
                UIApplication.shared.open(posterBoardURL) { ok in
                    DispatchQueue.main.async {
                        if ok {
                            installResult = "安装成功（\(modeName)）：海报界面拉起来了——上滑关掉卡片，锁屏长按进图库查看。"
                        } else {
                            InstallLog.shared.append("\(modeName)：装完暗号也没叫动海报应用，靠通知刷新。")
                            installResult = "安装成功（\(modeName)）：海报没叫动，靠通知刷新——锁屏长按进图库看看装没装上。"
                            installLogText = InstallLog.shared.tail(160)
                        }
                    }
                }
            } else {
                installResult = "安装成功（\(modeName)）：海报没叫动，靠通知刷新——锁屏长按进图库看看装没装上。"
            }
        } catch {
            let secs = String(format: "%.1f", Date().timeIntervalSince(started))
            let detail = (error as? RestoreTest.StepError)?.detail
            let nsError = error as NSError
            InstallLog.shared.append("\(modeName)：安装失败，耗时 \(secs) 秒。")
            if let detail {
                InstallLog.shared.append("\(modeName)：失败阶段详情：\(detail)")
            }
            InstallLog.shared.append("\(modeName)：错误域 \(nsError.domain)，错误码 \(nsError.code)：\(error.localizedDescription)")
            var resultText = "\(modeName)通道没成：\(detail ?? error.localizedDescription)（详情看下面日志）"
            if !resultText.contains("应用失败异常诊断日志") {
                resultText += "\n\(KernelDirectInstaller.logLocationHint)"
            }
            if mode == .universal, Self.siriEntitlementMismatch() {
                resultText += "\n签名带 Siri 权限且包名跟证书对不上，个别系统会拒；重新签名时在「证书权限配置」里关掉 Siri 权限再试。"
            }
            installResult = resultText
            installFailedReason = detail ?? error.localizedDescription
        }
        installLogText = InstallLog.shared.tail(160)
    }


    /// 签名带 Siri 权限 + 包名与证书描述文件对不上（27.0.x 必被拒，其他系统个别会拒）。
    private static func siriEntitlementMismatch() -> Bool {
        // SecTask 不在 iOS 公开 SDK 里，运行时动态找；找不到就不提示。
        typealias CreateFn = @convention(c) (CFAllocator?) -> Unmanaged<CFTypeRef>?
        typealias CopyFn = @convention(c) (CFTypeRef, CFString, UnsafeMutablePointer<Unmanaged<CFError>?>?) -> Unmanaged<CFTypeRef>?
        guard let handle = dlopen("/System/Library/Frameworks/Security.framework/Security", RTLD_NOW),
              let createSym = dlsym(handle, "SecTaskCreateFromSelf"),
              let copySym = dlsym(handle, "SecTaskCopyValueForEntitlement") else { return false }
        let create = unsafeBitCast(createSym, to: CreateFn.self)
        let copy = unsafeBitCast(copySym, to: CopyFn.self)
        guard let task = create(nil)?.takeRetainedValue(),
              let siri = copy(task, "com.apple.developer.siri" as CFString, nil)?.takeRetainedValue(),
              (siri as? Bool) == true else { return false }
        guard let profilePath = Bundle.main.path(forResource: "embedded", ofType: "mobileprovision"),
              let data = try? Data(contentsOf: URL(fileURLWithPath: profilePath)),
              let text = String(data: data, encoding: .isoLatin1),
              let start = text.range(of: "<?xml"),
              let end = text.range(of: "</plist>"),
              let plistData = String(text[start.lowerBound..<end.upperBound]).data(using: .isoLatin1),
              let plist = try? PropertyListSerialization.propertyList(from: plistData, format: nil) as? [String: Any],
              let entitlements = plist["Entitlements"] as? [String: Any],
              let appID = entitlements["application-identifier"] as? String,
              let dot = appID.firstIndex(of: ".") else { return false }
        let profileBundle = String(appID[appID.index(after: dot)...])
        return profileBundle != Bundle.main.bundleIdentifier
    }

    private func runInstall() async {
        // 置灰的方式点不了；这里再拦一道（比如页面开着时系统版本变了），
        // 免得灰掉的方式走到安装里去。
        if !availability(of: method).ok, let reason = availability(of: method).reason {
            installResult = reason
            return
        }
        // 旧格式转换：iOS 27 起、开关开着、包是旧格式（WWDC22 单 ca 布局）时，先看记没记住选择；
        // 没记住就弹询问，等用户选了再继续；记住转的就先转成新格式、按这台手机屏幕放大再装。
        // 转换没成也不拦安装：记一条日志，按原样装。
        if state.autoConvertOldFormat, state.needsOldFormatConversion,
           let data = state.packageData,
           let info = state.packageInfo,
           TendiesPackage.isOldFormat(data, zip: ZipFoundationAdapter()) {
            if let remembered = state.rememberedConvertChoice(descriptorUUID: info.descriptorUUID) {
                if remembered {
                    do {
                        let (converted, report) = try WallpaperScaler.convertingOldFormatForDeviceScreen(
                            data, zip: ZipFoundationAdapter())
                        InstallLog.shared.append("老包转换：\(report.summary)")
                        state.setPackage(converted, displayName: state.packageDisplayName)
                    } catch {
                        InstallLog.shared.append("老包转换没成（\(error.localizedDescription)），按原样装。")
                    }
                }
            } else {
                convertPromptDescriptor = info.descriptorUUID
                showConvertPrompt = true
                return
            }
        }
        installing = true
        stoppingInstall = false
        installStep = "正在准备安装包…"
        installProgress = 0
        installResult = ""
        installReport = nil
        installFailedReason = nil
        installLogText = ""
        defer { installing = false }
        let channel: InstallChannel
        switch method {
        case .direct: channel = .direct
        case .tunnel: channel = .tunnel
        case .universal, .kernel:
            // 通用/内核：独立通道，不走下面的隧道/直刷分流。
            await runChannelInstall(mode: method)
            return
        }
        if let report = try? await state.installWithReport(
            host: "10.7.0.1", forceRefresh: true, channel: channel, onProgress: { step, fraction in
            Task { @MainActor in
                installStep = step
                installProgress = fraction
            }
        }) {
            installReport = report
            installLogText = InstallLog.shared.tail(60)
            if channel == .tunnel {
                // 隧道结果：读回核对按通道可信度分话术，不把话说满。
                var note = "安装成功（隧道）"
                if report.verifyResults.contains(where: { $0.channelUnavailable }) {
                    note += "：读回通道不可用，写没写进设备没法现场核实——去锁屏图库看，没有就把日志发来。"
                } else if !report.verifyResults.isEmpty, report.verifyResults.allSatisfy({ $0.allPresent }) {
                    note += "：读回核对在册，描述符已在商店目录里。"
                } else {
                    note += "：读回核对没过，描述符缺了东西——把日志发来看。"
                }
                // V2.9.2：装完先拉海报应用，卡片弹出来（V2.9.1 改错了文件，
                // InstallView 是死页面，弹卡片逻辑一次也没跑过）。叫不动再按
                // 原来的做法：刷新没确认就注销桌面。
                if PosterBoardLauncher.launch() {
                    note += "海报界面拉起来了——上滑关掉卡片，锁屏长按进图库查看。"
                } else if report.refresh?.confirmed != true {
                    // 隧道刷新没确认：V2.7 起自动注销桌面（WebKit 注销桌面），
                    // 不再让用户重启手机。
                    InstallLog.shared.append("restore: 隧道装完刷新没确认，自动注销桌面。")
                    DesktopRestart.trigger()
                    note += "桌面正在刷新，回来后锁屏长按进图库查看。"
                }
                installResult = note
                return
            }
            // 直刷统一一条路：成功只写四个字，载荷数、描述符这些长日志留在日志框里。
            installResult = "安装成功（直刷）"
            // V2.9.2：装完先拉海报应用，卡片弹出来（V2.9.1 改错了文件，
            // InstallView 是死页面，弹卡片逻辑一次也没跑过）。叫不动退
            // posterboard:// 暗号；暗号也不行、刷新又没确认，才注销桌面兜底
            // ——注销桌面会把刚拉起来的海报应用杀掉，所以只在拉不起来时才走。
            // 刷新已确认时不注销桌面，只报卡片弹没弹出来。
            if PosterBoardLauncher.launch() {
                installResult = "安装成功（直刷）：海报界面拉起来了——上滑关掉卡片，锁屏长按进图库查看。"
            } else if let posterBoardURL = URL(string: "posterboard://") {
                InstallLog.shared.append("restore: 直刷装完私有接口没叫动海报应用，退 posterboard:// 暗号。")
                installResult = "安装成功（直刷）：正在拉起海报界面…"
                UIApplication.shared.open(posterBoardURL) { ok in
                    DispatchQueue.main.async {
                        if ok {
                            installResult = "安装成功（直刷）：海报界面拉起来了——上滑关掉卡片，锁屏长按进图库查看。"
                        } else {
                            InstallLog.shared.append("restore: 直刷装完暗号也没叫动海报应用。")
                            if report.refresh?.confirmed != true {
                                Task {
                                    let sent = await Task.detached(priority: .userInitiated) {
                                        RestoreTest.notifyPosterBoardReread()
                                    }.value
                                    InstallLog.shared.append("restore: 直刷装完刷新没确认，自动注销桌面（通知已发：\(sent)）。")
                                    DesktopRestart.trigger()
                                    installResult = "安装成功（直刷）：海报没叫动，桌面正在刷新，回来后锁屏长按进图库查看。"
                                    installLogText = InstallLog.shared.tail(60)
                                }
                            } else {
                                installResult = "安装成功（直刷）：海报没叫动——锁屏长按进图库看看装没装上。"
                            }
                        }
                    }
                }
            } else {
                installResult = "安装成功（直刷）：海报没叫动——锁屏长按进图库看看装没装上。"
            }
        } else if Task.isCancelled {
            // 用户点了停止（`try?` 把取消错误吞成了 nil）。
            installResult = "已停止"
            installLogText = InstallLog.shared.tail(60)
        } else if !state.statusMessage.isEmpty {
            // 安装失败：结果区写失败原因，核对区也进失败那版。
            installResult = state.statusMessage
            installFailedReason = installFailureReason(from: state.statusMessage)
            installLogText = InstallLog.shared.tail(60)
        } else if state.statusMessage.isEmpty {
            installResult = "安装未完成：再试一次；还不行就看提示和下面日志框里的原因。"
        }
    }

    /// 手动刷新 PosterBoard（详情页）：跟管理页同款做法——先发通知让图库重读，
    /// 再拉海报应用，都不行退 posterboard:// 暗号；结果写进 refreshNote。
    private func runManualRefresh() {
        guard !refreshBusy else { return }
        refreshBusy = true
        refreshNote = "正在刷新…"
        Task {
            let sent = await Task.detached(priority: .userInitiated) {
                RestoreTest.notifyPosterBoardReread()
            }.value
            if PosterBoardLauncher.launch() {
                refreshNote = "海报界面拉起来了——上滑关掉它，锁屏长按进图库查看"
                refreshBusy = false
            } else if let posterBoardURL = URL(string: "posterboard://") {
                InstallLog.shared.append("detail: 私有接口没叫动海报应用，退 posterboard:// 暗号。")
                UIApplication.shared.open(posterBoardURL) { ok in
                    DispatchQueue.main.async {
                        if ok {
                            refreshNote = "海报界面拉起来了——上滑关掉它，锁屏长按进图库查看"
                        } else {
                            InstallLog.shared.append("detail: 暗号也没叫动，靠通知自己刷新。")
                            refreshNote = sent
                                ? "海报没叫动，靠通知刷新，卡片一般立刻对上。没变化再点一次。"
                                : "海报没叫动，通知也没发出去（见安装日志）。再点一次。"
                        }
                        refreshBusy = false
                    }
                }
            } else {
                refreshNote = sent
                    ? "海报没叫动，靠通知刷新，卡片一般立刻对上。没变化再点一次。"
                    : "海报没叫动，通知也没发出去（见安装日志）。再点一次。"
                refreshBusy = false
            }
        }
    }

    /// 旧格式询问后继续安装：记住选择；选转就先转成新格式、按这台手机屏幕放大再装，
    /// 选原样就直接装。转换没成也不拦安装：记一条日志，按原样装。
    private func proceedInstallAfterConvertChoice(convert: Bool) async {
        state.rememberConvertChoice(descriptorUUID: convertPromptDescriptor, convert: convert)
        if convert, let data = state.packageData {
            do {
                let (converted, report) = try WallpaperScaler.convertingOldFormatForDeviceScreen(
                    data, zip: ZipFoundationAdapter())
                InstallLog.shared.append("老包转换：\(report.summary)")
                state.setPackage(converted, displayName: state.packageDisplayName)
            } catch {
                InstallLog.shared.append("老包转换没成（\(error.localizedDescription)），按原样装。")
            }
        }
        await runInstall()
    }

    /// 折叠时框里只显示日志最后 3 行，点展开看全部。
    private var logPreviewText: String {
        let lines = installLogText.split(separator: "\n", omittingEmptySubsequences: false)
        return lines.suffix(3).joined(separator: "\n")
    }

    /// 安装失败原因：statusMessage 是“备份安装失败：<原因>”或“隧道安装失败：<原因>”，
    /// 核对区只留 <原因>。
    private func installFailureReason(from statusMessage: String) -> String {
        if let range = statusMessage.range(of: "备份安装失败：") {
            return String(statusMessage[range.upperBound...])
        }
        if let range = statusMessage.range(of: "隧道安装失败：") {
            return String(statusMessage[range.upperBound...])
        }
        return statusMessage
    }

    private func shortTargetDir(_ path: String) -> String {
        if let range = path.range(of: "Extensions/") {
            return String(path[range.lowerBound...])
        }
        return path
    }
}

/// 圆角卡片底：iOS 26+ 液态玻璃，低版本回退半透明白。
/// 磨砂（毛玻璃）彻底去掉，这里不用任何 Material。
private struct LiquidGlassCard: ViewModifier {
    let cornerRadius: CGFloat
    func body(content: Content) -> some View {
        Group {
            if #available(iOS 26.0, *) {
                content.glassEffect(.clear, in: RoundedRectangle(cornerRadius: cornerRadius))
            } else {
                content
                    .background(Color.white.opacity(0.06))
                    .clipShape(RoundedRectangle(cornerRadius: cornerRadius))
            }
        }
        // 卡片在滚动里，只留静态透镜高光，不抢滚动手势。
        .lensGlass(RoundedRectangle(cornerRadius: cornerRadius), interactive: false)
    }
}

/// 版本对照表：三个安装方式在各系统版本上的支持情况（✓ 能用，✕ 不能用）。
/// 点“版本范围”按钮时从按钮上方冒出来的小窗里显示这个表。
struct VersionRangeTableView: View {
    /// 表格行：优先服务器配置（version.json 的 support 节），没拉到用内置表。
    var rows: [SupportRangeRow] = MirrorConfig.support

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 0) {
                Text("系统版本").frame(maxWidth: .infinity, alignment: .leading)
                Text("直刷").frame(width: 44)
                Text("隧道").frame(width: 44)
                Text("通用").frame(width: 44)
                Text("内核").frame(width: 44)
            }
            .font(.subheadline).foregroundStyle(.secondary)
            Divider()
            ForEach(rows) { row in
                HStack(spacing: 0) {
                    Text(row.version).frame(maxWidth: .infinity, alignment: .leading)
                    mark(row.direct).frame(width: 44)
                    mark(row.tunnel).frame(width: 44)
                    mark(row.universal).frame(width: 44)
                    mark(row.kernel).frame(width: 44)
                }
                .font(.subheadline)
                .padding(.vertical, 7)
                Divider()
            }
            Text("通用通道在 iOS 26/27 上未真机实测。")
                .font(.caption).foregroundStyle(.secondary)
                .padding(.top, 8)
        }
        .padding()
        .frame(width: min(348, UIScreen.main.bounds.width - 32))
        .modifier(LiquidGlassCard(cornerRadius: 16))
    }

    @ViewBuilder
    private func mark(_ ok: Bool) -> some View {
        if ok {
            Text("✓").foregroundStyle(.green).fontWeight(.bold)
        } else {
            Text("✕").foregroundStyle(.red).fontWeight(.bold)
        }
    }
}
