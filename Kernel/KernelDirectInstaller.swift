// KernelDirectInstaller.swift
// 直刷安装通道：权限打通后整机文件可读写，直接把描述符写进
// PosterBoard 商店目录——不用配对、不用 VPN、不用 App Group。
//
// V3.0 起分两档（调用方必选，不设默认）：
//   .universal  = 通用档：只走沙盒逃逸新通道（用户态，无内核、无竞态）；
//   .kernelOnly = 内核档：只走内核链（kexploit_opa334 → 沙盒逃逸，
//                 最多两试，失败可能闪退）。
// 两档互不兜底；沙盒已经开了（越狱、之前逃逸成功）都直接跳过漏洞环节。
//
// 流程（对齐内核直写器 + 本仓 restoreNoPairing 的规矩）：
//   1. 版本白名单：通用 17.0–27.3（上游声明 15.0–27.3，部署目标 17.0），
//      内核 17.0–17.7.x、18.0–18.7.1；
//   2. 自动备份：写盘前把壁纸库（数据库 + WAL）和现有描述符树整份
//      拷进 App 沙盒 kernel-backups/，留最近 3 份，失败可回滚；
//   3. 拿权限：按档位走，失败抛错分清环节（拿权限/找容器/写盘）；
//   4. 找壁纸库：访问打通后直接扫应用容器目录（LaunchServices 指路优先）；
//   5. 备料 + 直写：复用 RestoreTest 的备料与「暂存校验 + 原子改名」，
//      写失败老版本原地不动；
//   6. 写后核验 + 回执（method 记 kernel-direct）。
// 本文件不含广告 SDK、不含解锁逻辑、不含任何密钥值。

import Foundation

enum KernelDirectInstaller {

    /// 直刷通道：通用（沙盒逃逸新通道）或内核（内核链）。
    enum Channel {
        case universal   // 只走通用通道，失败就抛错，不兜底到内核
        case kernelOnly  // 只走内核通道，不先试通用
    }

    /// 自动备份保留份数（参照做法：留最近几份）。
    private static let backupKeepCount = 3
    private static let backupDirName = "kernel-backups"

    /// 通用档拿写权限超时（秒）：正常几秒回来，30 秒没回判卡住。
    private static let universalAccessTimeout: TimeInterval = 30

    /// 失败/卡住提示统一带日志位置（状态页诊断日志入口）。
    static let logLocationHint =
        "日志在状态页「应用失败异常诊断日志」里，可查看导出、上传日志。"

    /// 拿写权限带超时：true=拿到，false=明确失败，nil=超时没回来。
    /// establishAccess 是同步阻塞调用、取消不掉，超时后它可能还在后台跑，
    /// 但安装流程不再等它、不写盘；迟到结果直接丢弃（once 守卫）。
    private static func establishAccessWithTimeout(
        seconds: TimeInterval,
        log: @escaping (String) -> Void
    ) async -> Bool? {
        final class Once: @unchecked Sendable {
            private let lock = NSLock()
            private var done = false
            func claim() -> Bool {
                lock.lock(); defer { lock.unlock() }
                if done { return false }
                done = true
                return true
            }
        }
        let once = Once()
        return await withCheckedContinuation { continuation in
            Task.detached(priority: .userInitiated) {
                let ok = UniversalChannel.establishAccess(log: log)
                if once.claim() { continuation.resume(returning: ok) }
            }
            Task.detached {
                try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                if once.claim() { continuation.resume(returning: nil) }
            }
        }
    }

    /// 通用通道支持判定（给 UI 版本门用）：上游声明 iOS 15.0–27.3，
    /// 本 App 部署目标 17.0，实际生效 17.0–27.3。
    static func isUniversalSupported() -> Bool {
        UniversalChannel.isSupported()
    }

