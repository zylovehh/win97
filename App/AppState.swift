// AppState.swift
// 共享状态：当前包、配对记录状态、安装记录、提示信息。
// 配对记录文件由用户在 App 内导入，存放在 App 沙盒 Documents 内
// （zylove-pairing.plist），运行时加载；代码里不含任何密钥材料，
// 状态显示只用 PairingRecord.redactedDescription（字段长度，不含值）。

import Foundation
import Network
import UIKit

/// 导入库里的一张包：包文件存在沙盒 Documents/imported-packages/ 里，App 重启还在；
/// 元数据（名字、大小、时间、封面文件名）记在 UserDefaults，启动时读回来。
struct ImportedPackage: Identifiable, Codable, Equatable {
    let id: String
    let displayName: String
    let fileName: String
    let thumbFileName: String?
    let size: Int
    let importedAt: Date
}

/// 安装方式（安装页分段控件用）：
/// 直刷 = 逃逸直写（描述符直写，全程不碰配对隧道，也不需要 VPN）；
/// 隧道 = 配对隧道写盘（AirliftInstaller，27.2 上必须先开好回环 VPN）。
enum InstallChannel {
    case direct
    case tunnel
}

/// 查看器分享进来的一套（包 + 预览视频）：目录页收到后先按包的描述符 UUID 去重，
/// 没重复才打开上传页，包和视频都已填好，标题默认填包名、管理员自己改。
struct ShareUploadRequest: Identifiable, Equatable {
    let id = UUID()
    let tendiesName: String
    let tendiesData: Data
    /// 预览视频（可空）：查看器没录视频、只发包时也照样开上传页，封面从包里自动抠。
    let videoData: Data?
    let videoName: String?
    /// 包的描述符 UUID（包里的东西）：去重就比它，不比名字。
    let descriptorUUID: String?
}

@MainActor
final class AppState: ObservableObject {
    @Published var selectedTab = 0
    /// 目录页网格/列表切换（V2.9.6）：false 网格，true 列表（多列堆叠轮播）。
    /// 存在这里（不只放 CatalogView 的 @State），底下目录按钮的图标也要跟着它换：
    /// 网格模式显示网格图标，列表模式显示列表图标，点一下切换、图标跟着换。
    @Published var listMode = false
    /// 目录网格列数切换（2026-12-16）：false 手机 2 列大卡，true 手机 3 列小卡
    /// （iPad 在原列数上 +2）。跟 listMode 一起组成三档循环：
    /// 2 列网格 → 3 列网格 → 堆叠列表 → 回到 2 列。原有堆叠模式保留，不删。
    @Published var gridThreeColumns = false

    /// 点目录切换钮（左上角圆钮 / 底部 Dock 第一个按钮）时走一档。
    /// 调用处用 withAnimation 包着，卡片带弹簧动画顺滑重排，不硬跳。
    func cycleCatalogLayout() {
        if listMode {
            listMode = false
            gridThreeColumns = false
        } else if !gridThreeColumns {
            gridThreeColumns = true
        } else {
            gridThreeColumns = false
            listMode = true
        }
    }

    /// 当前目录布局的图标（底部 Dock 目录按钮显示这个）。
    var catalogLayoutIcon: String {
        if listMode { return "list.bullet" }
        return gridThreeColumns ? "square.grid.3x3" : "square.grid.2x2"
    }

