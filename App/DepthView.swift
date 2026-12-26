// DepthView.swift
// 管理页：刷入记录管理（按回执删）+ 进群入口。
// 深景包制作流程已按用户要求从本页拿掉（生成/分享/设为当前包/安装）。

import Foundation
import SwiftUI
import UIKit

struct DepthView: View {
    /// 管理员门控：导出已装壁纸和批量导入都要先登录，登录后才显示入口。
    @EnvironmentObject private var accountStore: AccountStore
    @State private var showAdminLogin = false
    /// 账号入口（V2.9.7：原目录页右上角头像挪到这里）：管理员登录 + GitHub 钥匙。
    @State private var showAccount = false
    /// 群友上传壁纸（所有人可用，选包分享给管理员审核）。
    @State private var showSubmit = false

    var body: some View {
        NavigationStack {
            ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                // 账号：点开登入 / 已登入后改 GitHub 钥匙（原目录页右上角头像挪到这里）。
                Button {
                    showAccount = true
                } label: {
                    HStack(spacing: 10) {
                        PolishIconBadge(systemName: "person.circle")
                        VStack(alignment: .leading, spacing: 4) {
                            Text("账号").font(.headline)
                            Text(accountStore.currentUser.map { "已登录：\($0)" } ?? "管理员登录")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    .padding(12)
                    .polishCard(cornerRadius: 14)
                }
                .buttonStyle(PolishPressStyle())
                .sheet(isPresented: $showAccount) {
                    AccountView(store: accountStore)
                }
                // 用户登入：点开二级页，能登录能注册。
                NavigationLink {
                    UserLoginView()
                } label: {
                    HStack(spacing: 10) {
                        PolishIconBadge(systemName: "person.crop.circle.badge.checkmark")
                        Text("用户登入").foregroundStyle(.primary)
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    .padding(12)
                    .polishCard(cornerRadius: 14)
                }
                .buttonStyle(PolishPressStyle())
                // 刷入记录（参照做法入口）：管理页里看装过哪些、按回执删。
                VStack(alignment: .leading, spacing: 8) {
                    Text("刷入记录").font(.headline)
                    NavigationLink {
                        ReceiptManageView()
                    } label: {
                        HStack(spacing: 10) {
                            PolishIconBadge(systemName: "square.stack.3d.up")
                            Text("管理刷入的壁纸").foregroundStyle(.primary)
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        .padding(12)
                        .polishCard(cornerRadius: 14)
                    }
                    .buttonStyle(PolishPressStyle())
                }
                // 群友上传壁纸：所有人可用，不走管理员门控。
                Button {
                    showSubmit = true
                } label: {
                    HStack {
                        PolishIconBadge(systemName: "square.and.arrow.up")
                        VStack(alignment: .leading, spacing: 4) {
                            Text("上传壁纸").font(.headline)
                            Text("好壁纸分享给群友，审核后进目录").font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Image(systemName: "chevron.right").foregroundStyle(.secondary).font(.caption)
                    }
                    .padding(12)
                    .polishCard()
                }
                .buttonStyle(PolishPressStyle())
                .sheet(isPresented: $showSubmit) {
                    SubmitWallpaperView()
                }
                // 下载排行公开入口：不用登入也能看；管理员区原入口保留，
                // 两处进的是同一看板、同一数据。
                NavigationLink(destination: DownloadRankingView()) {
                    HStack {
                        PolishIconBadge(systemName: "chart.bar")
                        VStack(alignment: .leading, spacing: 4) {
                            Text("下载排行").font(.headline)
                            Text("按下载次数排行，不用登入也能看").font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Image(systemName: "chevron.right").foregroundStyle(.secondary).font(.caption)
                    }
                    .padding(12)
                    .polishCard()
                }
                .buttonStyle(PolishPressStyle())
                // 管理员区：导出已装壁纸 + 批量导入壁纸包（都从状态页搬过来 / 新加）。
                // 登入状态读共用 store：在导航栏登过，这里直接认；登入一成功入口立刻换成导出。
                if accountStore.currentUser != nil {
                    NavigationLink(destination: ExportFlowView(initiallyUnlocked: true)) {
                        HStack {
                            PolishIconBadge(systemName: "square.and.arrow.up.on.square")
                            VStack(alignment: .leading, spacing: 4) {
                                Text("导出已装壁纸").font(.headline)
                                Text("把已装壁纸导出为 .tendies").font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Image(systemName: "chevron.right").foregroundStyle(.secondary).font(.caption)
                        }
                        .padding(12)
                        .polishCard()
                    }
                    .buttonStyle(PolishPressStyle())
                    // 下载排行看板（公开入口+管理员区同一看板）：按下载次数看哪张最受欢迎。
                    NavigationLink(destination: DownloadRankingView()) {
                        HStack {
                            PolishIconBadge(systemName: "chart.bar")
                            VStack(alignment: .leading, spacing: 4) {
                                Text("下载排行").font(.headline)
                                Text("按下载次数排行，置顶的标出来").font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Image(systemName: "chevron.right").foregroundStyle(.secondary).font(.caption)
                        }
                        .padding(12)
                        .polishCard()
                    }
                    .buttonStyle(PolishPressStyle())
                } else {
                    Button {
                        showAdminLogin = true
                    } label: {
                        HStack {
                            PolishIconBadge(systemName: "lock.shield")
                            VStack(alignment: .leading, spacing: 4) {
                                Text("导出已装壁纸").font(.headline)
                                Text("登录后才能用导出已装壁纸").font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Image(systemName: "chevron.right").foregroundStyle(.secondary).font(.caption)
                        }
                        .padding(12)
                        .polishCard()
                    }
                    .buttonStyle(PolishPressStyle())
                    .sheet(isPresented: $showAdminLogin) {
                        AdminLoginView {
                            showAdminLogin = false
                        }
                    }
                }
                // 扫描（原清理缓存）：所有人可见，不走管理员门控；
                // 进页面不自动扫，点了「扫描」才扫。
                NavigationLink(destination: CacheCleanerView()) {
                    HStack {
                        PolishIconBadge(systemName: "magnifyingglass")
                        VStack(alignment: .leading, spacing: 4) {
                            Text("扫描").font(.headline)
                            Text("扫描各 App 的缓存和临时文件，点了才扫").font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Image(systemName: "chevron.right").foregroundStyle(.secondary).font(.caption)
                    }
                    .padding(12)
                    .polishCard()
                }
                .buttonStyle(PolishPressStyle())
                // QQ 群：企鹅图标 + “壁纸交流群”流光字，点整条都进群。
                QQGroupBar()
            }
            .padding()
            .padding(.bottom, UIDevice.current.userInterfaceIdiom == .pad ? 76 : 0)
            }
            .background(AppBackgroundView())
            .navigationTitle("管理")
        }
    }
}

// MARK: - 商店实时枚举（V1.44，参照做法）

/// 手写左滑删除（ScrollView 里系统 swipeActions 不生效）：
/// 往左拖露出红色删除键，滑过一半就停住，点删除弹确认；松手不到一半弹回去。
private struct SwipeToDelete<Content: View>: View {
    let onDelete: () -> Void
    @ViewBuilder let content: () -> Content
    @State private var offset: CGFloat = 0
    @State private var revealed = false
    private let deleteWidth: CGFloat = 84

    var body: some View {
        ZStack(alignment: .trailing) {
            Button {
                onDelete()
                revealed = false
                withAnimation(.spring()) { offset = 0 }
            } label: {
                Text("删除")
                    .font(.subheadline.weight(.semibold)).foregroundStyle(.white)
                    .frame(width: deleteWidth - 4)
                    .frame(maxHeight: .infinity)
            }
            .background(Color.red, in: RoundedRectangle(cornerRadius: 10))
            .opacity(offset < -8 ? 1 : 0)
            content()
                .offset(x: offset)
                .highPriorityGesture(
                    DragGesture(minimumDistance: 24)
                        .onChanged { v in
                            let base: CGFloat = revealed ? -deleteWidth : 0
                            offset = min(0, max(-deleteWidth, base + v.translation.width))
                        }
                        .onEnded { _ in
                            revealed = offset < -deleteWidth / 2
                            withAnimation(.spring()) { offset = revealed ? -deleteWidth : 0 }
                        }
                )
        }
    }
}

/// 实时扫出来的一个在册描述符（参照做法口径）：不管是谁刷的、
/// 有没有回执，商店里在册就列出来。回执对上的把包名带上。
private struct LiveDescriptor: Identifiable {
    let uuid: String
    let extensionID: String
    let structureVersion: String
    let fullPath: String
    /// 文件创建时间：分「系统同期」和「后来装的」用（按时间推断，不是官方标记）。
    var creationDate: Date?
    /// 回执账本里对得上的那条（可能没有）。
    var receipt: InstallReceipt?
    var id: String { fullPath }

    /// 用户能看懂的名字：回执有包名用包名；没有按扩展叫。
    var displayName: String {
        if let pkg = receipt?.packageName { return pkg }
        switch extensionID {
        case PosterBoard.collectionsExtension: return "系统合集海报（未记账）"
        case PosterBoard.mercuryExtension: return "系统环境海报（未记账）"
        case PosterBoard.photosExtension: return "系统照片海报（未记账）"
        default:
            if extensionID.hasPrefix("com.apple.ClockPoster") { return "系统时钟海报（未记账）" }
            return "\(extensionID)（未记账）"
        }
    }

    /// 系统自带扩展：时钟、环境（Mercury）、照片、合集。
    var isSystemExtension: Bool {
        extensionID.hasPrefix("com.apple.ClockPoster")
            || extensionID == PosterBoard.mercuryExtension
            || extensionID == PosterBoard.photosExtension
            || extensionID == PosterBoard.collectionsExtension
    }
}

/// 按实时路径删（参照做法，V1.44 抄）。
/// 老办法按回执里记的路径删：商店换代、描述符一搬家，老路径就作废了，
/// 结果是「说删了其实还在」。参照的做法是每次管理页都现场扫商店，
/// 删除也按扫到的当前路径来——路径永远是最新的，不存在删空。
/// 扫描已搬到导出页那套 DirectStoreExporter.scanStore（两边同一份名单），
/// 这里只剩按实时路径删。
private enum ManagedWallpaperStore {
    /// 按实时路径删一个在册描述符。三道保险照 deleteByReceipt 的规矩：
    /// 路径必须在商店目录里且以 descriptors/<UUID> 收尾；逃逸拿到写通行证
    /// 才动手；删完重新枚举，真不在了才算数。回执对上的顺手清账。
    static func deleteLive(_ entry: LiveDescriptor,
                           log: @escaping (String) -> Void = { InstallLog.shared.append($0) }
    ) -> (message: String, removed: Bool) {
        let fm = FileManager.default
        // 保险一：路径必须是当前商店里的这个描述符。
        guard entry.fullPath.contains("PRBPosterExtensionDataStore/"),
              entry.fullPath.hasSuffix("/descriptors/\(entry.uuid)") else {
            log("实时删除：路径不在商店目录里，拒绝删除。")
            return ("路径不在商店目录里，拒绝删除。", false)
        }
        // 保险二：逃逸拿写通行证（对描述符的父目录，和按回执删一个路数）。
        let parent = (entry.fullPath as NSString).deletingLastPathComponent
        let escape = DirectWriteEscape.consume(target: parent, log: { log($0) })
        // 两条路都用：逃逸被拒就走通用令牌领权，通了照样删。
        if escape.handle == nil {
            log("删除：逃逸没成（\(escape.failReason ?? "原因见日志")），改走通用令牌路。")
            guard UniversalChannel.establishAccess(log: log) else {
                return ("删除没成：沙箱逃逸没成（\(escape.failReason ?? "原因见日志")）。", false)
            }
        }
        defer { if let escapeHandle = escape.handle { DirectWriteEscape.release(escapeHandle) } }
        // 本来就不在了：可能刚才已删过。清掉回执，如实记账。
        guard fm.fileExists(atPath: entry.fullPath) else {
            if let r = entry.receipt { InstallReceiptStore.removeAll(descriptorUUID: r.descriptorUUID) }
            log("实时删除：目录已经不在商店里，回执记录已清理。")
            return ("目录已经不在商店里（可能刚才删过），账本记录已顺手清理。", true)
        }
        do {
            try fm.removeItem(atPath: entry.fullPath)
        } catch {
            log("实时删除：删除没成（\(error.localizedDescription)）。")
            return ("删除没成：\(error.localizedDescription)。再试一次，还不行看安装日志。", false)
        }
        // 保险三：删完重新枚举，删干净了才算数。
        if fm.fileExists(atPath: entry.fullPath) {
            log("实时删除：删除后仍然能看到这个目录，没有确认删除。")
            return ("删除后仍然能看到这个目录，没有确认删除。再试一次，还不行看安装日志。", false)
        }
        if let r = entry.receipt { InstallReceiptStore.removeAll(descriptorUUID: r.descriptorUUID) }
        log("实时删除：已删除并在本机核验，\(entry.uuid) 的描述符已不在商店里。")
        return ("已删除并在本机核验：这张壁纸已不在商店里。上滑关掉海报应用（或刷新桌面）后生效。", true)
    }
}

/// 管理刷入的壁纸（参照做法页，V1.44 起）：列表不再来自回执账本，
/// 而是每次进来实时扫本机商店（逃逸只读翻 PRBPosterExtensionDataStore
/// 全部版本/扩展的 descriptors），在册就列，不管是谁刷的、有没有回执；
/// 删除也按扫到的当前路径来，回执对上的删完顺手清账。实时扫没成
///（定位不到容器/拿不到通行证）时降级按账本显示，跟老版一样。
/// 管理页刷入列表里一张的封面小图（跟导入页卡片一样的图，导入库里抠的）。
/// 封面优先用容器里扫出来的真图（cover：导出页同一套 coverData，从描述符目录/
/// 同名 .wallpaper 文件夹里挑的图，别的工具装的也有）；没有再用导入库的图（url）；
/// 两样都没有才显示占位，不挡行里的字。
private struct ManageThumb: View {
    let cover: Data?
    let url: URL?
    @State private var image: UIImage?

    var body: some View {
        Group {
            if let cover, let coverImage = UIImage(data: cover) {
                Image(uiImage: coverImage).resizable().scaledToFill()
            } else if let image {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                RoundedRectangle(cornerRadius: 8)
                    .fill(.quaternary)
                    .overlay { Image(systemName: "photo").foregroundStyle(.secondary) }
            }
        }
        .frame(width: 44, height: 76)
        .clipped()
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .task(id: url) {
            // 容器真图已经有了就不必再去库里抠。
            guard cover == nil, let url, let data = try? Data(contentsOf: url),
                  let loaded = UIImage(data: data) else { return }
            image = loaded
        }
    }
}

private struct ReceiptManageView: View {
    /// 导入库（找已装壁纸的封面图用：回执有包名就去库里找同名那张的封面）。
    @EnvironmentObject private var state: AppState
    @State private var liveEntries: [LiveDescriptor]?
    /// 容器里扫出来的真封面（按 UUID 记，JPEG 小图）：导出页同一套 coverData，
    /// 别的工具装的也有图，不再只靠导入库。系统组不取（没有独立媒体）。
    @State private var liveCovers: [String: Data] = [:]
    @State private var receipts: [InstallReceipt] = []
    @State private var scanNote = ""
    @State private var deleteBusy = false
    @State private var resultNote = ""
    @State private var deleteTarget: LiveDescriptor?
    @State private var showClearConfirm = false
    @State private var detailEntry: LiveDescriptor?
    @State private var resultOK: Bool?
    // 折叠状态：收起哪组记哪组，退出本页自动全展开。
    // 系统组默认收起来：那组全是系统自带的，平时不用看，点标题再展开。
    @State private var foldedGroups: Set<String> = ["systemish"]

    private static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return f
    }()

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if liveEntries == nil {
                    if deleteBusy {
                        ProgressView("翻商店里…")
                    } else {
                        // 实时扫没成：降级按账本显示，跟老版一样能按回执删。
                        if !scanNote.isEmpty {
                            Text(scanNote).font(.caption)
                                .fixedSize(horizontal: false, vertical: true)
                                .textSelection(.enabled)
                        }
                        if receipts.isEmpty {
                            Text("实时扫没成，账本里也没有记录。")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        ForEach(receipts, id: \.targetPath) { receipt in
                            fallbackEntry(receipt)
                        }
                    }
                } else if let entries = liveEntries {
                    if entries.isEmpty {
                        Text("商店里现在没有在册的壁纸描述符。")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    // 三档：自己装的（账本对上）／别的工具装的（没对账、比系统晚）／
                    // 大概率是系统的（没对账、跟最早一批同期）。线是按写入时间划的，推断。
                    let groups = Self.grouped(entries)
                    // 计数先拆成本地常量，避免编译器把整段表达式当一类推导（会超时）。
                    let ownCount = groups.own.count
                    let thirdPartyCount = groups.thirdParty.count
                    let systemishCount = groups.systemish.count
                    if !groups.own.isEmpty {
                        sectionHeader("own", "自己装的（\(ownCount)）",
                                      note: nil, color: .green)
                        if !foldedGroups.contains("own") {
                            ForEach(groups.own) { entry in
                                liveRow(entry)
                            }
                        }
                    }
                    if !groups.thirdParty.isEmpty {
                        sectionHeader("thirdParty", "别的工具装的（\(thirdPartyCount)）",
                                      note: "多半是第三方或旧版本，想清就删", color: .orange)
                        if !foldedGroups.contains("thirdParty") {
                            ForEach(groups.thirdParty) { entry in
                                liveRow(entry)
                            }
                        }
                    }
                    if !groups.systemish.isEmpty {
                        sectionHeader("systemish", "大概率是系统的（\(systemishCount)）",
                                      note: "跟系统最早一批同一时期，建议别动", color: ThemeManager.shared.accentColor)
                        if !foldedGroups.contains("systemish") {
                            ForEach(groups.systemish) { entry in
                                liveRow(entry)
                            }
                        }
                    }
                }
                if liveEntries != nil && !scanNote.isEmpty {
                    Text(scanNote).font(.caption)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }
                if !resultNote.isEmpty {
                    // 删除结果提示做成醒目的一块：成了绿色、没成红色，一眼看到。
                    Text(resultNote).font(.caption.weight(.semibold))
                        .foregroundStyle(resultOK == true ? .green : (resultOK == false ? .red : .primary))
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(10)
                        .polishCard(cornerRadius: 10)
                        .overlay(RoundedRectangle(cornerRadius: 10)
                            .stroke((resultOK == true ? Color.green : Color.red).opacity(0.6), lineWidth: 1))
                }
                HStack {
                    Button("重新扫一遍") { scan(forceReload: true) }
                        .buttonStyle(.bordered)
                        .disabled(deleteBusy)
                    Button("清空记录", role: .destructive) { showClearConfirm = true }
                        .buttonStyle(.bordered)
                }
                // V1.46：免杀进程刷新（参照做法按钮）——发系统通知让图库
                // 自己重读商店，装没装上的、删没删掉的，卡片立刻对账。
                // V1.48：通知之外再把海报应用唤出来——它一露头系统就重读，
                // 黑卡、新卡靠这一下对上账；私有接口叫不动退 posterboard://
                // 暗号（跟装完那次同一个唤法）。
                Button("刷新 PosterBoard") {
                    deleteBusy = true
                    Task {
                        let sent = await Task.detached(priority: .userInitiated) {
                            RestoreTest.notifyPosterBoardReread()
                        }.value
                        if PosterBoardLauncher.launch() {
                            resultOK = true
                            resultNote = "通知发了，海报界面也拉起来了——上滑关掉它，卡片立刻对上账。"
                        } else if let posterBoardURL = URL(string: "posterboard://") {
                            InstallLog.shared.append("manage: 私有接口没叫动海报应用，退 posterboard:// 暗号。")
                            resultOK = true
                            resultNote = "通知发了，海报应用马上弹出来——上滑关掉它，卡片立刻对上账。"
                            UIApplication.shared.open(posterBoardURL) { ok in
                                DispatchQueue.main.async {
                                    guard !ok else { return }
                                    InstallLog.shared.append("manage: 暗号也没叫动，靠通知自己刷新。")
                                    resultOK = sent
                                    resultNote = sent
                                        ? "海报没叫动，靠通知刷新（免杀进程），卡片一般立刻对上。没变化再点一次。"
                                        : "海报没叫动，通知也没发出去（见安装日志）。再点一次。"
                                    deleteBusy = false
                                }
                            }
                            return
                        } else {
                            resultOK = sent
                            resultNote = sent
                                ? "已发通知让图库重读（免杀进程），卡片一般立刻对上。没变化再点一次。"
                                : "通知没发出去（见安装日志）。再点一次。"
                        }
                        deleteBusy = false
                    }
                }
                .buttonStyle(.bordered)
                .disabled(deleteBusy)
                Text("列表是实时扫出来的：自己装的=账本对上；剩下两条按写入时间划线（跟最早一批同期算系统，更晚算第三方），是推断不是官方标记。所有条目左滑删除、点开看完整信息，删除按当前路径删，删完重新数一遍，删干净才算数。")
                    .font(.caption2).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding()
        }
        .background(AppBackgroundView())
        .navigationTitle("管理刷入的壁纸")
        .onAppear { scan(forceReload: false) }
        .refreshable { scan(forceReload: true) }
        .sheet(item: $detailEntry) { entry in
            VStack(alignment: .leading, spacing: 10) {
                Text(entry.displayName).font(.headline)
                Text("UUID：\(entry.uuid)").font(.caption).textSelection(.enabled)
                Text("扩展：\(entry.extensionID) · 版本 \(entry.structureVersion)")
                    .font(.caption).foregroundStyle(.secondary)
                if let t = entry.creationDate {
                    Text("写入时间：\(Self.timeFormatter.string(from: t))")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Text(entry.receipt != nil
                     ? "账本：\(entry.receipt?.method == "pairing" ? "配对隧道" : "本机直刷")"
                     : "账本里没有这条的记录")
                    .font(.caption).foregroundStyle(.secondary)
                Text("路径：\(entry.fullPath)").font(.caption2).foregroundStyle(.tertiary)
                    .textSelection(.enabled)
                Spacer()
            }
            .padding()
            .frame(maxWidth: .infinity, alignment: .leading)
            .presentationDetents([.medium])
        }
        .confirmationDialog(
            deleteTarget.map { "删除「\($0.displayName)」？" } ?? "删除壁纸？",
            isPresented: Binding(
                get: { deleteTarget != nil },
                set: { if !$0 { deleteTarget = nil } }),
            titleVisibility: .visible
        ) {
            Button("删除", role: .destructive) {
                if let entry = deleteTarget { delete(entry) }
                deleteTarget = nil
            }
            Button("取消", role: .cancel) { deleteTarget = nil }
        } message: {
            Text("只删这一个描述符，系统自带的不碰。删完重新数一遍，删干净才算数。")
        }
        .alert("清空记录？", isPresented: $showClearConfirm) {
            Button("清空", role: .destructive) {
                InstallReceiptStore.clearAll()
                receipts = []
                scanNote = "账本记录清了；设备上的壁纸不动，列表以实时扫商店为准。"
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("只清装壁纸落的那张账，设备上的壁纸不动。")
        }
    }

    /// 实时扫商店。首次进来直接扫；forceReload 时先清空旧列表再扫。
    /// 扫不成降级：显示账本记录，跟老版一样能按回执删（走 RestoreTest.deleteByReceipt）。
    /// 扫描用导出页那套 DirectStoreExporter.scanStore（跟导出已装壁纸同一份名单，
    /// 两边显示的壁纸和封面一致）；回执按老规矩对上（UUID+路径优先，UUID 兜底）。
    private func scan(forceReload: Bool) {
        scanNote = ""
        if forceReload { liveEntries = nil; liveCovers = [:] }
        guard liveEntries == nil else { return }
        receipts = Array(InstallReceiptStore.receipts().reversed())
        deleteBusy = true
        Task {
            let (direct, failNote) = await Task.detached(priority: .userInitiated) {
                DirectStoreExporter.scanStore(log: { InstallLog.shared.append($0) })
            }.value
            if let direct {
                let allReceipts = InstallReceiptStore.receipts()
                // 系统智能海报不进管理列表（入口不显示，删也删不到它）。
                let visible = direct.filter { !$0.extensionID.contains("ImagePlayground") }
                let entries = visible.map { d in
                    let receipt = allReceipts.first { $0.descriptorUUID == d.uuid && $0.targetPath == d.fullPath }
                        ?? allReceipts.first { $0.descriptorUUID == d.uuid }
                    return LiveDescriptor(uuid: d.uuid, extensionID: d.extensionID,
                                          structureVersion: d.structureVersion, fullPath: d.fullPath,
                                          creationDate: d.creationDate, receipt: receipt)
                }
                liveEntries = entries
                // 封面：导出页同一套 coverData，后台逐张取；自己装的和别的工具装的都取，
                // 大概率是系统的跳过（没有独立媒体，取了也是空）。
                let groups = Self.grouped(entries)
                await fetchCovers(for: groups.own + groups.thirdParty)
            } else {
                scanNote = failNote ?? "实时扫商店没成，先按账本显示。"
            }
            deleteBusy = false
        }
    }

    /// 后台逐张取容器真封面（coverData 只读描述符目录 + 同名 .wallpaper 文件夹，
    /// 只用 fullPath 和 uuid，name/isAmbient 填空就行）。
    private func fetchCovers(for entries: [LiveDescriptor]) async {
        for entry in entries {
            if liveCovers[entry.uuid] != nil { continue }
            let data = await Task.detached(priority: .utility) {
                let direct = DirectStoreExporter.DirectDescriptor(
                    uuid: entry.uuid, extensionID: entry.extensionID,
                    structureVersion: entry.structureVersion, fullPath: entry.fullPath,
                    name: nil, isAmbient: false, creationDate: entry.creationDate)
                return DirectStoreExporter.coverData(for: direct, log: { _ in })
            }.value
            if let data {
                liveCovers[entry.uuid] = data
            }
        }
    }

    // 三档分组：账本对上=自己装的；没对上的按文件创建时间划线——
    // 跟商店里最早一批差一天以内算「大概率是系统的」，更晚的算「别的工具装的」。
    // （原来是三天窗口，但系统那批是 11-16 一次建好的，用户 11-17 刚从别的 App
    // 装的两张只晚了一天多，全被三天窗口吞进系统组了；改成一天。）
    // 名单优先：以前认出是系统的 UUID 记在 KnownSystemWallpapers 里，
    // 再扫到直接进系统组；日期规则判成系统的，顺手记进名单。
    // 时间是推断依据不是官方标记；拿不到时间的进「别的工具装的」。
    private static func grouped(_ entries: [LiveDescriptor])
        -> (own: [LiveDescriptor], thirdParty: [LiveDescriptor], systemish: [LiveDescriptor]) {
        let own = entries.filter { $0.receipt != nil }
        let unmatched = entries.filter { $0.receipt == nil }
        let baseline = unmatched.compactMap(\.creationDate).min()
        let window: TimeInterval = 24 * 3600
        var thirdParty: [LiveDescriptor] = []
        var systemish: [LiveDescriptor] = []
        for entry in unmatched {
            if KnownSystemWallpapers.contains(entry.uuid) {
                systemish.append(entry)
            } else if let t = entry.creationDate, let base = baseline, t <= base + window {
                KnownSystemWallpapers.remember(entry.uuid)
                systemish.append(entry)
            } else {
                thirdParty.append(entry)
            }
        }
        return (own, thirdParty, systemish)
    }

    /// 组标题：带折叠箭头，点一下整组收起 / 展开（V1.47）。
    /// 收起时副注也藏住，只留标题、条数和转向的箭头。
    private func sectionHeader(_ id: String, _ title: String, note: String?, color: Color) -> some View {
        let folded = foldedGroups.contains(id)
        return VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Text(title).font(.headline).foregroundStyle(color)
                Text(folded ? "▶" : "▼").font(.caption).foregroundStyle(.secondary)
            }
            if let note, !folded {
                Text(note).font(.caption2).foregroundStyle(.secondary)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture {
            withAnimation(.easeInOut(duration: 0.2)) {
                if folded {
                    foldedGroups.remove(id)
                } else {
                    foldedGroups.insert(id)
                }
            }
        }
    }

    /// 紧凑一行：名字 + UUID 前 8 位 · 版本，右侧时间；左滑删除，点开看完整信息。
    /// （ScrollView 里 SwiftUI 自带的 swipeActions 不生效，这里用手写的左滑。）
    /// 这张已装壁纸的封面图地址：回执有包名就去导入库里找同名那张包的封面。
    /// 导入库里没有（比如是很久以前装的、库里删了）就没图，行里显示占位。
    private func thumbURL(for entry: LiveDescriptor) -> URL? {
        guard let name = entry.receipt?.packageName,
              let pkg = state.importedPackages.first(where: { $0.displayName == name }) else { return nil }
        return state.importedThumbURL(pkg)
    }

    private func liveRow(_ entry: LiveDescriptor) -> some View {
        SwipeToDelete(onDelete: { deleteTarget = entry }) {
            HStack(alignment: .center, spacing: 8) {
                // 封面小图：容器里扫出来的真图优先（别的工具装的也有），
                // 没有再用导入库的图，两样都没有显示占位。
                ManageThumb(cover: liveCovers[entry.uuid], url: thumbURL(for: entry))
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(entry.displayName)
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(1)
                        // “系统”标只看扩展会错标：自己装的 .tendies 也走系统扩展
                        // （时钟/合集），回执对上了就是自己装的，别再标系统。
                        if entry.isSystemExtension && entry.receipt == nil {
                            Text("系统")
                                .font(.caption2)
                                .foregroundStyle(.yellow)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .overlay(RoundedRectangle(cornerRadius: 6).stroke(.yellow.opacity(0.5), lineWidth: 1))
                        }
                    }
                    Text("\(String(entry.uuid.prefix(8)))… · 版本 \(entry.structureVersion)")
                        .font(.caption2).foregroundStyle(.secondary)
                }
                Spacer()
                if let t = entry.creationDate {
                    Text(Self.shortTime.string(from: t))
                        .font(.caption2).foregroundStyle(.tertiary)
                }
                Image(systemName: "chevron.right")
                    .font(.caption2).foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .polishCard(cornerRadius: 10)
            .contentShape(Rectangle())
            .onTapGesture { detailEntry = entry }
        }
    }

    private static let shortTime: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "MM-dd HH:mm"
        return f
    }()

    private func delete(_ entry: LiveDescriptor) {
        deleteBusy = true
        resultNote = ""
        resultOK = nil
        // 删完自动刷新（有配对文件才做）：跟装后同一套——27.2 重启桌面、
        // 以下杀 PosterBoard；没配对提示手动上滑。都在后台线程跑。
        let pairingPath = hasPairing ? Self.pairingFilePath : ""
        Task {
            let outcome = await Task.detached(priority: .userInitiated) {
                let del = ManagedWallpaperStore.deleteLive(entry)
                guard del.removed else { return (false, del.message) }
                var note = del.message
                // 删完先发系统通知让图库自己重读（参照做法，免杀进程）；
                // 通知发出去就不杀进程了。通知没发出去才走老兜底：
                // 有配对文件自动重启桌面/杀海报进程，没有提醒手动上滑。
                if RestoreTest.notifyPosterBoardReread() {
                    note = note
                        .replacingOccurrences(of: "上滑关掉海报应用（或刷新桌面）后生效。", with: "")
                        .trimmingCharacters(in: .whitespaces)
                    note += " 已通知图库重读（免杀进程），卡片一般立刻消失；没消再上滑关掉海报应用（或点「刷新桌面」）看一眼。"
                } else if !pairingPath.isEmpty {
                    // 有配对就自动刷新：原话里的「上滑关掉海报应用」被刷新
                    // 结论取代，避免自相矛盾。
                    note = note
                        .replacingOccurrences(of: "上滑关掉海报应用（或刷新桌面）后生效。", with: "")
                        .trimmingCharacters(in: .whitespaces)
                    note += " " + RestoreTest.refreshAfterDelete(pairingPath: pairingPath)
                }
                return (true, note)
            }.value
            // 提示带上名字、分清成败，删完一眼就知道结果。
            resultOK = outcome.0
            resultNote = "「\(entry.displayName)」\(outcome.1)"
            if outcome.0 {
                // 删成了：重扫一遍，列表以商店为准；账本也刷新一次。
                receipts = Array(InstallReceiptStore.receipts().reversed())
                liveEntries = nil
                scan(forceReload: false)
            }
            deleteBusy = false
        }
    }

    /// 配对文件在不在（跟状态页同一处沙盒路径）。
    private var hasPairing: Bool {
        FileManager.default.fileExists(atPath: Self.pairingFilePath)
    }
    /// 配对文件路径：新名优先，已配对的手机上若只有老名文件，照样读。
    private static var pairingFilePath: String {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let newPath = docs.appendingPathComponent("zylove-pairing.plist").path
        if FileManager.default.fileExists(atPath: newPath) { return newPath }
        let legacyPath = docs.appendingPathComponent("wallive-pairing.plist").path
        if FileManager.default.fileExists(atPath: legacyPath) { return legacyPath }
        return newPath
    }

    // 账本降级视图：实时扫没成时按老版显示（照旧能按回执删）。
    private func fallbackEntry(_ receipt: InstallReceipt) -> some View {
        let isPairing = receipt.method == "pairing"
        return VStack(alignment: .leading, spacing: 4) {
            Text(receipt.packageName ?? receipt.descriptorUUID)
                .font(.subheadline.weight(.semibold))
            if let build = receipt.buildNumber {
                Text("\(isPairing ? "配对隧道" : "本机直刷") · 构建 \(build)")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Text("通道：\(isPairing ? "配对隧道" : "本机直刷")")
                .font(.caption).foregroundStyle(.secondary)
            Text(receipt.verified
                 ? "核验：已核验 · 文件 \(receipt.fileCount) 个"
                 : "核验：未确认显示")
                .font(.caption).foregroundStyle(.secondary)
            if !isPairing {
                Text("生效：写入后关闭 PosterBoard")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Text(Self.timeFormatter.string(from: receipt.date))
                .font(.caption2).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("删除", role: .destructive) {
                    legacyDelete(receipt)
                }
                .disabled(deleteBusy)
                if deleteBusy { ProgressView() }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .polishCard(cornerRadius: 12)
    }

    private func legacyDelete(_ receipt: InstallReceipt) {
        deleteBusy = true
        resultNote = ""
        resultOK = nil
        Task {
            let result = await Task.detached(priority: .userInitiated) {
                let result = RestoreTest.deleteByReceipt(receipt)
                // 删成了先发系统通知让图库自己重读（跟实时删同款，免杀进程）。
                // 统一返回 (是否删成, 一句话结果)，两个分支顺序一致。
                if result.removed, RestoreTest.notifyPosterBoardReread() {
                    let note = result.message
                        .replacingOccurrences(of: "上滑关掉海报应用（或刷新桌面）后生效。", with: "已通知图库重读（免杀进程）。")
                    return (result.removed, note)
                }
                return (result.removed, result.message)
            }.value
            // 同样带上名字、分清成败。
            resultOK = result.0
            resultNote = "「\(receipt.packageName ?? receipt.descriptorUUID)」\(result.1)"
            receipts = Array(InstallReceiptStore.receipts().reversed())
            deleteBusy = false
        }
    }
}


/// 下载排行看板（公开入口+管理员区同一看板）：目录全部壁纸按下载次数从多到少排，
/// 置顶的标「置顶」。次数口径跟卡片一致（目录表 + 后台汇总 + 本机计数）；
/// 后台汇总还没接通时就是目录表 + 本机数，接通后自动合并，不用改这里。
private struct DownloadRankingView: View {
    @StateObject private var store = CatalogStore()

    private var ranked: [CatalogItem] {
        store.items.enumerated().sorted { a, b in
            let aCount = store.effectiveDownloads(a.element)
            let bCount = store.effectiveDownloads(b.element)
            if aCount != bCount { return aCount > bCount }
            return a.offset < b.offset
        }.map(\.element)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                let total = ranked.reduce(0) { $0 + store.effectiveDownloads($1) }
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text("总下载").font(.headline)
                    Text("\(total)").font(.system(size: 34, weight: .bold))
                    Text("次 · 共 \(ranked.count) 张").font(.subheadline).foregroundStyle(.secondary)
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .polishCard()
                if store.loading && ranked.isEmpty {
                    ProgressView("拉目录中…")
                }
                ForEach(Array(ranked.enumerated()), id: \.element.id) { index, item in
                    HStack(spacing: 10) {
                        Text("\(index + 1)")
                            .font(.headline)
                            .foregroundStyle(index < 3 ? ThemeManager.shared.accentColor : .secondary)
                            .frame(width: 36, alignment: .trailing)
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(item.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                                if item.pinned {
                                    Text("置顶").font(.caption2).bold().foregroundStyle(.white)
                                        .padding(.horizontal, 6).padding(.vertical, 2)
                                        .background(.red).clipShape(RoundedRectangle(cornerRadius: 6))
                                }
                            }
                            Text(item.device == "ipad" ? "iPad" : "iPhone")
                                .font(.caption2).foregroundStyle(.secondary)
                        }
                        Spacer()
                        // 口径同卡片：7 天内只显红色「新」，其余有次数显次数，
                        // 旧的 0 次空白。
                        if let badge = item.badgeText(downloadCount: store.effectiveDownloads(item)) {
                            Text(badge)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(item.isNewArrival ? Color.red : Color.primary)
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .polishCard(cornerRadius: 12)
                }
                Text("次数为目录表数字加本机计数，后台汇总接通后自动合并。")
                    .font(.caption2).foregroundStyle(.secondary)
            }
            .padding()
        }
        .background(AppBackgroundView())
        .navigationTitle("下载排行")
        .navigationBarTitleDisplayMode(.inline)
        .task { await store.fetch() }
        .refreshable { await store.fetch() }
    }
}