    /// 沙盒是不是已经开了：试着读系统目录（在 App 沙盒外边）。
    /// 能读到就是开了——越狱的、之前逃逸成功的都算，直接写，不用再跑链。
    /// 沙盒关着时读不到，返回 false，照原来跑链。
    private static func isSandboxOpen() -> Bool {
        let fm = FileManager.default
        if let items = try? fm.contentsOfDirectory(atPath: "/var/mobile"), !items.isEmpty {
            return true
        }
        return false
    }

    // MARK: - 入口

    /// 直刷安装。调用方先按档位确认支持范围，UI 上要有风险提示。
    static func install(
        packageData: Data,
        displayName: String? = nil,
        channel: Channel,
        onProgress: ((String, Double) -> Void)? = nil
    ) async throws -> String {
        let fm = FileManager.default
        var report: [String: Any] = [:]
        let tag = channel == .universal ? "通用" : "内核"
        func log(_ s: String) { InstallLog.shared.append("\(tag)：\(s)") }
        func progress(_ s: String, _ p: Double) { onProgress?(s, p) }

        // 1. 白名单（按档位判，两档各认各的范围）
        let supported = channel == .universal
            ? UniversalChannel.isSupported()
            : KernelExploit.isKernelChainSupported()
        guard supported else {
            let range = channel == .universal
                ? "iOS 17.0–27.3"
                : "iOS 17.0–17.7.x、18.0–18.7.1"
            throw RestoreTest.StepError(step: "支持检查",
                            detail: "\(tag)：本机系统版本不在\(tag)档范围内（\(range)）。")
        }

        // 2. 自动备份（跑链前做：内核档失败可能闪退，备份先落袋）
        progress("正在备份壁纸库…", 0.05)
        let backupURL: URL
        do {
            backupURL = try backupBeforeExploit(log: log)
            report["backup"] = backupURL.path
        } catch {
            // 找不到壁纸库时备份没有对象——不拦安装（首次安装本来就没东西可备）。
            if let be = error as? RestoreTest.StepError, be.step == "没有可备份的壁纸库" {
                log("没有现成壁纸库，跳过备份（首次安装）。")
                backupURL = fm.temporaryDirectory
            } else {
                throw error
            }
        }

        // 3. 拿权限（按档位走，互不兜底）
        // 沙盒已经开了就跳过：越狱的、之前逃逸成功的都算，后面写文件直接用
        // 普通文件操作就行。漏洞代码本身一个字没动。
        if isSandboxOpen() {
            log("沙盒已经是开的，跳过漏洞环节，直接写。")
            report["exploit"] = "skipped-sandbox-open"
        } else {
            switch channel {
            case .universal:
                progress("正在拿写权限（用户态，几秒钟）…", 0.15)
                log("开始拿写权限（用户态，超时 \(Int(Self.universalAccessTimeout)) 秒）。")
                // 拿权限是同步阻塞调用，迟迟不回会把进度卡死在 15%：
                // 30 秒没回来就判超时报错、不再往下写，引导令牌助手兜底。
                let result = await Self.establishAccessWithTimeout(
                    seconds: Self.universalAccessTimeout, log: log)
                switch result {
                case .some(true):
                    log("拿写权限成功。")
                case .some(false):
                    log("拿写权限失败。")
                    throw RestoreTest.StepError(step: "拿权限",
                                    detail: "\(tag)：权限没拿到。改用令牌助手兜底：状态页下载令牌助手、拿令牌导入后再装；"
                                        + "\(Self.logLocationHint)"
                                        + "备份在 \(backupURL.path)，设备没动过，可放心重试或改走其他档位。")
                case .none:
                    log("拿写权限超时（\(Int(Self.universalAccessTimeout)) 秒没回来），停止安装、不写盘。")
                    throw RestoreTest.StepError(step: "拿权限超时",
                                    detail: "\(tag)：拿写权限超时（\(Int(Self.universalAccessTimeout)) 秒没回来），已停止、没写盘。"
                                        + "改用令牌助手兜底：状态页下载令牌助手、拿令牌导入后再装；"
                                        + "\(Self.logLocationHint)"
                                        + "备份在 \(backupURL.path)，设备没动过。")
                }
                report["exploit"] = "universal"
                log("权限到手，可以直写了。")
            case .kernelOnly:
                progress("正在跑内核链（10–30 秒，手机可能卡一下）…", 0.15)
                log("开始跑内核链拿权限。")
                let ok = await Task.detached(priority: .userInitiated) { () -> Bool in
                    if KernelExploit.run(log: log) { return true }
                    log("第一遍没成，再试一次（内核链是竞态漏洞，抢空正常）。")
                    return KernelExploit.run(log: log)
                }.value
                guard ok else {
                    log("内核链拿权限失败。")
                    throw RestoreTest.StepError(step: "拿权限",
                                    detail: "\(tag)：内核链没跑通。常见原因：系统构建不在白名单、芯片偏移没对上、竞态没抢到。"
                                        + "\(Self.logLocationHint)"
                                        + "备份在 \(backupURL.path)，设备没动过，可放心重试或改走其他档位。")
                }
                log("内核链拿权限成功。")
                report["exploit"] = "kernel"
            }
        }

        // 4. 找壁纸库（权限打通后直接扫）
        progress("正在找壁纸库…", 0.35)
        guard let container = findContainer(log: log) else {
            throw RestoreTest.StepError(step: "找容器",
                            detail: "\(tag)：权限拿到了，但应用容器目录里没翻到壁纸库。把日志发回来排查。")
        }
        report["container"] = container
        RestoreTest.saveContainerPath(container)
        log("壁纸库：\(container)")

        // 5. 备料（复用 RestoreTest 的备料：解包→拷副本→改号→补配置）
        progress("正在准备壁纸…", 0.55)
        let prepared = try RestoreTest.prepareDescriptorCopy(packageData: packageData)
        defer {
            try? fm.removeItem(at: prepared.dir)
            for extra in prepared.extraNativeDirs { try? fm.removeItem(at: extra) }
        }

        // 6. 直写（暂存校验 + 原子改名，写失败老版本原地不动）
        progress("正在写描述符…", 0.70)
        let writeGeneration = RestoreTest.chooseWriteGeneration(container: container)
        let storeBase = container + PosterBoard.storePath(writeGeneration)
        // 原生 Mercury 只写 Mercury 一个目录、原 UUID、身份原样；
        // 容器包同批多个描述符（18pro colorA–D）全部原样写；
        // 普通包只写 Collections。
        let targetExtensions = prepared.isNativeMercury
            ? [PosterBoard.mercuryExtension]
            : [PosterBoard.collectionsExtension]
        var writeJobs: [(source: URL, uuid: String)] = [(prepared.dir, prepared.uuid)]
        if prepared.isNativeMercury {
            for (dir, uuid) in zip(prepared.extraNativeDirs, prepared.extraNativeUUIDs) {
                writeJobs.append((dir, uuid))
            }
            log("原生 Mercury 通用/内核：同批共 \(writeJobs.count) 个描述符，全部原 UUID 只写 Mercury 目录。")
        }
        let targetDirs = writeJobs.flatMap { job in
            targetExtensions.map {
                storeBase + "/Extensions/\($0)/descriptors/\(job.uuid)"
            }
        }
        let targetDir = targetDirs[0]
        var writeIndex = 0
        for job in writeJobs {
            for ext in targetExtensions {
                let dir = storeBase + "/Extensions/\(ext)/descriptors/\(job.uuid)"
                do {
                    try RestoreTest.directWriteDir(sourceDir: job.source.path, targetDir: dir,
                                                   log: { log($0) })
                } catch {
                    if writeIndex == 0 {
                        rollbackDescriptor(targetDir: dir, backupURL: backupURL, log: log)
                        throw RestoreTest.StepError(step: "写盘",
                                        detail: "\(tag)：描述符直写没成：\(error.localizedDescription)")
                    }
                    log("补充目录没写成（\(dir)）：\(error.localizedDescription)，主目录已写好。")
                }
                writeIndex += 1
            }
        }
        report["descriptors"] = targetDirs.map { ["target": $0, "ok": true] }

        // 7. 写后核验 + 回执
        var sourceStats = (fileCount: 0, totalBytes: 0)
        var landedStats = (fileCount: 0, totalBytes: 0)
        for job in writeJobs {
            let s = RestoreTest.directoryStats(at: job.source)
            sourceStats.fileCount += s.fileCount
            sourceStats.totalBytes += s.totalBytes
            let l = RestoreTest.directoryStats(at: URL(fileURLWithPath:
                storeBase + "/Extensions/\(targetExtensions[0])/descriptors/\(job.uuid)"))
            landedStats.fileCount += l.fileCount
            landedStats.totalBytes += l.totalBytes
        }
        let verified = landedStats == sourceStats && landedStats.fileCount > 0
        report["verified"] = verified
        if verified {
            log("写后核验通过：商店目录里 \(landedStats.fileCount) 个文件 \(landedStats.totalBytes) 字节，和源一致。")
        } else {
            log("已写入、未确认显示：文件数对不上（落地 \(landedStats.fileCount) 个，源 \(sourceStats.fileCount) 个）。")
        }
        InstallReceiptStore.record(InstallReceipt(
            descriptorUUID: prepared.uuid, targetPath: targetDir,
            fileCount: landedStats.fileCount, totalBytes: Int64(landedStats.totalBytes),
            storeVersion: writeGeneration, method: "kernel-direct",
            verified: verified, date: Date(),
            packageName: displayName, buildNumber: RestoreTest.systemBuildNumber()))

        progress("写完了", 1.0)
        // 实际走的通道：沙盒本来就开的算「沙盒已开」，其余按档位。
        let channelName = (report["exploit"] as? String) == "skipped-sandbox-open"
            ? "沙盒已开"
            : tag
        let summary = verified
            ? "\(channelName)直刷完成：已核验，\(landedStats.fileCount) 个文件都在图库目录里。"
                + "表和偏好一个字没碰。上滑关掉弹出的海报应用（或刷新桌面）后，锁屏长按进图库看。"
            : "\(channelName)直刷已写入、未确认显示：描述符送进了图库目录，但没确认收录。先去锁屏图库看一眼。"
        log(summary)
        return summary
    }