    /// 下一档布局的图标（左上角切换圆钮显示这个，提示点下去变成啥）。
    var catalogNextLayoutIcon: String {
        if listMode { return "square.grid.2x2" }
        return gridThreeColumns ? "list.bullet" : "square.grid.3x3"
    }
    /// 深景页“设为当前包并去安装”用：置 true 后导入页自动打开详情页（跳安装），导入页消费后自己置回 false。
    @Published var showImportDetail = false
    @Published var packageData: Data?
    @Published var packageInfo: TendiesPackageInfo?
    @Published var packageImportedAt: Date?
    @Published var packageError: String?
    /// 目录下载时带来的中文名（如“蜘蛛侠 2”）；直接导入文件时为空，详情页改显示清理过的包名。
    @Published var packageDisplayName: String?
    /// 查看器分享进来的一套（包 + 预览视频）：目录页收到后去重、开上传页；目录页消费后自己置回 nil。
    @Published var sharedUploadRequest: ShareUploadRequest?
    /// 分享配对暂存：查看器先发包、后发视频（分享单里包在前、视频在后），
    /// 包到了先等一等，视频到了再凑成一套；前后脚（10 秒内）到的才算同一批。
    private var pendingSharePackage: (data: Data, name: String, at: Date)?
    private var pendingShareVideo: (data: Data, name: String, at: Date)?
    /// 最近一次发出去的分享上传（包 + 时间）：视频来晚了（包到了 2.5 秒后才到）
    /// 也能凭这个找回来、补进已经打开的上传页，不会白白丢掉。
    private var lastShareUpload: (tendiesData: Data, tendiesName: String, uuid: String?, at: Date)?
    /// 分享配对的等待窗口：包到了等视频最多 2.5 秒，没等到也走上传（不带视频）。
    private let sharePairWindow: TimeInterval = 2.5
    /// 导入库：所有导过的壁纸包（新的导进来不顶掉旧的），存在沙盒里，重启还在。
    @Published var importedPackages: [ImportedPackage] = []
    private let importedDefaultsKey = "win97-imported-packages"
    private let importedDirName = "imported-packages"
    @Published var pairingLoaded = false
    @Published var pairingDescription = "未导入"
    @Published var installHistory: [String] = []
    @Published var installReports: [InstallReport] = []
    @Published var statusMessage = ""
    /// 旧格式壁纸包自动转换：打开时，旧格式（WWDC22 布局）包在 iOS 27 上装之前会转成新格式、
    /// 并按这台手机的屏幕放大；每个包第一次装时会问转还是按原样，答案会记住。
    /// 关掉后一律按原样装、不转换。iOS 26 能直接读旧包，不用转、也不会弹询问；
    /// iOS 27 起全系列都需要转。
    @Published var autoConvertOldFormat = true {
        didSet { UserDefaults.standard.set(autoConvertOldFormat, forKey: "win97-auto-convert-old-format") }
    }
    /// 每个包记住的转换选择：描述符 UUID → true 转、false 按原样。记在 UserDefaults。
    private let convertChoiceKey = "win97-convert-choices"

    // MARK: - 备料缓存（V1.46，待补一：备料时机）

    /// 备料记录：对应哪份数据 + 备好的描述符目录。
    private struct PreparedRecord {
        let data: Data
        let stage: RestoreTest.PreparedStage
    }
    private var preparedRecord: PreparedRecord?
    private let preparedLock = NSLock()

    init() {
        // 启动自愈：上次逃逸中途崩溃会把 App Group 的 Library/Caches 留成
        // 指向壁纸库的软链，不收拾会污染其他走 App Group 的读写。
        DirectWriteEscape.recoverStaleSymlink()
        autoConvertOldFormat = UserDefaults.standard.object(forKey: "win97-auto-convert-old-format") as? Bool ?? true
        loadImportedPackages()
    }

    /// 记住某个包的转换选择：true 转、false 按原样。
    func rememberConvertChoice(descriptorUUID: String, convert: Bool) {
        var choices = UserDefaults.standard.dictionary(forKey: convertChoiceKey) as? [String: Bool] ?? [:]
        choices[descriptorUUID] = convert
        UserDefaults.standard.set(choices, forKey: convertChoiceKey)
    }

    /// 取某个包记住的转换选择：nil 表示还没问过。
    /// nonisolated：后台备料线程也要读（只碰 UserDefaults，不碰界面数据）。
    nonisolated func rememberedConvertChoice(descriptorUUID: String) -> Bool? {
        let choices = UserDefaults.standard.dictionary(forKey: convertChoiceKey) as? [String: Bool] ?? [:]
        return choices[descriptorUUID]
    }

    /// 这台设备是不是 iOS 27 起（需要转换旧格式）：只看大版本，与小版本和 build 号无关。
    /// 直接读系统版本，不依赖配对/设备信息（没配对也能装旧包，照样要转）。
    var needsOldFormatConversion: Bool {
        let version = UIDevice.current.systemVersion
        let major = Int(version.split(separator: ".").first ?? "0") ?? 0
        return major >= 27
    }