    // MARK: - 自动备份

    /// 写盘前备份：壁纸库（数据库 + WAL）+ 现有描述符树整份拷进沙盒。
    /// 找不到壁纸库时抛 RestoreTest.StepError(step: "没有可备份的壁纸库")。
    static func backupBeforeExploit(log: (String) -> Void) throws -> URL {
        let fm = FileManager.default
        guard let container = findContainerQuiet() else {
            throw RestoreTest.StepError(step: "没有可备份的壁纸库", detail: "没找到壁纸库，没有备份对象。")
        }
        let root = fm.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(backupDirName, isDirectory: true)
        let stamp = DateFormatter.localizedString(from: Date(), dateStyle: .short, timeStyle: .medium)
            .replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        let dest = root.appendingPathComponent("\(stamp)-\(UUID().uuidString.prefix(6))", isDirectory: true)
        try fm.createDirectory(at: dest, withIntermediateDirectories: true)

        // 数据库 + WAL 整份拷走
        let dbDest = dest.appendingPathComponent("database", isDirectory: true)
        try fm.createDirectory(at: dbDest, withIntermediateDirectories: true)
        for gen in RestoreTest.storeGenerations(container: container) {
            let genPath = container + PosterBoard.storePath(gen)
            let dbPath = genPath + "/" + PosterBoard.databaseFileName
            guard fm.fileExists(atPath: dbPath) else { continue }
            let genDest = dbDest.appendingPathComponent("\(gen)", isDirectory: true)
            try fm.createDirectory(at: genDest, withIntermediateDirectories: true)
            for suffix in ["", "-wal", "-shm"] {
                let p = dbPath + suffix
                if fm.fileExists(atPath: p) {
                    try? fm.copyItem(at: URL(fileURLWithPath: p),
                                     to: genDest.appendingPathComponent(PosterBoard.databaseFileName + suffix))
                }
            }
        }

        // 描述符树整份拷走（Extensions 下所有代际的 descriptors）
        let descDest = dest.appendingPathComponent("descriptors", isDirectory: true)
        try fm.createDirectory(at: descDest, withIntermediateDirectories: true)
        for gen in RestoreTest.storeGenerations(container: container) {
            let descPath = container + PosterBoard.storePath(gen)
                + "/Extensions/\(PosterBoard.collectionsExtension)/descriptors"
            guard fm.fileExists(atPath: descPath) else { continue }
            let genDest = descDest.appendingPathComponent("\(gen)", isDirectory: true)
            try? fm.copyItem(at: URL(fileURLWithPath: descPath), to: genDest)
        }

        log("自动备份完成：\(dest.path)")
        pruneBackups(root: root, keep: backupKeepCount)
        return dest
    }