    private let zip = ZipFoundationAdapter()

    /// App 沙盒内的配对记录文件（用户导入后存放处）。
    /// 新名 zylove-pairing.plist；已配对的手机上若只有老名文件，照样读，不用重配。
    var pairingFileURL: URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let newURL = docs.appendingPathComponent("zylove-pairing.plist")
        if FileManager.default.fileExists(atPath: newURL.path) { return newURL }
        let legacyURL = docs.appendingPathComponent("wallive-pairing.plist")
        if FileManager.default.fileExists(atPath: legacyURL.path) { return legacyURL }
        return newURL
    }

    var hasPairingFile: Bool {
        FileManager.default.fileExists(atPath: pairingFileURL.path)
    }

    /// 设为当前包并做检查（ZYLOVEv1 加密包先解密再校验结构）。
    /// displayName：目录下载时传条目标题；直接导入文件时不传。
    /// V8：不是 ZYLOVEv1 加密的包，先转成加密版再存——这样装出去的包
    /// 只有咱们安装器能解开用，3105、CAPlayground 打不开。
    /// 加密失败（极少）不拦安装，原样用明文包继续。
    /// V1.46：换包时把旧备料清掉，新包后台备料（转换+解包+改号提前做），
    /// 点安装只剩写盘。
    func setPackage(_ data: Data, displayName: String? = nil) {
        preparedLock.lock()
        let stale = preparedRecord
        preparedRecord = nil
        preparedLock.unlock()
        if let stale {
            try? FileManager.default.removeItem(at: stale.stage.dir)
            for extra in stale.stage.extraNativeDirs {
                try? FileManager.default.removeItem(at: extra)
            }
        }
        var stored = data
        if !ZyLoveCrypto.isZyLove(data) {
            do {
                stored = try ZyLoveCrypto.encrypt(data)
                InstallLog.shared.append("restore: 导入的包不是加密版，已转成 ZYLOVEv1 加密版（\(data.count) 字节 → \(stored.count) 字节）。")
            } catch {
                InstallLog.shared.append("restore: 导入的包转加密失败（\(error.localizedDescription)），原样用明文包继续。")
            }
        }
        packageData = stored
        packageDisplayName = displayName
        packageImportedAt = Date()
        do {
            packageInfo = try TendiesPackage.inspect(stored, zip: zip)
            packageError = nil
        } catch {
            packageInfo = nil
            packageError = "包检查失败：\(error.localizedDescription)"
        }
        // 后台备料：把点安装时要花的解包、改号、补配置的功夫提前花掉。
        // 转换选择已记住的旧格式包，连转换也一起提前（没记住的不猜，
        // 等安装时问过再备下一轮）。
        let autoConvert = autoConvertOldFormat
        Task.detached(priority: .userInitiated) { [weak self] in
            self?.prepareInBackground(stored: stored, autoConvert: autoConvert)
        }
    }

    /// 后台备料（非主线程）：已记住「要转」的旧格式包先转换，
    /// 然后解包改号补配置。做完把包数据（如转换过）和备料一起记账；
    /// 转换过的包数据要回主线程换上，详情页和安装拿到的就是转好的。
    nonisolated private func prepareInBackground(stored: Data, autoConvert: Bool) {
        var working = stored
        do {
            let plain: Data = ZyLoveCrypto.isZyLove(stored) ? try ZyLoveCrypto.decrypt(stored) : stored
            if autoConvert,
               let info = try? TendiesPackage.inspect(stored, zip: ZipFoundationAdapter()),
               rememberedConvertChoice(descriptorUUID: info.descriptorUUID) == true,
               TendiesPackage.isOldFormat(plain, zip: ZipFoundationAdapter()) {
                do {
                    let (converted, report) = try WallpaperScaler.convertingOldFormatForDeviceScreen(
                        plain, zip: ZipFoundationAdapter())
                    InstallLog.shared.append("备料：老格式包导入时就转好并按屏幕放大（按记住的选择），不等点安装。\(report.summary)")
                    working = (try? ZyLoveCrypto.encrypt(converted)) ?? converted
                } catch {
                    InstallLog.shared.append("备料：老包转换没成（\(error.localizedDescription)），按原包备。")
                }
            }
        } catch {
            InstallLog.shared.append("备料：解密核对没过（\(error.localizedDescription)），按原包备。")
        }
        guard let stage = try? RestoreTest.prepareDescriptorCopy(packageData: working) else {
            InstallLog.shared.append("备料没成：点安装时照老路现场备。")
            return
        }
        let record = PreparedRecord(data: working, stage: stage)
        let converted = working != stored
        Task { @MainActor [weak self] in
            guard let self else { return }
            if converted, self.packageData == stored {
                self.packageData = working
                self.packageInfo = try? TendiesPackage.inspect(working, zip: ZipFoundationAdapter())
            }
            // 只在包没被换掉时记账：用户中途换了包，这份备料作废。
            guard self.packageData == working else {
                try? FileManager.default.removeItem(at: stage.dir)
                for extra in stage.extraNativeDirs {
                    try? FileManager.default.removeItem(at: extra)
                }
                return
            }
            preparedLock.lock()
            preparedRecord = record
            preparedLock.unlock()
        }
    }

    /// 安装取备料：当前要装的包和备料对上才给，对不上返回 nil（照老路现场备）。
    private func takePreparedStage(matching data: Data) -> RestoreTest.PreparedStage? {
        preparedLock.lock()
        defer { preparedLock.unlock() }
        guard let rec = preparedRecord, rec.data == data else { return nil }
        // tmp 目录系统闲置时可能回收：备好却没了就当场作废，照老路现场备。
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: rec.stage.dir.path, isDirectory: &isDir),
              isDir.boolValue else {
            preparedRecord = nil
            InstallLog.shared.append("备料目录没了（系统回收？），点安装时照老路现场备。")
            return nil
        }
        return rec.stage
    }

    /// 导入库文件目录：Documents/imported-packages，不存在就建一个。
    var importedPackagesURL: URL {
        let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(importedDirName)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// 启动时读回导入库记录；文件已经不在的条目直接丢掉（包删了就没用了）。
    private func loadImportedPackages() {
        guard let data = UserDefaults.standard.data(forKey: importedDefaultsKey),
              let saved = try? JSONDecoder().decode([ImportedPackage].self, from: data) else {
            importedPackages = []
            return
        }
        importedPackages = saved.filter { pkg in
            FileManager.default.fileExists(atPath: importedPackagesURL.appendingPathComponent(pkg.fileName).path)
        }
        saveImportedPackages()
    }

    private func saveImportedPackages() {
        guard let data = try? JSONEncoder().encode(importedPackages) else { return }
        UserDefaults.standard.set(data, forKey: importedDefaultsKey)
    }

    /// 往导入库里加一张：包文件（已转 ZYLOVEv1 加密版）+ 封面图存沙盒，记录记下来。
    /// thumbnail：从包里抠出来的封面图（JPEG），没有就传 nil，卡片显示占位图。
    func addImportedPackage(data: Data, displayName: String, thumbnail: Data?) {
        let id = UUID().uuidString
        let fileName = "\(id).tendies"
        let fileURL = importedPackagesURL.appendingPathComponent(fileName)
        do {
            try data.write(to: fileURL)
        } catch {
            return
        }
        var thumbFileName: String?
        if let thumbnail {
            let thumbName = "\(id)-thumb.jpg"
            if (try? thumbnail.write(to: importedPackagesURL.appendingPathComponent(thumbName))) != nil {
                thumbFileName = thumbName
            }
        }
        let pkg = ImportedPackage(
            id: id, displayName: displayName, fileName: fileName,
            thumbFileName: thumbFileName, size: data.count, importedAt: Date())
        importedPackages.insert(pkg, at: 0)
        saveImportedPackages()
    }

    /// 给已在导入库的包补封面图（旧记录没封面时用，记录顺序和日期不动）。
    func updateImportedThumbnail(id: String, thumbnail: Data) {
        guard let index = importedPackages.firstIndex(where: { $0.id == id }) else { return }
        let thumbName = "\(id)-thumb.jpg"
        guard (try? thumbnail.write(
            to: importedPackagesURL.appendingPathComponent(thumbName))) != nil else { return }
        let old = importedPackages[index]
        importedPackages[index] = ImportedPackage(
            id: old.id, displayName: old.displayName, fileName: old.fileName,
            thumbFileName: thumbName, size: old.size, importedAt: old.importedAt)
        saveImportedPackages()
    }

    /// 分享进来的一个包（.tendies / .tendiesx / .tendiex）：
    /// 先按老路设为当前包（加密、检查、后台备料），再等一等看有没有同批的视频。
    /// 查看器分享时包在前、视频在后，包到了等 2.5 秒：视频到了就凑成一套发上传请求，
    /// 没等到也发上传请求（没视频也能传，封面从包里自动抠）；包同时进导入库，想装也能装。
    func receiveSharedPackage(data: Data, displayName: String) {
        // 容器格式（分享进来的原机整包拷贝）：一个文件里多张壁纸，
        // 分享入口没有选择界面，全部拆成标准单张包进导入库，
        // 当前包设成最后一张；目录上传不要这种原包，直接跳过上传。
        if TendiesPackage.isContainerFormat(data, zip: ZipFoundationAdapter()),
           let options = try? TendiesPackage.containerWallpapers(data, zip: ZipFoundationAdapter()),
           !options.isEmpty {
            selectedTab = 1
            var imported = 0
            for opt in options {
                guard let normalized = try? TendiesPackage.extractContainerWallpaper(
                    data, descriptorUUID: opt.descriptorUUID, zip: ZipFoundationAdapter()) else { continue }
                setPackage(normalized, displayName: opt.displayName)
                if let stored = packageData {
                    let thumb = ImportThumbnailMaker.make(from: stored)
                    addImportedPackage(data: stored, displayName: opt.displayName, thumbnail: thumb)
                    imported += 1
                }
            }
            InstallLog.shared.append("分享进来的是容器格式，已拆成 \(imported) 张标准包存进导入库。")
            return
        }
        setPackage(data, displayName: displayName)
        // 先落到导入页：用户一分享过来就切到导入页，不干等。
        selectedTab = 1
        guard let stored = packageData else { return }
        let uuid = packageInfo?.descriptorUUID
        pendingSharePackage = (data: stored, name: displayName, at: Date())
        // 视频可能已经先到了（极少数情况）：前后脚（10 秒内）到的才算同一批，直接凑套。
        if let video = takeFreshPendingShareVideo(within: 10, of: Date()) {
            emitShareUpload(tendiesData: stored, tendiesName: displayName, video: video, uuid: uuid)
            return
        }
        // 等视频：2.5 秒内没等到，照样走上传（没视频也能传，封面从包里自动抠）。
        // 包同时存进导入库：上传页取消了，也能从导入页安装，老路不断。
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            guard let self else { return }
            // 已经被视频那路凑成套了（pending 已清），就不用再走上传。
            guard let pending = self.pendingSharePackage, pending.data == stored else { return }
            self.pendingSharePackage = nil
            self.pendingShareVideo = nil
            let thumb = ImportThumbnailMaker.make(from: stored)
            self.addImportedPackage(data: stored, displayName: displayName, thumbnail: thumb)
            self.emitShareUpload(tendiesData: stored, tendiesName: displayName, video: nil, uuid: uuid)
        }
    }

    /// 分享进来的一个预览视频（.mp4 / .mov）：先暂存，等包到了凑成一套。
    /// 包已经到了就直接凑套，不用等；前后脚（10 秒内）到的才算同一批，
    /// 隔太久的视频是上一批落下的，不跟新包乱配。
    /// 来晚了也没事：上传页已经开了（没视频版），10 秒内到的视频会重新发一次
    /// 上传请求，目录页收到后用新请求刷新上传页，视频就填进去了。
    func receiveSharedVideo(data: Data, name: String) {
        let now = Date()
        pendingShareVideo = (data: data, name: name, at: now)
        if let pending = pendingSharePackage,
           now.timeIntervalSince(pending.at) <= 10 {
            guard let video = takeFreshPendingShareVideo(within: 10, of: now) else { return }
            let uuid = packageInfo?.descriptorUUID
            emitShareUpload(tendiesData: pending.data, tendiesName: pending.name, video: video, uuid: uuid)
            return
        }
        // 视频比包晚到：包那边的 2.5 秒已经过了，上传页（没视频版）已经开了。
        // 10 秒内到的还算同一批分享，把视频补进那次上传，重新发一次请求刷新上传页。
        if let last = lastShareUpload,
           now.timeIntervalSince(last.at) <= 10,
           let video = takeFreshPendingShareVideo(within: 10, of: now) {
            emitShareUpload(tendiesData: last.tendiesData, tendiesName: last.tendiesName, video: video, uuid: last.uuid)
        }
    }

    /// 凑成一套发给目录页：包 + 视频 + 描述符 UUID。发完清掉暂存。
    /// 同时记下这次上传，视频来晚了还能凭它补上去。
    private func emitShareUpload(tendiesData: Data, tendiesName: String,
                                 video: (data: Data, name: String)?, uuid: String?) {
        pendingSharePackage = nil
        pendingShareVideo = nil
        lastShareUpload = (tendiesData: tendiesData, tendiesName: tendiesName, uuid: uuid, at: Date())
        sharedUploadRequest = ShareUploadRequest(
            tendiesName: tendiesName, tendiesData: tendiesData,
            videoData: video?.data, videoName: video?.name, descriptorUUID: uuid)
        selectedTab = 0
    }

    /// 取暂存视频：within 秒内到的才算同一批分享，隔太久的视频是上一批落下的，
    /// 丢掉返回 nil；取走后暂存清空。
    private func takeFreshPendingShareVideo(within seconds: TimeInterval, of date: Date) -> (data: Data, name: String)? {
        guard let video = pendingShareVideo,
              date.timeIntervalSince(video.at) <= seconds else {
            pendingShareVideo = nil
            return nil
        }
        pendingShareVideo = nil
        return (data: video.data, name: video.name)
    }

    /// 从导入库里删一张：沙盒里的包文件和封面一起删，记录也去掉（目录里的壁纸不受影响）。
    func removeImportedPackage(_ pkg: ImportedPackage) {
        try? FileManager.default.removeItem(at: importedPackagesURL.appendingPathComponent(pkg.fileName))
        if let thumb = pkg.thumbFileName {
            try? FileManager.default.removeItem(at: importedPackagesURL.appendingPathComponent(thumb))
        }
        importedPackages.removeAll { $0.id == pkg.id }
        saveImportedPackages()
    }

    /// 读导入库里一张包的文件内容（装之前用）；文件没了返回 nil。
    func importedPackageData(_ pkg: ImportedPackage) -> Data? {
        try? Data(contentsOf: importedPackagesURL.appendingPathComponent(pkg.fileName))
    }

    /// 导入库里一张包的封面图地址（没有封面返回 nil，卡片显示占位图）。
    func importedThumbURL(_ pkg: ImportedPackage) -> URL? {
        guard let thumb = pkg.thumbFileName else { return nil }
        return importedPackagesURL.appendingPathComponent(thumb)
    }

    /// 导入配对记录文件：拷进 App 沙盒 Documents，刷新状态。
    func importPairingFile(from url: URL) {
        do {
            if FileManager.default.fileExists(atPath: pairingFileURL.path) {
                try FileManager.default.removeItem(at: pairingFileURL)
            }
            try FileManager.default.copyItem(at: url, to: pairingFileURL)
            refreshPairingStatus()
        } catch {
            statusMessage = "配对记录导入失败：\(error.localizedDescription)"
        }
    }

    func removePairingFile() {
        try? FileManager.default.removeItem(at: pairingFileURL)
        pairingLoaded = false
        pairingDescription = "未导入"
    }

    /// 刷新配对状态：只读字段存在性与长度，不显示任何值。
    func refreshPairingStatus() {
        guard hasPairingFile else {
            pairingLoaded = false
            pairingDescription = "未导入"
            return
        }
        do {
            let record = try PairingRecord.load(from: pairingFileURL)
            pairingLoaded = true
            pairingDescription = record.redactedDescription
        } catch {
            pairingLoaded = false
            pairingDescription = "文件无效：\(error.localizedDescription)"
        }
    }

    /// 安装当前包：统一走描述符直写那条路（直读找库 + 逃逸直写，
    /// 只写一个描述符目录，不碰表和偏好，全程不碰配对隧道）。
    /// V1.19：不分系统版本、不看配对记录，一律这条路；直写隧道那条
    /// 停用，host / forceRefresh 留着签名兼容，不再使用。
    func install(host: String, forceRefresh: Bool = true) async -> String? {
        guard let data = packageData else { return nil }
        do {
            let outcome = try await BackupInstallFlow.install(
                packageData: data,
                pairingPath: "",
                log: { InstallLog.shared.append($0) },
                displayName: packageDisplayName)
            installHistory.append(outcome.descriptorUUID)
            return outcome.descriptorUUID
        } catch {
            statusMessage = "安装失败：\(error.localizedDescription)"
            return nil
        }
    }

    /// 诊断版安装：统一走描述符直写那条路（只写描述符、不碰表和偏好、
    /// 全程不碰配对隧道），返回完整报告。
    /// 与旧 install() 的区别：逐目录结果记进 installReports，诊断页可显示；
    /// 暂存步骤与旧入口相同（DescriptorInstaller.stage），不改写盘逻辑、
    /// 配对、偏好键与路径、结构版本映射、标识策略。
    /// V1.19：不再读设备身份、不再按四态选择分路——直写隧道和备份改表
    /// 两条路都停用，host / forceRefresh 留着签名兼容，不再使用。
    /// V1.41：加 channel 参数（安装页分段控件用）：直刷=逃逸直写（原唯一路，
    /// 全程不碰配对）；隧道=配对隧道写盘（AirliftInstaller）。默认直刷，
    /// 导入页等老调用点行为不变。
    func installWithReport(host: String, forceRefresh: Bool = true, channel: InstallChannel = .direct, onProgress: ((String, Double) -> Void)? = nil) async throws -> InstallReport? {
        guard let data = packageData else { return nil }
        if channel == .tunnel {
            guard hasPairingFile else {
                statusMessage = "隧道装不了：没读到配对文件。先去状态页导入配对文件，或改走直刷。"
                return nil
            }
            return try await installWithReportTunnel(
                data: data, host: host, forceRefresh: forceRefresh, onProgress: onProgress)
        }
        return try await installWithReportBackup(data: data, onProgress: onProgress,
                                                  preparedStage: takePreparedStage(matching: data))
    }

    /// 隧道路安装（配对路）：本地暂存 → AirliftInstaller 经配对隧道写盘
    /// （配对检查 → 找容器 → 注入描述符 → 写偏好 → 读回核对 → 登记 →
    /// 刷 PosterBoard 进程）。27.2 上隧道必须回环 VPN：先开好 VPN 再点安装，
    /// 配对不通会直接报错不写盘。结果原样进 installReports，报告里带
    /// 读回核对（阶段 A）与刷新结论（阶段 D）。
    private func installWithReportTunnel(data: Data,
                                         host: String,
                                         forceRefresh: Bool,
                                         onProgress: ((String, Double) -> Void)? = nil) async throws -> InstallReport? {
        do {
            onProgress?("正在准备安装包…", 0.05)
            let installer = DescriptorInstaller(zip: zip)
            let (stage, descriptorUUID) = try installer.stage(data)
            let report = try await AirliftInstaller.installWithReport(
                stagedDirectory: stage, descriptorUUID: descriptorUUID,
                pairingPath: pairingFileURL.path, targetHost: host,
                forceRefresh: forceRefresh, onProgress: onProgress)
            installHistory.append(report.descriptorUUID)
            installReports.append(report)
            return report
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            statusMessage = "隧道安装失败：\(error.localizedDescription)"
            return nil
        }
    }

    /// 备份路安装（V1.19 起是唯一安装路）：走描述符直写那条（直读找库 +
    /// 逃逸直写，只写描述符目录）。结果记进 installReports，报告里
    /// `mode` 是 `.backup`。装完界面自动注销桌面刷新，不再让用户重启手机。
    /// V1.19：配对路径恒传空串——这条路全程不碰配对隧道，绝不拿着配对
    /// 文件路径去碰隧道（27.2 上隧道必须回环 VPN）。
    /// V2.7：无配对路装完也写偏好（刷新组合拳），`preferencesWritten`
    /// 不再当“走了哪条路”的判断，只表示偏好写没写。
    private func installWithReportBackup(data: Data,
                                         onProgress: ((String, Double) -> Void)? = nil,
                                         preparedStage: RestoreTest.PreparedStage? = nil) async throws -> InstallReport? {
        do {
            InstallLog.shared.clear()
            let outcome = try await BackupInstallFlow.install(
                packageData: data,
                // 恒传空串：这条路全程不碰配对隧道，绝不拿着配对文件路径
                // 去碰配对隧道（27.2 上隧道必须回环 VPN）。
                pairingPath: "",
                log: { InstallLog.shared.append($0) },
                onProgress: onProgress,
                displayName: packageDisplayName,
                preparedStage: preparedStage)
            // V2.7：这条路恒走描述符直写（restore() 一律走 restoreNoPairing，
            // 老的改表路已停用），不再拿 preferencesWritten 当路的判断——
            // 无配对路现在装完也写偏好（刷新组合拳），preferencesWritten
            // 为 true 不代表走了改表路。报告里只放真实注入结果，不凑
            // configurations 那行。
            let injectResults = outcome.injectResults
            // V1.36（参照做法）：把写后核验结论带给界面——核验在册才报
            // 「已核验」，核验不上如实说「已写入、未确认显示」，不把话说满。
            let verifyNote: String
            switch outcome.verified {
            case .some(true):
                verifyNote = "写后核验通过：商店里数到的文件和源一致。"
            case .some(false):
                verifyNote = "已写入、未确认显示：先去锁屏图库看一眼，没有就把日志发来。"
            case .none:
                verifyNote = ""
            }
            let report = InstallReport(
                descriptorUUID: outcome.descriptorUUID,
                injectResults: injectResults,
                preferencesWritten: outcome.preferencesWritten,
                verifyResults: [],
                registration: nil,
                // 刷新结论原样带给界面：确认了就自动注销桌面刷新，没确认
                // 也一样自动注销桌面（V2.7 起不再让用户重启手机）。
                refresh: RefreshResult(confirmed: outcome.refreshConfirmed),
                mode: .backup,
                backupSummary: "壁纸已写好（只写描述符目录，表没碰；图库缓存已清、偏好已写）。" + verifyNote
                    + "正在刷新桌面，回来后锁屏长按进图库，出现后再设为墙纸组合。")
            installHistory.append(report.descriptorUUID)
            installReports.append(report)
            return report
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            statusMessage = "备份安装失败：\(error.localizedDescription)"
            return nil
        }
    }

    /// 清除已安装（重索引）：不用配对也能清，先走安装同款无配对路
    /// （清图库缓存+写偏好+通知）；没走通且有配对文件时，再走老配对路兜底。
    /// 不删描述符文件夹。
    func clearInstalledRecords(host: String) async -> Bool {
        let result = await Task.detached(priority: .userInitiated) {
            RestoreTest.clearInstalledNoPairing()
        }.value
        if result.0 {
            statusMessage = result.1
            return true
        }
        if hasPairingFile {
            do {
                _ = try await AirliftInstaller.clearInstalledRecords(
                    pairingPath: pairingFileURL.path, targetHost: host)
                statusMessage = "已重索引：先在锁屏图库删掉那张再点它，去图库看看那张还在不在。"
                return true
            } catch {
                statusMessage = "清除失败：\(error.localizedDescription)"
                return false
            }
        }
        statusMessage = result.1
        return false
    }

    /// 检查回环 VPN 连通：TCP 连 host:port，3 秒超时（串行队列守 continuation）。
    func checkVPN(host: String, port: UInt16) async -> Bool {
        guard port != 0, let endpointPort = NWEndpoint.Port(rawValue: port) else {
            return false
        }
        let queue = DispatchQueue(label: "win97-vpn-check")
        return await withCheckedContinuation { cont in
            var done = false
            let conn = NWConnection(
                host: NWEndpoint.Host(host), port: endpointPort, using: .tcp)
            conn.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    if !done { done = true; cont.resume(returning: true); conn.cancel() }
                case .failed, .cancelled:
                    if !done { done = true; cont.resume(returning: false) }
                default:
                    break
                }
            }
            conn.start(queue: queue)
            queue.asyncAfter(deadline: .now() + 3) {
                if !done { done = true; cont.resume(returning: false); conn.cancel() }
            }
        }
    }
}