    /// 直写失败后的兜底：把这次写的目录收走（老版本写前已被原子改名顶掉，
    /// 这里只清残目录；描述符原树在备份里，需要时可手动取回）。
    private static func rollbackDescriptor(targetDir: String, backupURL: URL, log: (String) -> Void) {
        let fm = FileManager.default
        if fm.fileExists(atPath: targetDir) {
            try? fm.removeItem(atPath: targetDir)
            log("已收走半成品描述符目录。原描述符树备份在 \(backupURL.path)。")
        }
    }

    private static func pruneBackups(root: URL, keep: Int) {
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) else { return }
        let sorted = items.sorted { $0.lastPathComponent > $1.lastPathComponent }
        for old in sorted.dropFirst(keep) {
            try? fm.removeItem(at: old)
        }
    }

    // MARK: - 找壁纸库

    /// 逃逸后直接找库：LaunchServices 指路优先，指不到就扫应用容器目录。
    static func findContainer(log: (String) -> Void) -> String? {
        let fm = FileManager.default
        // 已知路径先核对（参照做法：缓存路径 + 商店目录身份核对）
        if let cached = RestoreTest.cachedContainerPath() {
            let storeRootPath = cached + PosterBoard.storeRoot
            var isDir: ObjCBool = false
            if fm.fileExists(atPath: storeRootPath, isDirectory: &isDir), isDir.boolValue {
                log("已知容器路径核对通过，不用再扫。")
                return cached
            }
            RestoreTest.clearContainerCache()
        }
        if let found = findContainerQuiet() {
            log("扫到壁纸库：\(found)")
            return found
        }
        return nil
    }

    /// 静默找库：LaunchServices 指路 → 扫容器目录。找不到返回 nil。
    static func findContainerQuiet() -> String? {
        let fm = FileManager.default
        if let lsPath = RestoreTest.posterBoardContainerViaLaunchServices(),
           fm.fileExists(atPath: lsPath + PosterBoard.storeRoot) {
            return lsPath
        }
        let roots = ["/var/mobile/Containers/Data/Application",
                     "/private/var/mobile/Containers/Data/Application"]
        for root in roots {
            guard let entries = try? fm.contentsOfDirectory(atPath: root) else { continue }
            for entry in entries {
                let candidate = (root as NSString).appendingPathComponent(entry)
                let dbPath = candidate + PosterBoard.storePath(RestoreTest.storeVersion)
                    + "/" + PosterBoard.databaseFileName
                if fm.fileExists(atPath: dbPath) { return candidate }
            }
        }
        return nil
    }
}
