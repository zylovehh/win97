// CatalogView.swift
// 目录页：iPhone 页（目录）+ iPad 页（已下载），卡片列表 + 搜索 + 分类 + 下载。
// 卡片左上角播放键点一下播预览视频（AVKit 系统播放器），平时只显示静态缩略图。
// 下载完直接把包交给安装页（AppState.setPackage + 切到“安装”页），不另起安装逻辑。
// 红心收藏的排前面（只影响本机显示，目录表不动）。
// 管理员登入后卡片上有置顶图钉；点卡片进详情页，管理区里有加视频/换视频、换壁纸、换名字、换标签、删除壁纸（推到公开目录仓库，靠本机钥匙串里的 GitHub 钥匙）。

import SwiftUI
import AVFoundation
import AVKit
import CryptoKit
import Photos
import PhotosUI
import UniformTypeIdentifiers
import UIKit
import ImageIO

/// 共用/占位描述符 UUID：多张老包共用一个（回填实测：09E9B685… 有 8 张、99990000… 有 2 张），
/// 单凭它认不出是不是同一张包，不能拿它判重；判重跳过它，只留名字那道。
private func isSharedPlaceholderDescriptorUUID(_ uuid: String) -> Bool {
    let u = uuid.uppercased()
    return u == "09E9B685-7456-4856-9C10-47DF26B76C33"
        || u == "99990000-0000-0000-0000-000000000000"
}

/// 兆字节文案：上传压完告诉用户“从 X MB 到 Y MB”用。
private func formatMB(_ bytes: Int) -> String {
    String(format: "%.1f MB", Double(bytes) / 1_000_000.0)
}

/// 远程视频资产带自家令牌头（宽限关后封面/预览不带头会全 401）；
/// 本地文件不带头。令牌只发白名单域名，见 CatalogAuth。
func catalogVideoAsset(_ url: URL) -> AVURLAsset {
    guard url.scheme == "http" || url.scheme == "https" else {
        return AVURLAsset(url: url)
    }
    return AVURLAsset(url: url, options: [
        "AVURLAssetHTTPHeaderFieldsKey": CatalogAuth.httpHeaders(for: url),
    ])
}

/// 预览地址是不是图片（.jpg/.png 等）：详情页大封面和预览播放器都用它；
/// 是图片就当预览图显示，不当视频播（目录里那 42 张锁屏预览图就是 JPG）。
private func isImagePath(_ path: String) -> Bool {
    ["jpg", "jpeg", "png", "heic", "webp", "gif"].contains((path as NSString).pathExtension.lowercased())
}

/// 预览视频压缩：上传前先压到 1-2M 码率，8M 的视频压完明显变小。
/// 用 AVAssetExportSession 的中画质（约 1-2M 码率），输出 MP4；
/// 压完没变小或失败就返回 nil，调用方用原视频。
/// 输入是视频数据（相册读出来的），先写临时文件再压，压完读回数据。
enum VideoCompressor {
    /// 目标宽度 540：卡片显示宽约 570 像素，540 放进卡片肉眼看不出糊，
    /// 文件比全屏原尺寸小十几倍，点开快（2026-12-16 用户定）。
    static let targetWidth = 540

    static func compressToPreview(_ data: Data) async -> Data? {
        let fm = FileManager.default
        let tmp = fm.temporaryDirectory
        let src = tmp.appendingPathComponent("preview-src-\(UUID().uuidString).mp4")
        let dst = tmp.appendingPathComponent("preview-compressed-\(UUID().uuidString).mp4")
        defer {
            try? fm.removeItem(at: src)
            try? fm.removeItem(at: dst)
        }
        do { try data.write(to: src) } catch { return nil }
        let asset = AVURLAsset(url: src)
        guard let track = try? await asset.loadTracks(withMediaType: .video).first,
              let naturalSize = try? await track.load(.naturalSize),
              let transform = try? await track.load(.preferredTransform),
              let duration = try? await asset.load(.duration) else { return nil }
        // 旋转后的真实宽高（竖屏视频 naturalSize 常是横的，靠 transform 转正）。
        let rect = CGRect(origin: .zero, size: naturalSize).applying(transform)
        let srcW = abs(rect.width), srcH = abs(rect.height)
        guard srcW > 0, srcH > 0 else { return nil }
        // 已经不宽于 540 且文件不大就不用压。
        if srcW <= CGFloat(targetWidth) && data.count <= 1_500_000 { return nil }
        let scale = min(1, CGFloat(targetWidth) / srcW)
        let outW = max(2, Int((srcW * scale / 2).rounded()) * 2)
        let outH = max(2, Int((srcH * scale / 2).rounded()) * 2)
        // 把原视频装进合成轨道，画面按比例缩到 540 宽再导出。
        let composition = AVMutableComposition()
        guard let compTrack = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid),
              (try? compTrack.insertTimeRange(CMTimeRange(start: .zero, duration: duration), of: track, at: .zero)) != nil else { return nil }
        let videoComposition = AVMutableVideoComposition()
        videoComposition.renderSize = CGSize(width: outW, height: outH)
        videoComposition.frameDuration = CMTime(value: 1, timescale: 30)
        let instruction = AVMutableVideoCompositionInstruction()
        instruction.timeRange = CMTimeRange(start: .zero, duration: duration)
        let layerInstruction = AVMutableVideoCompositionLayerInstruction(assetTrack: compTrack)
        // 先按原方向转正，再整体缩小到目标宽。
        layerInstruction.setTransform(transform.concatenating(CGAffineTransform(scaleX: scale, y: scale)), at: .zero)
        instruction.layerInstructions = [layerInstruction]
        videoComposition.instructions = [instruction]
        guard let session = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetHighestQuality) else { return nil }
        session.outputURL = dst
        session.outputFileType = .mp4
        session.videoComposition = videoComposition
        session.shouldOptimizeForNetworkUse = true
        await session.export()
        guard session.status == .completed,
              let out = try? Data(contentsOf: dst),
              out.count < data.count else { return nil }
        return out
    }
}

/// 上传包自动压小：包超过 20M 时，把包里的 PNG 图无损重压一遍
/// （像素和尺寸不变、文件名不变，.ca 引用不断），压到 20M 以内再传。
/// ZIP 重压省 0MB（PNG 本来就压过），只重压 PNG 才有效。
/// ZYLOVEv1 加密包先解密、压完再加密回去，格式不变。
/// 返回（压后的包，提示文案）；不用压或压不动时返回原包、提示为 nil。
/// 封面图压缩：宽压到 660（卡片显示约 570 像素，660 肉眼看不出糊），
/// 上传的封面图一律先过这里再传（2026-12-16 用户定）。
enum CoverImageCompressor {
    static func compress(_ image: UIImage) -> Data? {
        let maxWidth: CGFloat = 660
        let size = image.size
        let scale = min(1, maxWidth / max(size.width, 1))
        let scaled = UIGraphicsImageRenderer(size: CGSize(width: size.width * scale, height: size.height * scale)).image { _ in
            image.draw(in: CGRect(x: 0, y: 0, width: size.width * scale, height: size.height * scale))
        }
        return scaled.jpegData(compressionQuality: 0.85)
    }
}

enum PackageCompressor {
    static let limitBytes = 20 * 1_000_000

    static func compressIfOversized(_ data: Data) -> (data: Data, note: String?) {
        guard data.count > limitBytes else { return (data, nil) }
        let zip = ZipFoundationAdapter()
        let wasEncrypted = ZyLoveCrypto.isZyLove(data)
        let plain: Data
        if wasEncrypted {
            guard let decrypted = try? ZyLoveCrypto.decrypt(data) else { return (data, nil) }
            plain = decrypted
        } else {
            plain = data
        }
        guard let entries = try? zip.listEntries(in: plain) else { return (data, nil) }
        var out: [(path: String, data: Data)] = []
        var changed = false
        for path in entries {
            guard let entryData = try? zip.readEntry(path, in: plain) else { continue }
            // 只重压 PNG：每张只留更小的那份，万一重压反而变大就留原图。
            if (path as NSString).pathExtension.lowercased() == "png",
               let image = UIImage(data: entryData),
               let reencoded = image.pngData(),
               reencoded.count < entryData.count {
                out.append((path, reencoded))
                changed = true
            } else {
                out.append((path, entryData))
            }
        }
        guard changed, let rebuilt = try? zip.rebuild(entries: out) else { return (data, nil) }
        let final: Data
        if wasEncrypted {
            guard let encrypted = try? ZyLoveCrypto.encrypt(rebuilt) else { return (data, nil) }
            final = encrypted
        } else {
            final = rebuilt
        }
        guard final.count < data.count else { return (data, nil) }
        let note = "包已自动压小：从 \(formatMB(data.count)) 压到 \(formatMB(final.count))。"
        return (final, note)
    }
}

/// 读包里 .ca 画布尺寸：给 iPad 上传检查用。
/// 从 main.caml 里找根图层的 bounds="x y w h"（根图层是文件里第一个图层，
/// 它的 bounds 就是画布尺寸）；读不到（老包没 .ca、解析失败）返回 nil，调用方不拦。
enum PackageCanvas {
    static func size(of packageData: Data) -> CGSize? {
        let zip = ZipFoundationAdapter()
        let plain: Data
        if ZyLoveCrypto.isZyLove(packageData) {
            guard let decrypted = try? ZyLoveCrypto.decrypt(packageData) else { return nil }
            plain = decrypted
        } else {
            plain = packageData
        }
        guard let entries = try? zip.listEntries(in: plain) else { return nil }
        // main.caml 优先 versions/1，其次 versions/0，再退全包。
        let main = entries.first { $0.lowercased().contains("versions/1") && $0.lowercased().hasSuffix("main.caml") }
            ?? entries.first { $0.lowercased().contains("versions/0") && $0.lowercased().hasSuffix("main.caml") }
            ?? entries.first { $0.lowercased().hasSuffix("main.caml") }
        guard let main, let data = try? zip.readEntry(main, in: plain),
              let text = String(data: data, encoding: .utf8) else { return nil }
        let pattern = "bounds=\"([0-9.]+) ([0-9.]+) ([0-9.]+) ([0-9.]+)\""
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              match.numberOfRanges == 5,
              let wRange = Range(match.range(at: 3), in: text),
              let hRange = Range(match.range(at: 4), in: text),
              let w = Double(text[wRange]), let h = Double(text[hRange]),
              w > 0, h > 0 else { return nil }
        return CGSize(width: w, height: h)
    }

    /// 是不是 iPhone 细长尺寸（宽高比 < 0.7，如 428×926、720×1280）。
    static func isIPhoneTall(_ size: CGSize) -> Bool {
        size.height > 0 && size.width / size.height < 0.7
    }
}

/// 封面图本地缓存：只缓存 JPG 静态封面，上限 50MB，满了删最旧的；视频不缓存。
/// 键是封面地址的 SHA256，文件名与地址一一对应。
/// 封面图内存缓存：解好的图放内存里，滑回去直接拿，不用重新读盘解码。
/// 只有磁盘缓存的话，滑下去再滑回来每张卡都要重新读盘+解码，看着就是重新加载。
/// 跟 SDWebImage 一样做两级缓存（内存+磁盘），内存命中立刻显示。
/// NSCache 自己管内存压力，系统紧张时自动清，不用我们操心。
final class ThumbnailMemoryCache {
    static let shared = ThumbnailMemoryCache()
    private let cache = NSCache<NSString, UIImage>()
    private init() {
        // 内存里最多留 64MB 的解好图（M1 内存紧，100MB 加堆叠卡容易被系统清缓存反复重解）。
        cache.totalCostLimit = 64 * 1024 * 1024
    }
    func image(for urlString: String) -> UIImage? {
        cache.object(forKey: urlString as NSString)
    }
    func store(_ image: UIImage, for urlString: String) {
        // 按像素数算代价（宽×高×4 字节），大图占得多、先出局。
        let cost = Int(image.size.width * image.size.height * 4)
        cache.setObject(image, forKey: urlString as NSString, cost: cost)
    }
}

final class ThumbnailDiskCache {
    static let shared = ThumbnailDiskCache()
    private let dir: URL
    private let queue = DispatchQueue(label: "thumbnail-disk-cache", attributes: .concurrent)
    private let maxBytes: Int64 = 50 * 1024 * 1024

    private init() {
        dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("cover-thumbs", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    private func fileURL(for urlString: String) -> URL {
        let digest = SHA256.hash(data: Data(urlString.utf8))
        let name = digest.map { String(format: "%02x", $0) }.joined()
        return dir.appendingPathComponent(name + ".jpg")
    }

    /// 读缓存：命中返回数据，没命中返回 nil。并发读，不再串行排队；
    /// 不再每次命中改修改时间（那是每张卡一次写盘操作），淘汰按写入时间近似。
    func data(for urlString: String) -> Data? {
        queue.sync {
            try? Data(contentsOf: fileURL(for: urlString))
        }
    }

    /// 当前占了多少字节（清理页量“封面图”那项用）。
    func totalBytes() -> UInt64 {
        queue.sync(flags: .barrier) {
            guard let files = try? FileManager.default.contentsOfDirectory(
                at: dir, includingPropertiesForKeys: [.fileSizeKey]) else { return 0 }
            var total: UInt64 = 0
            for url in files {
                if let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize {
                    total += UInt64(size)
                }
            }
            return total
        }
    }

    /// 清掉全部封面缩略图（清理页清“封面图”那项用；目录本身不动）。
    /// 同步清：清理完立刻重量的数才准（目录最多 50MB，清起来很快）。
    func clear() {
        queue.sync(flags: .barrier) {
            guard let files = try? FileManager.default.contentsOfDirectory(at: self.dir, includingPropertiesForKeys: nil) else { return }
            for url in files {
                try? FileManager.default.removeItem(at: url)
            }
        }
    }

    private var storesSinceEnforce = 0

    /// 写缓存：限额扫描节流（每写 30 张才全扫一次），
    /// 以前每写一张全目录扫描，串行队列里堵住后面的封面读取。
    func store(_ data: Data, for urlString: String) {
        queue.async(flags: .barrier) {
            let url = self.fileURL(for: urlString)
            try? data.write(to: url, options: .atomic)
            self.storesSinceEnforce += 1
            if self.storesSinceEnforce >= 30 {
                self.storesSinceEnforce = 0
                self.enforceLimit()
            }
        }
    }

    private func enforceLimit() {
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(
            at: dir, includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey]) else { return }
        var total: Int64 = 0
        var sized: [(url: URL, size: Int64, date: Date)] = []
        for url in files {
            guard let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey]),
                  let size = values.fileSize, let date = values.contentModificationDate else { continue }
            total += Int64(size)
            sized.append((url, Int64(size), date))
        }
        guard total > maxBytes else { return }
        // 最旧的先删。
        for item in sized.sorted(by: { $0.date < $1.date }) {
            try? fm.removeItem(at: item.url)
            total -= item.size
            if total <= maxBytes { break }
        }
    }
}

/// 封面线路健康记录：哪条线刚超时/连不上，就先记它“死”5 分钟，
/// 后面的封面直接跳过它，不再每张卡都去撞一遍死线、白等超时。
/// 拉通一次立刻摘掉死记号；404 是文件问题不算线死，不记。
final class CoverLineHealth: @unchecked Sendable {
    static let shared = CoverLineHealth()
    private let lock = NSLock()
    private var deadUntil: [String: Date] = [:]
    private init() {}

    func isDead(_ host: String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard let until = deadUntil[host] else { return false }
        if until > Date() { return true }
        deadUntil[host] = nil
        return false
    }

    func markDead(_ host: String) {
        lock.lock(); defer { lock.unlock() }
        deadUntil[host] = Date().addingTimeInterval(300)
    }

    func markAlive(_ host: String) {
        lock.lock(); defer { lock.unlock() }
        deadUntil[host] = nil
    }
}

/// 封面下载限流：一屏十几张卡、每张又多线竞速，不限流就是近百个请求
/// 一起挤，排队等到超时、好线也跟着失败（连国内节点封面全拉不出就是这么来的）。
/// 同时最多 6 张封面在拉，其余排队；卡滑出屏幕任务取消，排队名额自动让出。
final class CoverLoadGate: @unchecked Sendable {
    static let shared = CoverLoadGate()
    private let lock = NSLock()
    private let limit = 6
    private var running = 0
    private var waiters: [(UUID, CheckedContinuation<Bool, Never>)] = []
    private init() {}

    /// 拿到名额返回 true；排队中被取消返回 false。
    func acquire() async -> Bool {
        let id = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (cont: CheckedContinuation<Bool, Never>) in
                lock.lock()
                if Task.isCancelled {
                    lock.unlock()
                    cont.resume(returning: false)
                } else if running < limit {
                    running += 1
                    lock.unlock()
                    cont.resume(returning: true)
                } else {
                    waiters.append((id, cont))
                    lock.unlock()
                }
            }
        } onCancel: {
            lock.lock()
            if let i = waiters.firstIndex(where: { $0.0 == id }) {
                let waiter = waiters.remove(at: i)
                lock.unlock()
                waiter.1.resume(returning: false)
            } else {
                lock.unlock()
            }
        }
    }

    func release() {
        lock.lock()
        if waiters.isEmpty {
            running = max(0, running - 1)
            lock.unlock()
        } else {
            // 名额直接转交队首，running 不变。
            let waiter = waiters.removeFirst()
            lock.unlock()
            waiter.1.resume(returning: true)
        }
    }
}

/// 封面在飞合并 + 失败负缓存：同一张封面多处同时要（网格/详情/排行）
/// 只下一次；拉失败 60 秒内不再重试，滑回来不反复撞死线占名额。
final class CoverLoadCoordinator: @unchecked Sendable {
    static let shared = CoverLoadCoordinator()
    private let lock = NSLock()
    private var inFlight: [String: Task<UIImage?, Never>] = [:]
    private var failedUntil: [String: Date] = [:]
    private init() {}

    func load(_ urlString: String,
              work: @escaping @Sendable () async -> UIImage?) async -> UIImage? {
        lock.lock()
        if let until = failedUntil[urlString], until > Date() {
            lock.unlock()
            return nil
        }
        if let task = inFlight[urlString] {
            lock.unlock()
            return await task.value
        }
        let task = Task<UIImage?, Never> { await work() }
        inFlight[urlString] = task
        lock.unlock()
        let result = await task.value
        lock.lock()
        inFlight[urlString] = nil
        if result == nil {
            failedUntil[urlString] = Date().addingTimeInterval(60)
        } else {
            failedUntil[urlString] = nil
        }
        lock.unlock()
        return result
    }
}

/// 封面图：先读本地磁盘缓存，命中直接显示；没命中下载后存缓存再显示。
/// 只给 JPG 静态封面用，视频封面不走这里。
/// 目录封面只走香港线（旧镜像线去掉、目录仓库转私有）。
/// 导出页的行封面也共用这里（所以不标 private）。
struct CachedCoverImage: View {
    let urlString: String
    /// 显示方式：默认铺满裁切（卡片/封面用）；预览大图用 .fit，整张都看得见。
    var contentMode: ContentMode = .fill
    @State private var image: UIImage?

    /// 同一封面文件的全部线路（按快慢排好、去重、死线剔除）：
    /// 目录表里是 jsDelivr 系地址，拆出尾巴路径换各线前缀；
    /// 拆不出的地址（导出页本地封面等）原样一条，不拦着拉。
    private static func candidateURLStrings(for urlString: String) -> [String] {
        // 旧镜像线去掉、目录仓库转私有：封面只走香港线。
        // 目录表里写的旧镜像地址拆出尾巴换香港前缀；拆不出的原样一条。
        // 封面先走缓存线（assetBase）、失败回退香港线，两条竞速谁先到用谁。
        for marker in ["zylovehh/win97-catalog@main/", "zylovehh/win97-catalog/main/"] {
            if let range = urlString.range(of: marker) {
                let tail = String(urlString[range.upperBound...])
                var urls = [MirrorConfig.assetBase + "/" + tail,
                            "https://hk.zytendies.cc.cd/gh/zylovehh/win97-catalog@main/" + tail]
                var seen = Set<String>()
                urls = urls.filter { seen.insert($0).inserted }
                return urls
            }
        }
        return [urlString]
    }

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image).resizable().aspectRatio(contentMode: contentMode)
            } else {
                RoundedRectangle(cornerRadius: 16)
                    .fill(.quaternary)
                    .overlay { Image(systemName: "photo").foregroundStyle(.secondary) }
            }
        }
        // 滑动时 LazyVGrid 会复用卡片：旧图的 @State 还在，新图没来之前，
        // 卡片会先露一张错位的旧图、等新图到了才回正。地址一变就先把旧图清掉，
        // 只露占位，等新图到了再显示，就不闪错位的图了。
        .onChange(of: urlString) { _, _ in image = nil }
        .animation(nil, value: image != nil)
        .task(id: urlString) {
            // 先查内存：滑回去的卡直接拿解好的图，立刻显示，不用重新读盘解码。
            if let mem = ThumbnailMemoryCache.shared.image(for: urlString) {
                image = mem
                return
            }
            // 读盘、下载、解码在后台做，主线程只负责显示；
            // 卡滑出屏幕任务取消，下载和排队名额跟着让出来，不占着线。
            let img = await Self.loadCover(urlString)
            if !Task.isCancelled {
                image = img
            }
        }
    }

    /// 拉一张封面：磁盘缓存命中直接用；没命中限流后多线竞速，
    /// 全失败隔 1.2 秒再试一轮（第二轮死线已被剔除，只撞通的线）。
    /// 封面下采样解码：卡片显示宽约 180pt，解到最长边 900 像素足够，
    /// 不把原图全尺寸解进内存，滚动时少占内存少掉帧（build65）。
    private nonisolated static func downsampled(_ data: Data) -> UIImage? {
        let options: [CFString: Any] = [kCGImageSourceShouldCache: false]
        guard let source = CGImageSourceCreateWithData(data as CFData, options as CFDictionary) else {
            return UIImage(data: data)
        }
        let thumbOptions: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 900,
            kCGImageSourceShouldCacheImmediately: true
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbOptions as CFDictionary) else {
            return UIImage(data: data)
        }
        return UIImage(cgImage: cg)
    }

    private nonisolated static func loadCover(_ urlString: String) async -> UIImage? {
        await CoverLoadCoordinator.shared.load(urlString) {
            await loadCoverImpl(urlString)
        }
    }

    private nonisolated static func loadCoverImpl(_ urlString: String) async -> UIImage? {
        if let data = ThumbnailDiskCache.shared.data(for: urlString),
           let raw = downsampled(data) {
            let decoded = raw.preparingForDisplay() ?? raw
            ThumbnailMemoryCache.shared.store(decoded, for: urlString)
            return decoded
        }
        for attempt in 0..<2 {
            if attempt > 0 {
                // 线刚被记死就不再撞第二轮，负缓存 60 秒后滑回来再试。
                if let host = candidateURLStrings(for: urlString).first
                    .flatMap({ URL(string: $0)?.host }),
                   CoverLineHealth.shared.isDead(host) { return nil }
                try? await Task.sleep(nanoseconds: 1_200_000_000)
            }
            if Task.isCancelled { return nil }
            guard await CoverLoadGate.shared.acquire() else { return nil }
            let raw = await race(candidateURLStrings(for: urlString), cacheKey: urlString)
            CoverLoadGate.shared.release()
            if let raw {
                let decoded = raw.preparingForDisplay() ?? raw
                ThumbnailMemoryCache.shared.store(decoded, for: urlString)
                return decoded
            }
        }
        return nil
    }

    /// 多线竞速：前三条同时上，还没出图就每隔 0.8 秒加一条，
    /// 谁先拉到用谁、其余立刻取消。慢线不堵快线，死线也不用等它超时才换。
    private nonisolated static func race(_ urls: [String], cacheKey: String) async -> UIImage? {
        await withTaskGroup(of: UIImage?.self) { group in
            for (index, u) in urls.enumerated() {
                group.addTask {
                    if index >= 3 {
                        try? await Task.sleep(nanoseconds: UInt64(index - 2) * 800_000_000)
                    }
                    if Task.isCancelled { return nil }
                    return await load(u, cacheKey: cacheKey)
                }
            }
            for await result in group {
                if let result {
                    group.cancelAll()
                    return result
                }
            }
            return nil
        }
    }

    /// 拉一幅封面：200 才算拉到，图能解开才存缓存、才显示；不成返回 nil。
    /// 单线 5 秒没动静就放弃并记死线（以前 8 秒、还每张卡重复撞）。
    /// cacheKey 固定用主链地址，备用链拉到的图也存在主链名下，下次直接命中缓存。
    private nonisolated static func load(_ urlString: String, cacheKey: String) async -> UIImage? {
        guard let url = URL(string: urlString) else { return nil }
        var request = URLRequest(url: url)
        request.timeoutInterval = 5
        // 封面带令牌（只发自家域名）：宽限关了封面也不能全灭；
        // 优先级放低，目录/包请求先走。
        CatalogAuth.apply(to: &request)
        request.networkServiceType = .background
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard (response as? HTTPURLResponse)?.statusCode == 200,
                  let img = downsampled(data) else { return nil }
            if let host = url.host { CoverLineHealth.shared.markAlive(host) }
            // 磁盘只存缩好的图，不存原图：读盘解码都快，50MB 能装更多张。
            ThumbnailDiskCache.shared.store(img.jpegData(compressionQuality: 0.82) ?? data,
                                            for: cacheKey)
            return img
        } catch {
            // 超时/连不上/域名解析不了才记死线；自己取消的、404 的不记。
            if let host = url.host, let urlError = error as? URLError,
               urlError.code != .cancelled {
                CoverLineHealth.shared.markDead(host)
            }
            return nil
        }
    }
}

/// 发版角标：用于一眼确认手机上装的是哪个版本。tag 来自 BuildInfo，
/// 编包时由 Codemagic 按“日期-构建号”盖戳（见 codemagic.yaml），
/// 本地没盖戳时用 BuildInfo.swift 里的 fallback。
enum AppBuild {
    static let version = "V6"
    static let tag = BuildInfo.tag
}

/// 目录筛选结果缓存盒（引用类型，body 里改它不触发界面刷新）。
final class CatalogFilterCache {
    var key = ""
    var categories: [String] = ["全部"]
    var iphone: [CatalogItem] = []
    var ipad: [CatalogItem] = []
}

struct CatalogView: View {
    @EnvironmentObject private var state: AppState
    @EnvironmentObject private var accountStore: AccountStore
    @Environment(\.colorScheme) private var scheme
    @StateObject private var store = CatalogStore()
    @StateObject private var favorites = FavoritesStore()
    /// 筛选/排序/分类结果缓存：目录、搜索、分类、下载计数没变就不重算。
    /// 以前 body 每重算一次就过滤+排序好几遍，放歌时一秒几十遍。
    @State private var filterCache = CatalogFilterCache()
    @State private var segment = 0 // 0 iPhone，1 iPad
    /// 音乐播放器全 App 共用一个（顶行右边的音乐按钮和歌单用它）。
    /// 不能用 @StateObject 挂本页：iPad 切到导入/管理页目录页被拆掉，
    /// 播放器跟着销毁音乐就停；手机页面重建时自动播放标记清零，
    /// 点目录按钮回页会自己开播。共用单例两处一起治。
    /// 只透传引用、不观察：电平每 0.03 秒变一次，观察了整页跟着每秒重算约 33 次。
    /// 真需要律动的音乐按钮和歌单页自己观察（MusicBounceButton / CatalogPlaylistView）。
    private let musicPlayer = CatalogMusicPlayer.shared
    /// 网格/列表切换：false 网格（原来的卡片网格），true 列表（多列堆叠轮播）。
    /// 存在 AppState 里（state.listMode），底下目录按钮的图标也要跟着它换，
    /// 所以不能只放本页的 @State。
    /// 歌单 sheet（点顶行右边的音乐按钮弹出）。
    @State private var showingPlaylist = false
    /// 网格滚动中：分类栏星光先停，滚动帧率优先；停稳自动恢复。
    @State private var catalogScrolling = false
    @State private var scrollIdleTask: Task<Void, Never>?
    /// 分类栏右边导航栏胶囊快捷：展开面板、当前打开的快捷页、自定义勾选。
    @State private var showShortcutPanel = false
    @State private var shortcutSheet: ShortcutDestination?
    @State private var showShortcutEditor = false
    @AppStorage("win97-shortcut-ids") private var shortcutIDsRaw = "import,scan,export,installed,theme,music,tutorial,token,routes,adminLogin,account,software"
    /// 教学视频快捷只自动补一次：老用户存的勾选里没有它，补上；之后自己删掉不再硬塞回来。
    @AppStorage("win97-shortcut-tutorial-added") private var shortcutTutorialAdded = false
    @AppStorage("win97-shortcut-account-added") private var shortcutAccountAdded = false
    @AppStorage("win97-shortcut-software-added") private var shortcutSoftwareAdded = false
    /// 上次用的快捷：展开时那一行白底深字，照原版手机版选中态。
    @AppStorage("win97-shortcut-last") private var lastShortcutRaw = ""
    @Namespace private var segmentNS
    /// 卡片原位展开详情：封面从卡片位置放大到详情大封面，关闭缩回原卡。
    @Namespace private var cardExpandNS
    @State private var expandedItemID: String?
    @State private var expandedSourceID = ""
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var query = ""
    @State private var searchText = ""
    @State private var searchDebounce: Task<Void, Never>?
    @State private var selectedCategory = "全部"
    @State private var previewItem: CatalogItem?
    @State private var adminBusy = false
    @State private var adminMessage = ""
    @State private var adminMessageIsError = false
    @State private var showRegisterPrompt = false
    @State private var showUserLogin = false
    /// 用户登入状态：变了就重拉目录（登入后目录出来，退出后目录空）。
    @AppStorage("win97-user-nick") private var userNick = ""
    @State private var showingAdd = false
    /// 查看器分享进来的一套（包 + 视频，视频可空）：去重后打开上传页，包和视频都已填好。
    @State private var shareUpload: ShareUploadRequest?
    /// 分享进来的包目录里已经有了：弹提示告诉管理员是哪张，不导入。
    @State private var shareDuplicateTitle: String?
    @State private var itemToDelete: CatalogItem?
    @State private var videoReplaceItem: CatalogItem?
    /// 列数：手机 2 列；iPad 横屏 5 列、竖屏 iPhone 页 3 列/iPad 页 4 列，
    /// 卡片够大铺满屏宽，不再小卡挤顶部一排、下边大片空（哥哥真机 2026-12-29）。
    /// 不用 adaptive（实测 adaptive 在 iPad 上会算出宽窄不一的列，卡片一大一小对不齐），
    /// 直接按屏宽算死每列宽，列列等宽。
    private var catalogColumnCount: Int {
        // 三列小卡档（state.gridThreeColumns）：手机 2→3 列，iPad 原列数 +2。
        let extra = state.gridThreeColumns ? 1 : 0
        if UIDevice.current.userInterfaceIdiom == .pad {
            let landscape = UIScreen.main.bounds.width > UIScreen.main.bounds.height
            if segment == 1 { return (landscape ? 5 : 4) + extra }
            return (landscape ? 5 : 3) + extra
        } else {
            return 2 + extra
        }
    }

    private var catalogCardWidth: CGFloat {
        (UIScreen.main.bounds.width - 32 - CGFloat(catalogColumnCount - 1) * 12) / CGFloat(catalogColumnCount)
    }

    private var columns: [GridItem] {
        Array(repeating: GridItem(.fixed(catalogCardWidth), spacing: 12), count: catalogColumnCount)
    }

    /// 筛选缓存键：目录版本、搜索词、分类、下载计数汇总任一变了才重算。
    private var filterCacheKey: String {
        let remoteSum = store.remoteDownloadCounts.values.reduce(0, +)
        let localSum = store.localDownloadCounts.values.reduce(0, +)
        return "\(store.itemsVersion)|\(query)|\(selectedCategory)|\(remoteSum)|\(localSum)|\(store.remoteDownloadCounts.count)"
    }

    private func refreshFilterCacheIfNeeded() {
        let key = filterCacheKey
        guard filterCache.key != key else { return }
        filterCache.key = key
        var seen = Set<String>()
        var cats = ["全部"]
        for item in store.items {
            for tag in item.tags where !seen.contains(tag) {
                seen.insert(tag)
                cats.append(tag)
            }
        }
        filterCache.categories = cats
        filterCache.iphone = sortedByDownloads(store.items.filter { matches($0, device: "iphone") })
        filterCache.ipad = sortedByDownloads(store.items.filter { matches($0, device: "ipad") })
    }

    private func matches(_ item: CatalogItem, device: String) -> Bool {
        guard item.device == device else { return false }
        let categoryOK = selectedCategory == "全部"
            || item.tags.contains(selectedCategory)
        let queryOK = query.isEmpty
            || item.title.localizedCaseInsensitiveContains(query)
            || item.tags.contains { $0.localizedCaseInsensitiveContains(query) }
        return categoryOK && queryOK
    }

    /// 全部分类：全部 + 目录里出现过的标签（缓存，见 filterCache）。
    private var categories: [String] {
        refreshFilterCacheIfNeeded()
        return filterCache.categories
    }

    /// 搜标题或标签 + 分类筛选后的卡片：置顶最前，其余按下载次数从多到少
    /// （只影响本机显示顺序，目录表不动）。结果缓存，输入没变不重算。
    private var filteredItems: [CatalogItem] {
        refreshFilterCacheIfNeeded()
        return filterCache.iphone
    }

    /// 目录排序：置顶最前，新上架（7 天内）在置顶后按上架时间新→旧，
    /// 7 天后/旧条目按有效下载次数从多到少（口径见 CatalogStore.sortedItems）。
    private func sortedByDownloads(_ items: [CatalogItem]) -> [CatalogItem] {
        CatalogStore.sortedItems(items) { store.effectiveDownloads($0) }
    }

    /// iPad 页的壁纸：目录里 device 是 ipad 的条目，同样按分类/搜索过滤、下载次数排序。
    private var ipadItems: [CatalogItem] {
        refreshFilterCacheIfNeeded()
        return filterCache.ipad
    }

    var body: some View {
        NavigationStack {
            // 药丸那排在上、内容在下（上下排布）：药丸一直固定不动，
            // 内容区（ScrollView 的框）就从药丸底边开始，卡片结构上进不了
            // 药丸那一排——这是 V2.9.12~15 四版浮层失败后定下的排法，不动它。
            // 搜索+分类浮在内容区顶边（药丸下边那一截）：上滑搜索收起、
            // 分类顶到药丸下边固定，封面从分类下边穿过去；下滑回顶搜索归位。
            // 浮层只盖内容区、不盖药丸，所以旧毛病（卡片滑进药丸）不会回来。
            VStack(spacing: 0) {
                // 所有按钮都跟底部 dock 栏一样做液态玻璃（药丸分段条、切换钮、音乐钮、
                // 搜索框），不再是全黑实心；分类那排是系统 bordered 钮，iOS 26 上也是玻璃。
                VStack(spacing: UIDevice.current.userInterfaceIdiom == .pad ? 4 : 8) {
                    // 顶行三段：左切换（网格/列表）、中 iPhone/iPad 分段条、右音乐按钮。
                    HStack(spacing: 16) {
                        // 左：网格/列表切换圆钮，图标是要切过去的那种（网格里显示列表图标）。
                        Button {
                            // 三档循环：2 列网格 → 3 列网格 → 堆叠列表 → 回 2 列。
                            // 切换绝不带动画：网格/堆叠互切再加每张封面的同位匹配，
                            // 弹簧动画收不了尾，真机切一次布局就乱、再点切不动
                            // （2026-12-18 截图）。直接切，布局一次算对。
                            expandedItemID = nil
                            expandedSourceID = ""
                            state.cycleCatalogLayout()
                                } label: {
                            Image(systemName: state.catalogNextLayoutIcon)
                                .foregroundStyle(.white)
                                .contentTransition(.symbolEffect(.replace))
                        }
                        .buttonStyle(RoundGlassButtonStyle())
                        .frame(width: 44, height: 44)
                        .contentShape(Circle())
                        .layoutPriority(1)
                        .accessibilityLabel("切换目录布局")
                        // 中：iPhone / iPad 分段条（收窄：iPad 最多 560 宽，
                        // iPhone 上留出左右两个圆形按钮的位置），选中的那段稍亮一点。
                        HStack(spacing: 4) {
                            ForEach([(0, "iPhone"), (1, "iPad")], id: \.0) { value, label in
                                Button(label) { segment = value; PolishHaptic.tap() }
                                    .font(.subheadline.weight(segment == value ? .semibold : .regular))
                                    .foregroundStyle(segment == value ? .white : .white.opacity(0.7))
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 8)
                                    // 选中那段放大一下再弹回：回弹要看得见，不能只靠药丸滑动。
                                    .scaleEffect(segment == value ? 1.1 : 1.0)
                                    .animation(.spring(response: 0.5, dampingFraction: 0.4), value: segment)
                                    .background {
                                        if segment == value {
                                            SegmentSelectedBackground()
                                                .matchedGeometryEffect(id: "segmentPill", in: segmentNS)
                                        }
                                    }
                                    .buttonStyle(PressBounceButtonStyle())
                                    .contentShape(Capsule().inset(by: 2))
                            }
                        }
                        .padding(4)
                        .modifier(LiquidGlassSegmented())
                        // 回弹要明显：弹簧放慢、阻尼放小，药丸滑过去带一点过冲。
                        .animation(.spring(response: 0.5, dampingFraction: 0.4), value: segment)
                        // iPad 上分段条不拉满屏：最多 560 宽，居中放。
                        .frame(maxWidth: 560)
                        // 右：音乐按钮（放歌时跟着律动放大缩小、不转圈，点一下弹歌单）。
                        MusicBounceButton(player: musicPlayer) { showingPlaylist = true }
                    }
                    .padding(.horizontal)
                    .padding(.bottom, 2)
                }
                // 顶栏永远压在内容上层：堆叠卡片再怎么定位也盖不住切换钮。
                .zIndex(2)

                Group {
                    if segment == 0 {
                        discoverView
                    } else {
                        myView
                    }
                }
                .zIndex(0)
            }
            .background(AppBackgroundView())
            // V2.9.7：“目录”标题和右上角头像都不要了——头像挪到管理页，
            // 内容直接贴到状态栏下边，导航栏不留空条。
            .navigationBarTitleDisplayMode(.inline)
            .toolbar(.hidden, for: .navigationBar)
            .sheet(isPresented: $showingPlaylist) {
                CatalogPlaylistView(player: musicPlayer)
            }
            .sheet(item: $shortcutSheet) { destination in
                shortcutDestinationView(destination)
            }
            .sheet(isPresented: $showShortcutEditor) {
                shortcutEditorView
            }
            .task { await store.fetch() }
            .onChange(of: userNick) { _, _ in
                Task { await store.fetch() }
            }
            .onChange(of: accountStore.currentUser) { _, _ in
                Task { await store.fetch() }
            }
            // 注册提示和用户登入页挂在目录页根上：网格/堆叠两种布局、
            // 没登入的空目录页点「去注册/登录」都能弹，不靠搜索框那行。
            .alert("先注册或登录", isPresented: $showRegisterPrompt) {
                Button("去注册/登录") { showUserLogin = true }
                Button("取消", role: .cancel) {}
            } message: {
                Text("注册或登录后就能看目录、下载壁纸，管理登入也可以。")
            }
            .sheet(isPresented: $showUserLogin) {
                NavigationStack { UserLoginView() }
            }
            .overlay {
                // 原位展开的详情浮层：盖住目录，封面跟卡片封面同位匹配放大；
                // 关闭时详情自己先淡出文字背景，再缩回原卡位置。
                if let expandedItemID,
                   let item = store.items.first(where: { $0.id == expandedItemID }) {
                    CatalogDetailView(
                        item: item,
                        store: store,
                        favorites: favorites,
                        isAdmin: isOwnerNow,
                        adminBusy: adminBusy,
                        onPreview: {
                            if let live = store.items.first(where: { $0.id == item.id }) { previewItem = live }
                        },
                        onDownload: {
                            if let live = store.items.first(where: { $0.id == item.id }) {
                                await downloadAndInstall(live)
                            }
                        },
                        onTogglePin: { Task { await adminTogglePin(item) } },
                        onDelete: {
                            itemToDelete = store.items.first(where: { $0.id == item.id }) ?? item
                        },
                        onReplaceVideo: {
                            videoReplaceItem = store.items.first(where: { $0.id == item.id }) ?? item
                        },
                        heroNamespace: cardExpandNS,
                        heroID: expandedSourceID,
                        onClose: { closeExpanded() }
                    )
                    .zIndex(10)
                }
            }
            .sheet(item: $previewItem) { item in
                PreviewPlayerView(item: item)
            }
            .sheet(isPresented: $showingAdd) {
                AddWallpaperView(store: store, onAdded: { showingAdd = false })
            }
            .sheet(item: $shareUpload) { request in
                AddWallpaperView(store: store, onAdded: { shareUpload = nil },
                                 prefilledTitle: request.tendiesName,
                                 prefilledTendiesName: request.tendiesName,
                                 prefilledTendiesData: request.tendiesData,
                                 prefilledVideoData: request.videoData)
            }
            .alert("目录里已有这张壁纸", isPresented: Binding(
                get: { shareDuplicateTitle != nil },
                set: { if !$0 { shareDuplicateTitle = nil } }
            )) {
                Button("知道了", role: .cancel) { shareDuplicateTitle = nil }
            } message: {
                Text(shareDuplicateTitle.map { "「\($0)」已经在目录里了（包一样），不用再传。" } ?? "")
            }
            // 底部目录按钮切布局时也清掉展开同位匹配，免得残留封面拖乱新布局。
            .onChange(of: state.listMode) { _, _ in
                expandedItemID = nil
                expandedSourceID = ""
            }
            .onChange(of: state.gridThreeColumns) { _, _ in
                expandedItemID = nil
                expandedSourceID = ""
            }
            .onChange(of: state.sharedUploadRequest) { _, request in
                if let request { handleShareUpload(request) }
            }
            .onAppear {
                if !shortcutTutorialAdded {
                    shortcutTutorialAdded = true
                    if !selectedShortcuts.contains(.tutorial) {
                        var ids = selectedShortcuts
                        if let i = ids.firstIndex(of: .adminLogin) {
                            ids.insert(.tutorial, at: i)
                        } else {
                            ids.append(.tutorial)
                        }
                        shortcutIDsRaw = ids.map(\.rawValue).joined(separator: ",")
                    }
                }
                if !shortcutAccountAdded {
                    shortcutAccountAdded = true
                    if !selectedShortcuts.contains(.account) {
                        var ids = selectedShortcuts
                        ids.append(.account)
                        shortcutIDsRaw = ids.map(\.rawValue).joined(separator: ",")
                    }
                }
                if !shortcutSoftwareAdded {
                    shortcutSoftwareAdded = true
                    if !selectedShortcuts.contains(.software) {
                        var ids = selectedShortcuts
                        ids.append(.software)
                        shortcutIDsRaw = ids.map(\.rawValue).joined(separator: ",")
                    }
                }
                if let request = state.sharedUploadRequest { handleShareUpload(request) }
                // 回目录页同步已下载状态：别处清了缓存/文件没了，
                // 这里别再显「已下载」；文件还在的保持已下载。
                store.refreshDownloadedState()
                // 登入状态跟目录对不上（别处登入/退出）就重拉：
                // 登入了目录出来，退出了目录清空提示注册。
                if store.needsLogin == CatalogAuth.isLoggedIn {
                    Task { await store.fetch() }
                }
                // 进 App / 回目录页拉最新下载总数，卡片次数和排行跟着新。
                Task { await store.fetchRemoteDownloadCounts() }
                // 自动播放不在这里触发：回目录页/点目录按钮不许自己开播，
                // 只在进软件进主界面那一次由 ContentView 调 autoplayIfNeeded。
                // 已在播的切页不断，暂停过的切页也不开播。
            }
            // 缓存清理完了（V2.9）：先同步已下载状态（文件没了的回到
            // 未下载，文件还在的保持已下载），再重新拉目录
            // （清理会把缓存的目录表和视频清掉）。
            .onReceive(NotificationCenter.default.publisher(for: .win97CacheCleaned)) { _ in
                store.refreshDownloadedState()
                Task { await store.fetch() }
            }
            .sheet(item: $videoReplaceItem) { item in
                ReplaceVideoView(store: store, item: item, onDone: {
                    videoReplaceItem = nil
                    adminMessage = "视频已换好。"
                    adminMessageIsError = false
                })
            }
            .alert("删除这张壁纸？", isPresented: Binding(
                get: { itemToDelete != nil },
                set: { if !$0 { itemToDelete = nil } }
            )) {
                Button("删除", role: .destructive) {
                    if let item = itemToDelete { Task { await adminDelete(item) } }
                }
                Button("取消", role: .cancel) { itemToDelete = nil }
            } message: {
                Text("只从目录表里删掉这条，仓库里的文件还留着。")
            }
        }
    }

    /// 查看器分享进来的一套（包 + 视频）：先按包的描述符 UUID 去重，
    /// 目录里已经有了就弹提示不导入；没重复就打开上传页，包和视频都已填好。
    /// 老条目没记 UUID 时比不上，就直接开上传页（上传时再按包比一次）。
    private func handleShareUpload(_ request: ShareUploadRequest) {
        state.sharedUploadRequest = nil
        if let uuid = request.descriptorUUID,
           !isSharedPlaceholderDescriptorUUID(uuid),
           let dup = store.item(withUUID: uuid) {
            shareDuplicateTitle = dup.title
            return
        }
        shareUpload = request
    }

    // MARK: - iPhone 页

    /// 目录骨架屏：跟真网格同列数同比例，扫光占位。
    private var catalogSkeleton: some View {
        LazyVGrid(columns: columns, spacing: 12) {
            ForEach(0..<(catalogColumnCount * 2), id: \.self) { _ in
                PolishSkeletonBlock()
                    .aspectRatio(9 / 19.5, contentMode: .fit)
            }
        }
        .padding(.horizontal)
        .accessibilityLabel("正在拉目录")
    }

    /// 没登入的空目录：不显示壁纸，提示先注册/登录（管理登入也可以）。
    private var loginPromptView: some View {
        VStack(spacing: 14) {
            PolishEmptyState(systemName: "person.crop.circle.badge.plus",
                             title: "先注册或登录",
                             subtitle: "注册或登录后就能看目录、下载壁纸，管理登入也可以。")
            Button("去注册/登录") { showUserLogin = true }
                .buttonStyle(GlassButtonStyle())
            Spacer()
        }
        .frame(maxWidth: .infinity)
    }

    private var discoverView: some View {
        VStack(spacing: 8) {
            if store.needsLogin && store.items.isEmpty {
                if !state.listMode { discoverSearchRow; discoverCategoryBar }
                loginPromptView
            } else if store.loading && store.items.isEmpty {
                // 骨架屏先占住卡片形状扫光，目录到了直接换真卡，布局不跳。
                if !state.listMode { discoverSearchRow; discoverCategoryBar }
                catalogSkeleton
                Spacer()
            } else if store.items.isEmpty {
                if !state.listMode { discoverSearchRow; discoverCategoryBar }
                PolishEmptyState(systemName: "wifi.exclamationmark",
                                 title: "目录没拉到",
                                 subtitle: "检查网络后重新拉取，拉到的目录会先存本机，下次打开先显示。")
                Button("重新拉取") { Task { await store.fetch() } }
                    .buttonStyle(GlassButtonStyle())
                Spacer()
            } else if !state.listMode {
                // 网格结构恒定、空结果只叠提示，搜索框永不重建，
                // 不然拼音组词会被打断、汉字打不出来。
                catalogGrid(for: filteredItems, showFilterHeader: true)
                    .overlay {
                        if filteredItems.isEmpty {
                            VStack(spacing: 12) {
                                PolishEmptyState(systemName: "magnifyingglass",
                                                 title: "没有符合的壁纸",
                                                 subtitle: "换个关键词或分类试试，或者清掉筛选看全部。")
                                Button("清掉筛选") {
                                    searchText = ""
                                    query = ""
                                    selectedCategory = "全部"
                                }
                                .buttonStyle(GlassButtonStyle())
                            }
                            .padding(.top, 160)
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                        }
                    }
            } else if state.listMode {
                // 列表模式：多列堆叠轮播（iPhone 两列、iPad 横屏六列竖屏三列）。
                // V2.9.7：堆叠通到底边——卡片一直延到屏幕底边，底栏上面不留黑空。
                CatalogStackView(
                    items: filteredItems,
                    favorites: favorites,
                    isAdmin: isOwnerNow,
                    adminBusy: adminBusy,
                    isDownloaded: { [downloadedIDs = store.downloadedIDSet] item in downloadedIDs.contains(item.id) },
                    downloadCount: { store.effectiveDownloads($0) },
                    isDownloading: { store.downloadingIDs.contains($0.id) },
                    onDownload: { await downloadAndInstall($0) },
                    onTogglePin: { item in Task { await adminTogglePin(item) } },
                    heroNamespace: cardExpandNS,
                    expandedSourceID: expandedSourceID,
                    onExpand: { item, sourceID in expandCard(item, sourceID: sourceID) }
                )
                .ignoresSafeArea(edges: .bottom)
            }

            if !store.errorMessage.isEmpty {
                Text(store.errorMessage).font(.caption).foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                    .padding(.horizontal)
            }
        }
    }

    /// 搜索框：放在滚动内容里，上滑自然滑走、回顶自然回来。
    /// 不再浮层+量滚动距离收起——真机上量不到数时搜索残影叠在封面上
    /// （2026-12-18 视频），进内容流就没有残影这回事。
    private var discoverSearchRow: some View {
        HStack {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("搜索标题或标签", text: $searchText)
                .submitLabel(.search)
                .onChange(of: searchText) { _, newValue in
                    // 拼音组词期间不立刻筛选重建网格，等停顿再查，
                    // 不然组词被打断、汉字打不出来。
                    searchDebounce?.cancel()
                    if newValue.isEmpty { query = ""; return }
                    searchDebounce = Task {
                        try? await Task.sleep(nanoseconds: 600_000_000)
                        if !Task.isCancelled { query = newValue }
                    }
                }
                .onSubmit { query = searchText }
            if !searchText.isEmpty {
                Button {
                    searchText = ""
                    query = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(PolishPressStyle())
                .accessibilityLabel("清掉搜索")
            }
        }
        .padding(8)
        .modifier(LiquidGlassSearch())
        .padding(.horizontal)
        // iPad 上搜索框不拉满屏：最多 560 宽，居中放。
        .frame(maxWidth: 560)
        .frame(maxWidth: .infinity)
        .frame(height: 48)
        .padding(.top, 6)
    }

    /// 分类栏：网格的吸顶头，上滑贴在药丸下边不动，封面从它下边穿过去。
    /// 分类照旧横滑，最右边固定一个导航栏胶囊（不跟着分类滑走），
    /// 点开在分类栏下边展开不大的一块面板；其他按钮位置都不动。
    private var discoverCategoryBar: some View {
        HStack(spacing: 8) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(categories, id: \.self) { category in
                        let selected = selectedCategory == category
                        Button {
                            withAnimation(.spring(response: 0.38, dampingFraction: 0.72)) {
                                selectedCategory = category
                            }
                            PolishHaptic.tap()
                        } label: {
                            Text(category)
                                .font(.subheadline.weight(selected ? .semibold : .regular))
                                .foregroundStyle(selected ? .white : .white.opacity(0.75))
                                .padding(.horizontal, 14)
                                .frame(height: 32)
                                .background {
                                    if selected {
                                        Capsule().fill(ThemeManager.shared.accentGradient)
                                            .shadow(color: ThemeManager.shared.accentColor.opacity(0.45), radius: 8, y: 3)
                                    } else {
                                        Capsule().fill(.white.opacity(0.14))
                                            .overlay(Capsule().stroke(.white.opacity(0.22), lineWidth: 1))
                                    }
                                }
                                .scaleEffect(selected ? 1.05 : 1.0)
                        }
                        .buttonStyle(PolishPressStyle())
                        .accessibilityAddTraits(selected ? .isSelected : [])
                    }
                }
                .padding(.leading, 16)
                .frame(height: 42)
            }
            .frame(maxWidth: .infinity)
            // 右边给导航按钮留位，按钮本体在下边 overlay 里，
            // 展开时压在面板上边，同一个按钮形变不换人。
            Color.clear.frame(width: 78, height: 42)
        }
        .padding(.trailing, 10)
        .frame(height: 42)
        .zIndex(5)
        .overlay(alignment: .topTrailing) {
            if showShortcutPanel {
                // 面板靠右展开，比单张封面大，不满宽；
                // 顶边上移把胶囊包进窗口，胶囊（已变圆形 ×）落在
                // 窗口右上角里边。面板自己挡点按，不漏到下边封面上。
                shortcutPanel
                    // 下移 1：面板顶边贴着分类栏顶，包住原胶囊的位置；
                    // 圆圈 × 的弧跟面板右上角边缘是同一个 R 角。
                    .offset(y: 1)
                    .transition(reduceMotion ? .opacity
                                : .modifier(active: PanelMorphModifier(progress: 0, width: shortcutPanelWidth, height: shortcutPanelHeight),
                                            identity: PanelMorphModifier(progress: 1, width: shortcutPanelWidth, height: shortcutPanelHeight)))
            }
        }
        // 同一个导航按钮：收起是药丸（白点加名字），展开时宽度
        // 收缩成圆点、名字淡出、× 淡入，落在面板右上角；
        // 缩回时圆展开回药丸。底色跟分类药丸（人物/简约）一模一样，
        // 只是多一圈星光光圈环绕。减动效时只淡入淡出不形变。
        .overlay(alignment: .topTrailing) {
            Button {
                withAnimation(reduceMotion ? .easeOut(duration: 0.18)
                                           : .spring(response: 0.38, dampingFraction: 0.86)) {
                    showShortcutPanel.toggle()
                }
                PolishHaptic.tap()
            } label: {
                ZStack {
                    HStack(spacing: 6) {
                        Circle().fill(.white).frame(width: 6, height: 6)
                        Text("导航栏")
                            .font(.subheadline)
                            .foregroundStyle(.white.opacity(0.75))
                            .lineLimit(1)
                            .fixedSize()
                    }
                    .opacity(showShortcutPanel ? 0 : 1)
                    // 字和 × 先后淡出淡入不重叠：展开字先走、× 后到，
                    // 缩回 × 先走、字后到，中间不会两个叠在一起。
                    .animation(.easeOut(duration: 0.15).delay(showShortcutPanel ? 0 : 0.18),
                               value: showShortcutPanel)
                    Image(systemName: "xmark")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.75))
                        .opacity(showShortcutPanel ? 1 : 0)
                        .animation(.easeOut(duration: 0.15).delay(showShortcutPanel ? 0.18 : 0),
                                   value: showShortcutPanel)
                }
                .frame(width: showShortcutPanel ? 40 : 78,
                       height: showShortcutPanel ? 40 : 32)
                .background {
                    Capsule().fill(.white.opacity(0.14))
                        .overlay(Capsule().stroke(.white.opacity(0.22), lineWidth: 1))
                }
                .overlay {
                    StarTrailOverlay(active: !reduceMotion && !catalogScrolling)
                        .allowsHitTesting(false)
                }
                // 形变时名字不许溢出按钮外边跟 × 叠在一起。
                .clipShape(Capsule())
                .contentShape(Capsule())
            }
            .buttonStyle(PolishPressStyle())
            .accessibilityLabel(showShortcutPanel ? "收起导航栏" : "打开导航栏")
            // 右边距全程不变（留 10，跟面板右边缘齐平），
            // 形变时右边缘钉死不动，圆点顺滑展开回药丸不跳位；
            // 顶边距随高度变，中心始终对齐分类栏中线。
            .padding(.trailing, 10)
            .padding(.top, showShortcutPanel ? 1 : 5)
        }
    }

    /// 快捷项目池：默认十项（含教学视频、管理员登入）正好两排，其余可在自定义里勾选添加。
    private enum ShortcutDestination: String, Identifiable, CaseIterable {
        case `import`, scan, export, installed, theme, music, tutorial, token, routes
        case adminLogin, account, software, submit, cache, pairing, addWallpaper
        var id: String { rawValue }
        var title: String {
            switch self {
            case .import: return "导入壁纸"
            case .scan: return "扫描已装"
            case .export: return "导出壁纸"
            case .installed: return "查看安装"
            case .theme: return "主题"
            case .music: return "音乐"
            case .tutorial: return "教学视频"
            case .token: return "令牌助手"
            case .routes: return "线路测速"
            case .adminLogin: return "管理登入"
            case .account: return "用户登入"
            case .software: return "软件下载"
            case .submit: return "上传壁纸"
            case .cache: return "扫描"
            case .pairing: return "配对记录"
            case .addWallpaper: return "添加壁纸"
            }
        }
        var icon: String {
            switch self {
            case .import: return "square.and.arrow.down"
            case .scan: return "magnifyingglass"
            case .export: return "square.and.arrow.up.on.square"
            case .installed: return "archivebox"
            case .theme: return "paintpalette"
            case .music: return "music.note"
            case .tutorial: return "play.rectangle"
            case .token: return "key"
            case .routes: return "antenna.radiowaves.left.and.right"
            case .adminLogin: return "lock.shield"
            case .account: return "person.circle"
            case .software: return "arrow.down.app"
            case .submit: return "square.and.arrow.up"
            case .cache: return "trash"
            case .pairing: return "link"
            case .addWallpaper: return "plus.rectangle.on.rectangle"
            }
        }
    }

    /// 主人是不是登着：读全 App 共用那份 store（登入页用的也是它），
    /// 登入状态一变界面立刻刷新；别读静态变量，静态变量变了界面不知道。
    private var isOwnerNow: Bool { accountStore.isOwner }

    private var selectedShortcuts: [ShortcutDestination] {
        shortcutIDsRaw.split(separator: ",").compactMap { ShortcutDestination(rawValue: String($0)) }
            .filter { $0 != .addWallpaper }
    }

    /// 面板里实际显示的项：勾选的十二项照常，
    /// 管理员登入后再多一项「添加壁纸」，普通用户看不到。
    private var visibleShortcuts: [ShortcutDestination] {
        isOwnerNow ? selectedShortcuts + [.addWallpaper] : selectedShortcuts
    }

    /// 面板宽度：比单张封面大一截，展开能盖住右边那张封面。
    /// 按两列封面的单张宽算（三列模式下封面太窄，照它算面板会挤），
    /// 下限保住名字横排，上限免得 iPad 上按两列算铺得太宽。
    private var shortcutPanelWidth: CGFloat {
        let twoColumnCoverWidth = (UIScreen.main.bounds.width - 44) / 2
        return min(max(twoColumnCoverWidth * 1.6, 240), 330)
    }

    /// 菜单行数：两列往下排，默认十二项六行，管理员多一项七行。
    private var shortcutRows: Int {
        max(1, (visibleShortcuts.count + 1) / 2)
    }

    /// 行高和行距随屏高收放：竖屏宽松，横屏屏矮就压紧，
    /// 十二项（管理员十三项）始终全部显示完，超过七行才在面板里滚动。
    private var shortcutRowHeight: CGFloat {
        let screenHeight = UIScreen.main.bounds.height
        if screenHeight < 500 { return 30 }
        return screenHeight < 700 ? 34 : 42
    }

    private var shortcutRowSpacing: CGFloat {
        let screenHeight = UIScreen.main.bounds.height
        if screenHeight < 500 { return 6 }
        if screenHeight < 700 { return 10 }
        return shortcutRows > 7 ? 14 : 20
    }

    /// 菜单区高度：面板加长到七行，管理员十三项全部显示完；
    /// 以后再加项超过七行就封顶七行高、里边滚动，不往下顶到 dock。
    private var shortcutGridHeight: CGFloat {
        let visibleRows = min(shortcutRows, 7)
        return CGFloat(visibleRows) * shortcutRowHeight
            + CGFloat(visibleRows - 1) * shortcutRowSpacing
    }

    /// 面板总高：顶行 40 + 间距 + 菜单区 + 编辑行 + 底边距，
    /// 展开收起时面板形状从胶囊大小长到这个尺寸、再缩回去。
    private var shortcutPanelHeight: CGFloat {
        visibleShortcuts.isEmpty ? 120 : (isOwnerNow ? 100 : 72) + shortcutGridHeight
    }

    /// 展开面板：靠右一块，比单张封面大，磨砂底别太透，
    /// 盖住下边封面、字看得清。默认十项竖列两列，底下自定义入口。
    private var shortcutPanel: some View {
        VStack(spacing: 10) {
            // 窗口顶行：左边名字，右边圆形 ×（胶囊缩成的样子）。
            // 圆圈贴齐面板角：直径 40 的弧跟面板 R 角 20 是同一条弯。
            // × 按钮在分类栏 overlay 里压在面板上边，点按不受面板挡。
            HStack(spacing: 8) {
                // 右上角圆点 × 是分类栏那个导航按钮形变过来的，
                // 面板这里只留空位，不再放第二个按钮。
                Spacer()
            }
            // 圆圈直径 40、半径 20，正好等于面板 R 角 20：
            // 圆心离上边和右边各 20，圆弧跟面板右上角边缘是同一个 R 角。
            // 顶行不留内边距，圆圈贴齐面板边。
            .frame(height: 40)
            if visibleShortcuts.isEmpty {
                Text(isOwnerNow ? "还没有快捷，点下面自定义添加。" : "还没有快捷。")
                    .font(.caption).foregroundStyle(.white.opacity(0.75))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 12)
            } else {
                // 展开项目两列：两列往下排，字少的在上边、字多的在下边，
                // 白字左对齐，不套药丸底；选中那项整颗白底深字。
                // 面板加长到全部显示完；滚动保留，
                // 以后再加项超过七行，里边自己滑。
                ScrollView(.vertical, showsIndicators: false) {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8, alignment: .leading), count: 2), spacing: shortcutRowSpacing) {
                    ForEach(visibleShortcuts.sorted { $0.title.count < $1.title.count }) { destination in
                        let active = lastShortcutRaw == destination.rawValue
                        Button {
                            openShortcut(destination)
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: destination.icon)
                                    .font(.system(size: 15, weight: .medium))
                                    .frame(width: 20)
                                Text(destination.title)
                                    .font(.subheadline.weight(.medium))
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.75)
                            }
                            // 白底只包裹图标和字，不撑满整格；
                            // 行高定死，横屏压紧时六行也全露。
                            .padding(.horizontal, 16)
                            .frame(height: shortcutRowHeight)
                        }
                        .buttonStyle(PillPressStyle(selected: active))
                        .accessibilityAddTraits(active ? .isSelected : [])
                    }
                }
                }
                .frame(height: shortcutGridHeight)
                .padding(.horizontal, 12)
                .opacity(showShortcutPanel ? 1 : 0)
                // 展开照旧延迟淡入；缩回跟面板收回、按钮变回药丸
                // 用同一条弹簧同步淡出，不先消失留空面板残影。
                .animation(showShortcutPanel
                           ? .easeOut(duration: 0.18).delay(0.12)
                           : (reduceMotion ? .easeOut(duration: 0.18)
                                           : .spring(response: 0.38, dampingFraction: 0.86)),
                           value: showShortcutPanel)
            }
            // 编辑添加只给主人看：没登入展开面板看不到这一行。
            if isOwnerNow {
                HStack {
                    Button {
                        // 缩回跟点 × 一样走形变动画，别直接消失。
                        withAnimation(reduceMotion ? .easeOut(duration: 0.18)
                                                   : .spring(response: 0.38, dampingFraction: 0.86)) {
                            showShortcutPanel = false
                        }
                        showShortcutEditor = true
                    } label: {
                        Label("编辑添加", systemImage: "plus.circle.fill")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.white.opacity(0.9))
                    }
                    .buttonStyle(PolishPressStyle())
                    Spacer()
                }
                .padding(.horizontal, 12)
            }
        }
        .padding(.bottom, 20)
        .frame(width: shortcutPanelWidth, height: shortcutPanelHeight, alignment: .top)
        // 苹果那种玻璃：不是清透款，是磨砂款——没那么透，
        // 底下封面只透出糊开的颜色，边缘带折射和高光，字清楚。
        // 面板自己挡点按，点空处不漏到下边分类和封面上。
        .modifier(FrostedGlassPanel())
        .contentShape(RoundedRectangle(cornerRadius: 20))
        // 面板右边缘离屏边留 10，跟导航按钮右边缘齐平，
        // 形变全程右边缘钉死，圆圈弧跟面板右上角 R 角同弯。
        .padding(.trailing, 10)
    }

    private func openShortcut(_ destination: ShortcutDestination) {
        lastShortcutRaw = destination.rawValue
        // 点项目缩回也要走形变：面板收回、圆点变回药丸同步，
        // 不能没动画直接跳成药丸、面板残影拖在后边。
        withAnimation(reduceMotion ? .easeOut(duration: 0.18)
                                   : .spring(response: 0.38, dampingFraction: 0.86)) {
            showShortcutPanel = false
        }
        PolishHaptic.tap()
        switch destination {
        case .import:
            state.selectedTab = 1
        case .music:
            showingPlaylist = true
        case .addWallpaper:
            // 添加壁纸：进管理员增加壁纸页，入口只在导航面板、管理员可见。
            showingAdd = true
        case .software:
            // 软件下载：跳下载页，地址读服务器配置，换地址不用更新 App。
            if let url = URL(string: MirrorConfig.downloadPage) {
                UIApplication.shared.open(url)
            }
        default:
            shortcutSheet = destination
        }
    }

    @ViewBuilder
    private func shortcutDestinationView(_ destination: ShortcutDestination) -> some View {
        switch destination {
        case .account:
            // 账号是群友登入界面（注册/登录下载壁纸），不是管理员页。
            NavigationStack {
                ZStack {
                    AppBackgroundView()
                    UserLoginView()
                }
                .navigationTitle("用户登入")
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("完成") { shortcutSheet = nil }
                    }
                }
            }
        case .submit:
            SubmitWallpaperView()
        case .tutorial:
            TutorialVideoView { shortcutSheet = nil }
        case .adminLogin:
            NavigationStack {
                ZStack {
                    AppBackgroundView()
                    if isOwnerNow {
                        VStack(spacing: 12) {
                            Image(systemName: "checkmark.shield.fill")
                                .font(.system(size: 44))
                                .foregroundStyle(.tint)
                            Text("已登入管理员")
                                .font(.title3.weight(.semibold))
                        }
                    } else {
                        AdminLoginView { shortcutSheet = nil }
                    }
                }
                .navigationTitle("管理登入")
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("完成") { shortcutSheet = nil }
                    }
                }
            }
        default:
            NavigationStack {
                Group {
                    switch destination {
                    case .scan:
                        // 扫描已装不用登入，直接进列表扫描。
                        ExportFlowView(initiallyUnlocked: true, pageTitle: "扫描已装")
                    case .export:
                        // 导出才过管理员验证；已登入过不重复登。
                        ExportFlowView()
                    case .installed:
                        StatusHistoryPage()
                    case .theme:
                        ThemeSettingsView()
                    case .token:
                        StatusTokenPage()
                    case .routes:
                        RouteStatusPage()
                    case .cache:
                        CacheCleanerView()
                    case .pairing:
                        StatusPairingPage()
                    default:
                        EmptyView()
                    }
                }
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("完成") { shortcutSheet = nil }
                    }
                }
            }
        }
    }

    /// 自定义添加快捷：勾选要显示的项目，存本机，下次打开还在。
    private var shortcutEditorView: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(ShortcutDestination.allCases.filter { $0 != .addWallpaper }) { destination in
                        Toggle(isOn: Binding(
                            get: { selectedShortcuts.contains(destination) },
                            set: { on in
                                var ids = selectedShortcuts
                                if on {
                                    if !ids.contains(destination) { ids.append(destination) }
                                } else {
                                    ids.removeAll { $0 == destination }
                                }
                                shortcutIDsRaw = ids.map(\.rawValue).joined(separator: ",")
                            }
                        )) {
                            Label(destination.title, systemImage: destination.icon)
                        }
                    }
                } footer: {
                    Text("勾上的会出现在分类栏右边导航栏的快捷面板里，顺序按勾选先后。")
                }
            }
            .navigationTitle("自定义快捷")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { showShortcutEditor = false }
                }
            }
        }
    }

    /// 管理员提示行：增加壁纸入口已挪进导航面板（管理员可见），
    /// 搜索框下不再放药丸按钮；这里只在有管理员操作结果时显示一行字，
    /// 没提示时不占地方，布局不留空档。
    @ViewBuilder
    private var discoverAdminRow: some View {
        if isOwnerNow && !adminMessage.isEmpty {
            HStack(spacing: 8) {
                if adminBusy { ProgressView() }
                Text(adminMessage)
                    .font(.caption)
                    .foregroundStyle(adminMessageIsError ? .red : .secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal)
            .padding(.vertical, 6)
        }
    }

    /// 点卡片原位展开详情（网格和堆叠共用）：记下是哪张卡的封面，
    /// 详情大封面从那张卡的位置放大过来。
    private func expandCard(_ item: CatalogItem, sourceID: String) {
        PolishHaptic.tap()
        withAnimation(reduceMotion ? .easeOut(duration: 0.2)
                                   : .spring(response: 0.42, dampingFraction: 0.90)) {
            expandedSourceID = sourceID
            expandedItemID = item.id
        }
    }

    /// 关闭详情：封面缩回原来那张卡。
    private func closeExpanded() {
        withAnimation(reduceMotion ? .easeOut(duration: 0.2)
                                   : .spring(response: 0.38, dampingFraction: 0.92)) {
            expandedItemID = nil
        }
    }

    /// 卡片网格（iPhone 页和 iPad 页共用）。
    /// ScrollView 的框从药丸底边开始（上下排布），卡片进不了药丸那一排。
    /// iPhone 页网格模式带筛选头：搜索+管理员提示在内容流里上滑滑走，
    /// 分类栏是吸顶头贴药丸下边，封面从分类下边穿过去。底边通到最底下。
    private func catalogGrid(for items: [CatalogItem], showFilterHeader: Bool = false) -> some View {
        let downloadedIDs = store.downloadedIDSet
        return ScrollView {
            VStack(spacing: 0) {
                if showFilterHeader {
                    discoverSearchRow
                    discoverAdminRow
                }
                LazyVGrid(columns: columns, spacing: 12,
                          pinnedViews: showFilterHeader ? [.sectionHeaders] : []) {
                    Section {
                ForEach(items) { item in
                    // 点卡片原位展开详情（所有人都能看详情下载；
                    // 管理员在详情里多编辑/分享/删除）。卡内爱心/播放/下载
                    // 是独立按钮，点它们不展开。
                    let heroID = "grid-\(segment)-\(item.id)"
                    Button {
                        expandCard(item, sourceID: heroID)
                    } label: {
                        CatalogCard(
                            item: item,
                            downloadCount: store.effectiveDownloads(item),
                            downloaded: downloadedIDs.contains(item.id),
                            downloading: store.downloadingIDs.contains(item.id),
                            favorites: favorites,
                            isAdmin: isOwnerNow,
                            adminBusy: adminBusy,
                            onDownload: { await downloadAndInstall(item) },
                            onTogglePin: { Task { await adminTogglePin(item) } },
                            compact: state.gridThreeColumns,
                            heroNamespace: cardExpandNS,
                            heroID: heroID,
                            heroHidden: expandedItemID == item.id && expandedSourceID == heroID
                        )
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("展开 \(item.title) 详情")
                }
                    } header: {
                        if showFilterHeader {
                            VStack(spacing: 0) {
                                discoverCategoryBar
                                // 分类栏和首行封面之间留一截空：
                                // 封面顶角的圆角露得出来，不贴着分类栏被压成直边。
                                Color.clear.frame(height: 12)
                            }
                            // 分类栏不垫任何底色（哥哥重点强调：底下不许深灰带子）：
                            // 与玻璃顶栏同款透明，卡片从分类药丸间隙透出来，
                            // 圆角自然露着，不被灰带直角硬切。顶栏仍上下排布不改浮层。
                        }
                    }
                }
                // 顺序变化不带动画：下载总数一刷新就按次数重排，
                // 带同位匹配的卡片若跟着动画飞位置，滚动时就是重影重复。
                .animation(nil, value: items.count)
            }
        }
        // 拖着网格滑的时候顺手收键盘：搜索栏都滑走了，键盘别还占着屏。
        .scrollDismissesKeyboard(.interactively)
        .simultaneousGesture(
            DragGesture(minimumDistance: 12)
                .onChanged { _ in
                    if !catalogScrolling { catalogScrolling = true }
                    scrollIdleTask?.cancel()
                }
                .onEnded { _ in
                    scrollIdleTask?.cancel()
                    scrollIdleTask = Task {
                        try? await Task.sleep(nanoseconds: 800_000_000)
                        if !Task.isCancelled { catalogScrolling = false }
                    }
                }
        )
        .refreshable { await store.fetch(force: true) }
        // 底下留出 dock 的高度：最后一行能滑到 dock 上边，
        // 下载按钮不被 dock 盖住、字不透进 dock 里。
        .contentMargins(.bottom, 96, for: .scrollContent)
        .ignoresSafeArea(edges: .bottom)
    }

    /// 下载完直接交安装页：设当前包 + 切到“安装”页，用户在那点安装。
    /// 标 @MainActor：里面要调 AppState（MainActor）的设包和切页。
    @MainActor
    private func downloadAndInstall(_ item: CatalogItem) async {
        // 下载要登入：注册用户或管理登入都算，不分会员等级；
        // 管理登了不用再登用户。包的下载请求带账号钥匙（见 CatalogAuth）。
        if !CatalogAuth.isLoggedIn {
            showRegisterPrompt = true
            return
        }
        if store.isDownloaded(item),
           let data = try? Data(contentsOf: store.localURL(for: item)) {
            state.setPackage(data, displayName: item.title)
            addToLibrary(displayName: item.title)
            state.selectedTab = 1
            return
        }
        if let data = await store.download(item) {
            state.setPackage(DeviceIssuance.markDownloaded(data), displayName: item.title)
            addToLibrary(displayName: item.title)
            state.selectedTab = 1
        }
    }

    /// 目录下载完顺手放进导入库：导入页只认库里的包，光 setPackage 不进库，
    /// 之前从目录下的包在导入页就看不到。封面直接从包里抠，不另外走网络。
    /// 同一个名字已经在库里就不重复加（目录里一个标题只对应一张包）。
    private func addToLibrary(displayName: String) {
        guard let stored = state.packageData else { return }
        if let existing = state.importedPackages.first(where: { $0.displayName == displayName }) {
            // 已在库就不重复加；但旧记录没封面（原生包以前抠不出图）就补一张，
            // 导入列表里不再是空白占位。
            if existing.thumbFileName == nil,
               let thumb = ImportThumbnailMaker.make(from: stored) {
                state.updateImportedThumbnail(id: existing.id, thumbnail: thumb)
            }
            return
        }
        let thumb = ImportThumbnailMaker.make(from: stored)
        state.addImportedPackage(data: stored, displayName: displayName, thumbnail: thumb)
    }

    // MARK: - 管理员改目录（推到公开目录仓库）

    /// 改置顶：把这张的 pinned 翻一下，整表推到仓库；没钥匙先提示去管理员页保存。
    @MainActor
    private func adminTogglePin(_ item: CatalogItem) async {
        guard let token = accountStore.loadToken() else {
            adminMessage = "先在管理员页保存 GitHub 钥匙。"
            adminMessageIsError = true
            return
        }
        adminBusy = true
        defer { adminBusy = false }
        // 先查最新那条：详情页改名后，旧 item 里的标题还是改之前的，照旧推会把新名字盖回去。
        let live = store.items.first { $0.id == item.id } ?? item
        let toggled = CatalogItem(
            id: live.id, title: live.title, tags: live.tags,
            thumbnailURL: live.thumbnailURL, previewURL: live.previewURL,
            packageURL: live.packageURL, pinned: !live.pinned, downloads: live.downloads, device: live.device, uuid: live.uuid, createdAt: live.createdAt, package2URL: live.package2URL, enc2: live.enc2, keyVersion: live.keyVersion)
        let newItems = store.items.map { $0.id == item.id ? toggled : $0 }
        do {
            try await store.pushCatalog(newItems, token: token)
            adminMessage = toggled.pinned ? "已置顶。" : "已取消置顶。"
            adminMessageIsError = false
        } catch {
            adminMessage = "没推上去：\(error.localizedDescription)"
            adminMessageIsError = true
        }
    }

    /// 删目录条目：只从目录表里去掉这条，仓库里的文件还留着（以后想恢复再加回来）。
    @MainActor
    private func adminDelete(_ item: CatalogItem) async {
        itemToDelete = nil
        guard let token = accountStore.loadToken() else {
            adminMessage = "先在管理员页保存 GitHub 钥匙。"
            adminMessageIsError = true
            return
        }
        adminBusy = true
        defer { adminBusy = false }
        let newItems = store.items.filter { $0.id != item.id }
        do {
            try await store.pushCatalog(newItems, token: token)
            adminMessage = "已从目录删除（文件还留在仓库里）。"
            adminMessageIsError = false
        } catch {
            adminMessage = "没推上去：\(error.localizedDescription)"
            adminMessageIsError = true
        }
    }

    // MARK: - iPad 页

    /// iPad 页：目录里 device 是 ipad 的壁纸，用跟 iPhone 页一样的卡片网格显示；
    /// 管理员在“增加壁纸”里选 iPad 传上来的就出现在这里。
    private var myView: some View {
        VStack(alignment: .leading, spacing: 12) {
            if store.needsLogin && store.items.isEmpty {
                loginPromptView
            } else if store.loading && store.items.isEmpty {
                catalogSkeleton
                Spacer()
            } else if ipadItems.isEmpty {
                if store.items.contains(where: { $0.device == "ipad" }) {
                    // 有 iPad 壁纸但被 iPhone 页的搜索/分类筛没了，别误导去传新的。
                    PolishEmptyState(systemName: "magnifyingglass",
                                     title: "被筛选挡住了",
                                     subtitle: "iPhone 页的搜索或分类还生效着，清掉就能看见 iPad 壁纸。")
                    Button("清掉筛选") {
                        withAnimation(.spring(response: 0.4, dampingFraction: 0.8)) {
                            query = ""
                            selectedCategory = "全部"
                        }
                    }
                    .buttonStyle(GlassButtonStyle())
                } else {
                    PolishEmptyState(systemName: "ipad",
                                     title: "这里还没有 iPad 壁纸",
                                     subtitle: "去“增加壁纸”里选 iPad 传一张吧。")
                }
                Spacer()
            } else if state.listMode {
                // 列表模式：多列堆叠轮播（iPhone 两列、iPad 横屏六列竖屏三列）。
                // V2.9.7：堆叠通到底边——卡片一直延到屏幕底边，底栏上面不留黑空。
                CatalogStackView(
                    items: ipadItems,
                    favorites: favorites,
                    isAdmin: isOwnerNow,
                    adminBusy: adminBusy,
                    isDownloaded: { [downloadedIDs = store.downloadedIDSet] item in downloadedIDs.contains(item.id) },
                    downloadCount: { store.effectiveDownloads($0) },
                    isDownloading: { store.downloadingIDs.contains($0.id) },
                    onDownload: { await downloadAndInstall($0) },
                    onTogglePin: { item in Task { await adminTogglePin(item) } },
                    heroNamespace: cardExpandNS,
                    expandedSourceID: expandedSourceID,
                    onExpand: { item, sourceID in expandCard(item, sourceID: sourceID) }
                )
                .ignoresSafeArea(edges: .bottom)
            } else {
                catalogGrid(for: ipadItems)
            }
        }
        .padding(.horizontal)
        // iPad 上 iPad 页满宽显示，不再缩在中间窄窄一条；iPhone 不动。
        .frame(maxWidth: UIDevice.current.userInterfaceIdiom == .pad ? .infinity : nil, alignment: .leading)
        .overlay(alignment: .bottom) {
            Text("构建 \(AppBuild.tag)")
                .font(.caption2).foregroundStyle(.secondary)
                .padding(.bottom, 4)
        }
    }
}

/// 教学视频页：地址读服务器配置（version.json 的 tutorial 节），
/// mp4 直链就在 App 里直接播，抖音等页面链接跳过去看；
/// 还没配置地址时引导进群看最新教程，不给死按钮。
/// 以后换教学视频只改配置，群友不用更新 App。
private struct TutorialVideoView: View {
    var onClose: () -> Void
    @Environment(\.openURL) private var openURL
    @State private var player: AVPlayer?
    @State private var audibleHeld = false

    private var config: TutorialVideoConfig? { MirrorConfig.tutorial }
    private var isDirectVideo: Bool {
        guard let url = config?.url.lowercased() else { return false }
        return url.hasSuffix(".mp4") || url.hasSuffix(".mov") || url.hasSuffix(".m4v")
    }

    var body: some View {
        NavigationStack {
            ZStack {
                AppBackgroundView()
                VStack(spacing: 18) {
                    if isDirectVideo, let player {
                        VideoPlayer(player: player)
                            .frame(maxWidth: .infinity)
                            .aspectRatio(9 / 16, contentMode: .fit)
                            .clipShape(RoundedRectangle(cornerRadius: 16))
                            .onAppear {
                                if !audibleHeld {
                                    audibleHeld = true
                                    AudioSessionCoordinator.beginAudibleVideo()
                                }
                                player.play()
                            }
                            .onDisappear {
                                player.pause()
                                if audibleHeld {
                                    audibleHeld = false
                                    AudioSessionCoordinator.endAudibleVideo()
                                }
                            }
                    } else if let config, let url = URL(string: config.url) {
                        Image(systemName: "play.rectangle.fill")
                            .font(.system(size: 56))
                            .foregroundStyle(.white.opacity(0.9))
                        Text(config.title ?? "教学视频")
                            .font(.headline).foregroundStyle(.white)
                        Button {
                            openURL(url)
                        } label: {
                            Label("打开教学视频", systemImage: "play.fill")
                                .font(.headline).foregroundStyle(.white)
                                .padding(.horizontal, 26).padding(.vertical, 13)
                                .background(ThemeManager.shared.accentGradient, in: Capsule())
                        }
                        .buttonStyle(PolishPressStyle())
                    } else {
                        Image(systemName: "play.rectangle.fill")
                            .font(.system(size: 56))
                            .foregroundStyle(.white.opacity(0.9))
                        Text("教学视频在群里看最新版")
                            .font(.headline).foregroundStyle(.white)
                        Text("装壁纸、配对、深景的动手过程，群里都有视频，点下面进群看。")
                            .font(.subheadline).foregroundStyle(.white.opacity(0.75))
                            .multilineTextAlignment(.center)
                        QQGroupBar()
                    }
                    Spacer()
                }
                .padding()
            }
            .navigationTitle("教学视频")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { onClose() }
                }
            }
            .onAppear {
                // 看教学先停音乐，看完关页再接着播（本来暂停的不擅自开播）。
                CatalogMusicPlayer.shared.pauseForTutorial()
                guard isDirectVideo, let config, let url = URL(string: config.url) else { return }
                if player == nil { player = AVPlayer(url: url) }
            }
            // 关掉页面把播放器彻底放掉，免得锁屏留一个“未在播放”的播放器。
            .onDisappear {
                player?.pause()
                player?.replaceCurrentItem(with: nil)
                player = nil
                if audibleHeld {
                    audibleHeld = false
                    AudioSessionCoordinator.endAudibleVideo()
                }
                CatalogMusicPlayer.shared.resumeAfterTutorial()
            }
        }
    }
}

// MARK: - 卡片

/// 收藏仓库：红心只存本机（UserDefaults），键名沿用以前的 favorite-<id>，以前点的红心都还在。
/// 点一下红心就发一次变化，目录页收到就把收藏的排前面（只影响本机显示，目录表不动）。
@MainActor
final class FavoritesStore: ObservableObject {
    @Published private(set) var version = 0

    func isFavorite(_ id: String) -> Bool {
        UserDefaults.standard.bool(forKey: "favorite-\(id)")
    }

    func toggle(_ id: String) {
        let key = "favorite-\(id)"
        UserDefaults.standard.set(!UserDefaults.standard.bool(forKey: key), forKey: key)
        version += 1
    }
}

/// 一张壁纸卡片，对齐原版“交互壁纸”页样式：
/// 全幅图进圆角手机框（9:19.5，缩略图本身就是全幅图，不再是黑底抠图或带时钟的锁屏截图），
/// 标题、标签、下载条都压在图内底部，收藏心在左上、播放键在右上。
/// 卡片高度只由图片比例定，两列卡片上下对齐，不再一高一低。
/// 爱心粒子：8 个小点从心口往外飞散淡出，播完自己消失（外面计时关掉）。
struct HeartBurstView: View {
    @State private var flown = false
    var body: some View {
        ZStack {
            ForEach(0..<8, id: \.self) { i in
                let angle = Double(i) / 8 * 2 * Double.pi
                Circle()
                    .fill(i % 2 == 0 ? Color.red : Color.pink)
                    .frame(width: 5, height: 5)
                    .offset(x: flown ? cos(angle) * 26 : 0,
                            y: flown ? sin(angle) * 26 : 0)
                    .opacity(flown ? 0 : 1)
                    .scaleEffect(flown ? 0.4 : 1)
            }
        }
        .onAppear {
            withAnimation(.easeOut(duration: 0.55)) { flown = true }
        }
        .accessibilityHidden(true)
    }
}

private struct CatalogCard: View {
    let item: CatalogItem
    /// 显示用的下载次数（目录表 + 后台汇总 + 本机计数），左上药丸显示。
    var downloadCount: Int = 0
    let downloaded: Bool
    let downloading: Bool
    /// 收藏仓库只透传不观察：卡片本身不用收藏状态，观察了收藏一变全屏卡重算。
    let favorites: FavoritesStore
    let isAdmin: Bool
    let adminBusy: Bool
    let onDownload: () async -> Void
    let onTogglePin: () -> Void
    /// 三列小卡档：圆钮、字号、下载条跟着缩小，不然按钮比卡还大互相叠。
    var compact: Bool = false
    /// 原位展开：封面跟详情大封面同位匹配；展开时原卡封面藏起来，
    /// 只留详情那张在放大，关闭缩回时再露出来。
    var heroNamespace: Namespace.ID? = nil
    var heroID: String = ""
    var heroHidden: Bool = false
    /// 卡片里点播状态：默认只显示静态封面，点了播放键才播视频。
    @State private var playingVideo = false

    /// 封面视频：封面地址本身是视频就用它；否则预览是视频的也直接拿预览当封面播。
    private var coverVideoURL: URL? {
        if Self.isVideoPath(item.thumbnailURL) {
            return MirrorRoutes.mirrorURLs(for: item.thumbnailURL).first
        }
        if !item.previewURL.isEmpty, Self.isVideoPath(item.previewURL) {
            return MirrorRoutes.mirrorURLs(for: item.previewURL).first
        }
        return nil
    }


    /// 卡片封面层：展开详情时跟详情大封面同位匹配，从原位放大；
    /// 展开期间原卡封面藏起来，关闭缩回落点时再露出来接住。
    @ViewBuilder
    private var heroCover: some View {
        let cover = ZStack {
            if playingVideo, let url = coverVideoURL {
                ZStack {
                    if !Self.isVideoPath(item.thumbnailURL), !item.thumbnailURL.isEmpty {
                        CachedCoverImage(urlString: item.thumbnailURL)
                    }
                    InlineVideoCover(url: url, autoPlay: true) { playingVideo = false }
                }
            } else if !Self.isVideoPath(item.thumbnailURL), !item.thumbnailURL.isEmpty {
                CachedCoverImage(urlString: item.thumbnailURL)
            } else if let url = coverVideoURL {
                InlineVideoCover(url: url, autoPlay: false)
            } else {
                placeholder
            }
        }
        if let heroNamespace, !heroHidden {
            cover.matchedGeometryEffect(id: heroID, in: heroNamespace)
        } else {
            cover.opacity(heroHidden ? 0 : 1)
        }
    }

    var body: some View {
        // 封面框比例：iPhone 壁纸 9:19.5，iPad 页壁纸按 iPad 比例 3:4，
        // 同页卡片高度一致、列列对齐，圆角统一。
        Color.clear
            .aspectRatio(item.device == "ipad" ? 3 / 4 : 9 / 19.5, contentMode: .fit)
            .overlay {
                heroCover
            }
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(alignment: .bottom) {
            // 底部渐变罩，让压在图上的白字在亮图上也看得清。
            LinearGradient(
                colors: [.clear, .black.opacity(0.65)],
                startPoint: .top, endPoint: .bottom
            )
            .frame(height: 150)
        }
        .overlay(alignment: .top) {
            HStack {
                // 左上药丸：7 天内只显红色「新」（有次数也不显次数），
                // 高度跟播放钮一致；7 天后/旧条目有次数显「↓ 次数」，0 次空白。
                DownloadCountCapsule(count: downloadCount, isNew: item.isNewArrival, compact: compact)
                    .padding(.top, item.isNewArrival ? 6 : 0)
                Spacer()
                // 管理员图钉：同排圆钮，也换高透玻璃，保持一排样式一致。
                if isAdmin {
                    Button(action: onTogglePin) {
                        Image(systemName: item.pinned ? "pin.fill" : "pin")
                            .font(.system(size: compact ? 10 : 14))
                            .foregroundStyle(.white)
                    }
                    .buttonStyle(StaticCardRoundButtonStyle(size: compact ? 26 : 36))
                    .disabled(adminBusy)
                }
                // 播放键在右上角：有视频才显示，点一下在卡片里播一遍，
                // 再点停住回到封面；播完自己停、回到封面，播放图标再现。
                if coverVideoURL != nil {
                    Button {
                        withAnimation(.easeOut(duration: 0.2)) { playingVideo.toggle() }
                        PolishHaptic.tap()
                    } label: {
                        Image(systemName: playingVideo ? "pause.fill" : "play.fill")
                            .font(.system(size: compact ? 10 : 14))
                            .foregroundStyle(.white)
                    }
                    .buttonStyle(StaticCardRoundButtonStyle(size: compact ? 26 : 36))
                    .accessibilityLabel(playingVideo ? "停住预览" : "播放预览")
                }
            }
            .padding(compact ? 5 : 8)
        }
        .overlay(alignment: .bottomLeading) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(item.title)
                        .font(compact ? .caption : .subheadline).bold()
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    if item.pinned {
                        Text("置顶")
                            .font(.caption2).bold()
                            .foregroundStyle(.white)
                            .padding(.horizontal, 6).padding(.vertical, 2)
                            .modifier(StaticFrostedGlass(shape: Capsule()))
                    }
                }
                Text(item.tags.map { "#\($0)" }.joined(separator: " "))
                    .font(compact ? .caption2 : .caption).foregroundStyle(.white.opacity(0.85))
                    .lineLimit(1)
                // 下载药丸：老位置（图内底部居中）不变，宽度只刚包住字，不再整条拉满。
                HStack {
                    Spacer()
                    Button {
                        Task { await onDownload() }
                    } label: {
                        Group {
                            if downloading {
                                Text("下载中")
                                    .foregroundStyle(.white)
                                    .font((compact ? Font.caption : Font.subheadline).weight(.semibold))
                            } else {
                                // 下载按钮只要字不要图标（哥哥 2026-12-18 定）。
                                Text(downloaded ? "已下载" : "下载")
                                    .foregroundStyle(.white)
                                    .font((compact ? Font.caption : Font.subheadline).weight(.semibold))
                            }
                        }
                        .frame(width: compact ? 72 : 96, height: compact ? 30 : 40)
                        .modifier(StaticDownloadPill())
                    }
                    .buttonStyle(.plain)
                    .disabled(downloading)
                    .accessibilityLabel(downloading ? "正在下载" : (downloaded ? "已下载，点开安装" : "下载这张壁纸"))
                    Spacer()
                }
            }
            .padding(compact ? 6 : 10)
            .fontDesign(.rounded)
        }
        // 整卡四周统一圆角：封面、底部渐变罩、标题下载区一起裁，
        // 不然渐变罩底下两角是方的，卡片看着不圆。
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .clearGlassEdge(cornerRadius: 20)
        .onChange(of: heroHidden) { _, hidden in
            if hidden { playingVideo = false }
        }
    }

    private var placeholder: some View {
        RoundedRectangle(cornerRadius: 16)
            .fill(.quaternary)
            .overlay { Image(systemName: "photo").foregroundStyle(.secondary) }
    }

    /// 封面地址指到视频文件（.mp4/.mov）时，卡片直接播视频当封面。
    static func isVideoPath(_ path: String) -> Bool {
        ["mp4", "mov", "m4v"].contains((path as NSString).pathExtension.lowercased())
    }
}

/// 卡片内嵌视频封面：静音、无控件。手动点了播放才播（autoPlay=true），
/// 只播一遍不循环，播完回调 onFinished，外面回到封面样子；
/// autoPlay=false 时停在首帧当静态封面，不自己播。
/// （internal：堆叠卡片也要用。）
struct InlineVideoCover: UIViewRepresentable {
    let url: URL
    var autoPlay: Bool = true
    var onFinished: (() -> Void)? = nil

    func makeUIView(context: Context) -> UIView {
        let view = PlayerContainerView()
        let player = AVPlayer()
        player.isMuted = true
        player.actionAtItemEnd = .pause
        let item = AVPlayerItem(asset: catalogVideoAsset(url))
        player.replaceCurrentItem(with: item)
        context.coordinator.player = player
        context.coordinator.currentURL = url
        context.coordinator.autoPlay = autoPlay
        context.coordinator.onFinished = onFinished
        context.coordinator.fallbackURL = CatalogStore.rawGitHubURL(from: url.absoluteString)
        context.coordinator.observeItem(item, player: player)
        context.coordinator.observeBackground(player)
        if autoPlay {
            context.coordinator.playSilently(player)
        } else {
            player.pause()
            player.seek(to: .zero)
        }
        let layer = AVPlayerLayer(player: player)
        layer.videoGravity = .resizeAspectFill
        layer.frame = CGRect(x: 0, y: 0, width: 1, height: 1)
        view.layer.addSublayer(layer)
        view.playerLayer = layer
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        context.coordinator.onFinished = onFinished
        guard let player = context.coordinator.player else { return }
        if context.coordinator.currentURL != url {
            context.coordinator.currentURL = url
            context.coordinator.resetForNewItem()
            context.coordinator.fallbackURL = CatalogStore.rawGitHubURL(from: url.absoluteString)
            let item = AVPlayerItem(asset: catalogVideoAsset(url))
            player.replaceCurrentItem(with: item)
            context.coordinator.observeItem(item, player: player)
            context.coordinator.autoPlay = autoPlay
            if autoPlay {
                context.coordinator.playSilently(player)
            } else {
                context.coordinator.stopSilently(player)
            }
            return
        }
        guard context.coordinator.autoPlay != autoPlay else { return }
        context.coordinator.autoPlay = autoPlay
        if autoPlay {
            player.seek(to: .zero)
            context.coordinator.playSilently(player)
        } else {
            context.coordinator.stopSilently(player)
        }
    }

    static func dismantleUIView(_ uiView: UIView, coordinator: Coordinator) {
        coordinator.teardown()
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    final class Coordinator {
        var player: AVPlayer?
        var currentURL: URL?
        var autoPlay = false
        private var silentHeld = false
        private var playGeneration = 0

        /// 真正 play 前先关音轨并占无声会话：只静音不关轨，
        /// 系统仍当有音频在播，会把暂停的歌顶上灵动岛。
        func playSilently(_ player: AVPlayer) {
            guard let item = player.currentItem else { return }
            playGeneration += 1
            let generation = playGeneration
            Task { @MainActor [weak self] in
                await AudioSessionCoordinator.prepareSilentItem(item)
                guard let self, self.playGeneration == generation,
                      self.autoPlay, self.player === player else { return }
                if !self.silentHeld {
                    self.silentHeld = true
                    AudioSessionCoordinator.beginSilentVideo()
                }
                player.play()
            }
        }

        func stopSilently(_ player: AVPlayer) {
            playGeneration += 1
            player.pause()
            player.seek(to: .zero)
            releaseSilent()
        }

        func releaseSilent() {
            if silentHeld {
                silentHeld = false
                MainActor.assumeIsolated { AudioSessionCoordinator.endSilentVideo() }
            }
        }

        func resetForNewItem() {
            playGeneration += 1
            triedFallback = false
            statusObservation?.invalidate()
            statusObservation = nil
            for o in observers { NotificationCenter.default.removeObserver(o) }
            observers.removeAll()
            backgroundObserved = false
            if let player { observeBackground(player) }
        }

        func teardown() {
            playGeneration += 1
            releaseSilent()
            player?.pause()
            player?.replaceCurrentItem(with: nil)
            player = nil
            statusObservation?.invalidate()
            for o in observers { NotificationCenter.default.removeObserver(o) }
            observers.removeAll()
        }
        var onFinished: (() -> Void)?
        var fallbackURL: URL?
        private var triedFallback = false
        private var statusObservation: NSKeyValueObservation?
        private var observers: [NSObjectProtocol] = []
        private var backgroundObserved = false

        /// 主链播不起来（status 变 failed）就换备用链，只换一次；
        /// 播到结尾就停住、回到开头，并回调外面回到封面样子（不循环）。
        /// 回调可能不在主线程，换播放器那步回到主线程做。
        func observeItem(_ item: AVPlayerItem, player: AVPlayer) {
            statusObservation = item.observe(\.status, options: [.new]) { [weak self] item, _ in
                guard item.status == .failed else { return }
                DispatchQueue.main.async { [weak self] in
                    guard let self, !self.triedFallback,
                          let fallback = self.fallbackURL else { return }
                    self.triedFallback = true
                    let fallbackItem = AVPlayerItem(asset: catalogVideoAsset(fallback))
                    player.replaceCurrentItem(with: fallbackItem)
                    self.observeItem(fallbackItem, player: player)
                    if self.autoPlay {
                        self.playSilently(player)
                    } else {
                        player.pause()
                        player.seek(to: .zero)
                    }
                }
            }
            observers.append(NotificationCenter.default.addObserver(
                forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main
            ) { [weak self] _ in
                guard let self else { return }
                self.player?.pause()
                self.player?.seek(to: .zero)
                self.autoPlay = false
                self.releaseSilent()
                self.onFinished?()
            })
        }

        /// 后台停播、回前台只续播手动点开的那遍（只管自己的播放器）。
        func observeBackground(_ player: AVPlayer) {
            guard !backgroundObserved else { return }
            backgroundObserved = true
            observers.append(NotificationCenter.default.addObserver(
                forName: UIApplication.willResignActiveNotification, object: nil, queue: .main
            ) { [weak self] _ in
                player.pause()
                self?.releaseSilent()
            })
            observers.append(NotificationCenter.default.addObserver(
                forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main
            ) { [weak self] _ in
                if self?.autoPlay == true { self?.playSilently(player) }
            })
        }

        deinit {
            for o in observers { NotificationCenter.default.removeObserver(o) }
        }
    }

    /// 容器视图：铺满父视图时同步把播放层也铺满。
    final class PlayerContainerView: UIView {
        var playerLayer: AVPlayerLayer?

        override func layoutSubviews() {
            super.layoutSubviews()
            playerLayer?.frame = bounds
        }
    }
}

/// 圆钮底：跟底部 dock 栏一样的液态玻璃（iOS 26+ 系统液态玻璃，低版本半透明底）。
/// 标题栏圆钮和卡片圆钮共用：玻璃底透出壁纸，不再是全黑实心。
private struct LiquidGlassCircle: ViewModifier {
    func body(content: Content) -> some View {
        // 标题栏圆钮不用系统玻璃：glassEffect 会抢点按，左上角切换钮
        // 修了多次仍失效。改静止半透圆底，点按必达。
        content.background(Circle().fill(.white.opacity(0.14)))
            .overlay(Circle().stroke(.white.opacity(0.25), lineWidth: 1))
    }
}

/// 分段条外框：真液态玻璃，清透折射，边缘亮弧游移（全屏就这一条）。
/// 选中那段的小药丸：一颗清透透镜，里边不填白，靠折射和边缘光认选中。
private struct SegmentSelectedBackground: View {
    var body: some View {
        LiquidGlassFill(shape: Capsule())
    }
}

/// 菜单行选中白底上的深色字。
private enum PillPalette {
    static let pressedText = Color(red: 0.10, green: 0.09, blue: 0.13)
}

/// 原版菜单行按压：白色填充从底下升满整行，字跟着变深，
/// 松开退回去；选中行本来就是白底深字。只动填充和字色，不抢滚动。
private struct PillPressStyle: ButtonStyle {
    var selected: Bool = false
    func makeBody(configuration: Configuration) -> some View {
        let filled = selected || configuration.isPressed
        return ZStack {
            configuration.label
                .foregroundStyle(.white)
            configuration.label
                .foregroundStyle(PillPalette.pressedText)
                .mask(alignment: .bottom) {
                    Rectangle()
                        .frame(height: filled ? 42 : 0)
                }
        }
        .background {
            Capsule().fill(Color(white: 0.96))
                .scaleEffect(x: 1, y: filled ? 1 : 0, anchor: .bottom)
        }
        .clipShape(Capsule())
        .contentShape(Capsule())
        .animation(.spring(response: 0.32, dampingFraction: 0.78), value: configuration.isPressed)
    }
}

/// 面板展开收起的形状变形：从药丸大小（78×32）锚在右上角
/// 长成整块面板，收起时缩回药丸；只裁形状，内容不被压扁。
/// 起点跟导航药丸严丝合缝（同宽同高、同右边缘、中心对齐），
/// 缩回落点正好是药丸，不留一圈空玻璃残影再消失。
private struct PanelMorphModifier: ViewModifier, Animatable {
    var progress: CGFloat
    var width: CGFloat
    var height: CGFloat
    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }
    func body(content: Content) -> some View {
        // 弹簧过冲时进度会略超 0…1，钳住免得缩过头或长过头。
        let p = min(max(progress, 0), 1)
        // 末段同步淡出：面板玻璃的阴影跟着一起消失，
        // 缩回完成只剩药丸本身和光圈，不残留面板阴影。
        return content.opacity(min(1, p * 6)).mask(alignment: .topTrailing) {
            RoundedRectangle(cornerRadius: 16 + 4 * p)
                .frame(width: 78 + (width - 78) * p,
                       height: 32 + (height - 32) * p)
                // 面板顶边比药丸顶边高 4，起点下移 4 跟药丸重合，
                // 展开时慢慢回到面板顶边，缩回反过来。
                .offset(y: (1 - p) * 4)
        }
    }
}

/// 星光绕边：一颗亮星贴着胶囊边线走，拖着渐淡的光尾，
/// 对面还有一颗错开半圈，照网页里按钮边框星光的样子。
/// 面板展开或开了减动效就停，不白耗电。
private struct StarTrailOverlay: View {
    var active: Bool
    var body: some View {
        // 星光自画动画只给 26+；26 以下走 18 原生主题，整层不画。
        if #available(iOS 26.0, *) {
            starTrail
        } else {
            Color.clear
        }
    }

    private var starTrail: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: !active)) { timeline in
            Canvas { context, size in
                let t = timeline.date.timeIntervalSinceReferenceDate
                let perimeter = 2 * (size.width - size.height) + .pi * size.height
                for head in [0.0, 0.5] {
                    let headDistance = (t / 3.2 + head).truncatingRemainder(dividingBy: 1) * perimeter
                    for step in stride(from: 26, through: 0, by: -1) {
                        let fade = 1 - Double(step) / 27
                        let point = perimeterPoint(distance: headDistance - Double(step) * 2.0,
                                                   size: size, perimeter: perimeter)
                        let radius = 0.7 + 1.7 * fade
                        let rect = CGRect(x: point.x - radius, y: point.y - radius,
                                          width: radius * 2, height: radius * 2)
                        context.fill(Path(ellipseIn: rect),
                                     with: .color(.white.opacity(0.10 * fade)))
                        let core = radius * 0.45
                        context.fill(Path(ellipseIn: CGRect(x: point.x - core, y: point.y - core,
                                                            width: core * 2, height: core * 2)),
                                     with: .color(.white.opacity(0.95 * fade)))
                    }
                }
            }
        }
    }

    /// 胶囊边线上按弧长取点：上边直行、右半圆、下边直行、左半圆。
    private func perimeterPoint(distance: Double, size: CGSize, perimeter: Double) -> CGPoint {
        var d = distance.truncatingRemainder(dividingBy: perimeter)
        if d < 0 { d += perimeter }
        let r = size.height / 2
        let straight = size.width - size.height
        let arc = Double.pi * Double(r)
        if d < straight {
            return CGPoint(x: r + CGFloat(d), y: 0.5)
        } else if d < straight + arc {
            let angle = -Double.pi / 2 + (d - straight) / Double(r)
            return CGPoint(x: size.width - r + r * CGFloat(cos(angle)),
                           y: r + r * CGFloat(sin(angle)))
        } else if d < straight * 2 + arc {
            return CGPoint(x: size.width - r - CGFloat(d - straight - arc), y: size.height - 0.5)
        } else {
            let angle = Double.pi / 2 + (d - straight * 2 - arc) / Double(r)
            return CGPoint(x: r + r * CGFloat(cos(angle)),
                           y: r + r * CGFloat(sin(angle)))
        }
    }
}

/// 导航栏展开面板的玻璃：清透放大款，边缘弯折底下封面。
/// iOS 26+ 用系统磨砂玻璃，底下只透糊开的颜色，边缘自带折射；
/// 再叠一层静态透镜高光和厚度内沿，折射感更明显。
/// 静态版不挂手势，里边十项按钮点按不受影响。
/// 低版本回退系统磨砂材质压一层深色，透度接近，字照样清楚。
private struct FrostedGlassPanel: ViewModifier {
    func body(content: Content) -> some View {
        Group {
            if #available(iOS 26.0, *) {
                // 网页里那种放大玻璃：清透款，底下封面被边缘弯折放大，
                // 只压一层深色染色保字清楚，不再用磨砂款糊成一片。
                content.glassEffect(.clear.tint(Color(red: 0.08, green: 0.07, blue: 0.12).opacity(0.42)), in: RoundedRectangle(cornerRadius: 20))
            } else {
                content.background {
                    RoundedRectangle(cornerRadius: 20)
                        .fill(.ultraThinMaterial)
                        .overlay(
                            RoundedRectangle(cornerRadius: 20)
                                .fill(LinearGradient(
                                    stops: [.init(color: .black.opacity(0.46), location: 0),
                                            .init(color: .black.opacity(0.38), location: 1)],
                                    startPoint: .top, endPoint: .bottom))
                        )
                }
            }
        }
        .lensGlass(RoundedRectangle(cornerRadius: 20), interactive: false, rimmed: true)
    }
}

private struct LiquidGlassSegmented: ViewModifier {
    func body(content: Content) -> some View {
        // 分段条里边是两个按钮：外框玻璃同样静态，不抢里边按钮的点按，
        // 边缘亮弧照常游移。
        content.background(Capsule().fill(.white.opacity(0.12)))
            .overlay(Capsule().stroke(.white.opacity(0.22), lineWidth: 1))
    }
}

/// 液态透明条：iOS 26+ 用透明系统液态玻璃，低版本回退半透明白条。
/// 形状是两头全圆的胶囊，玻璃透明，让底下的壁纸透出来。
/// （internal：堆叠卡片的下载按钮也要用。）
struct LiquidGlassBar: ViewModifier {
    /// 满宽行（管理按钮等）在滚动里传 false，只留静态高光不抢上滑；
    /// 小药丸（下载/播放按钮）保持 true，高光跟指尖。
    var interactive: Bool = true
    func body(content: Content) -> some View {
        // 下载药丸满屏都是：真液态玻璃 + 静态亮弧，不逐个游移。
        content.liquidGlassButton(Capsule(), interactive: interactive)
    }
}

/// 搜索框底色：跟底部 dock 栏一样的液态玻璃（iOS 26+ 系统液态玻璃，低版本半透明底）。
private struct LiquidGlassSearch: ViewModifier {
    func body(content: Content) -> some View {
        // 搜索框在滚动内容里：真液态玻璃静态版，不抢上滑、不游移。
        content.liquidGlassButton(RoundedRectangle(cornerRadius: 10), interactive: false)
    }
}

/// 点动特效：点下缩一点、松开弹簧弹回，跟底部 dock 栏的点动一样。
private struct PressBounceButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.90 : 1.0)
            .opacity(configuration.isPressed ? 0.65 : 1.0)
            .animation(.spring(response: 0.35, dampingFraction: 0.55), value: configuration.isPressed)
    }
}

/// 圆钮：玻璃 + 点动合一，直接当 buttonStyle 用。
/// 玻璃不套在 label 里层（之前那样点按没反应），44pt 实心命中区。
/// （internal：堆叠卡片的红心/图钉/播放键也要用。）
struct RoundGlassButtonStyle: ButtonStyle {
    var size: CGFloat = 44
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .frame(width: size, height: size)
            .contentShape(Circle())
            .modifier(LiquidGlassCircle())
            // 玻璃层外边再钉一次整圈命中区：圆钮边缘点下去也算数。
            .contentShape(Circle())
            .scaleEffect(configuration.isPressed ? 0.88 : 1.0)
            .opacity(configuration.isPressed ? 0.65 : 1.0)
            .animation(.spring(response: 0.35, dampingFraction: 0.55), value: configuration.isPressed)
    }
}

/// 卡片上的爱心/播放圆钮：静止半透底，不套液态玻璃、不挂手势、不跑动画。
/// 满屏卡片每张都有这两个钮，液态玻璃的可交互折射和拖动手势会抢目录滑动
/// （哥哥 2026-12-18 真机反馈），所以只留一块静态半透明圆底认轮廓。
/// （internal：堆叠卡片的爱心/播放键也要用。）
struct StaticCardRoundButtonStyle: ButtonStyle {
    var size: CGFloat = 44
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .frame(width: size, height: size)
            .contentShape(Circle())
            .modifier(StaticFrostedGlass(shape: Circle()))
    }
}

/// 卡片下载药丸：静止半透底，同上，不套液态玻璃、不挂手势、不跑动画，
/// 免得满屏下载钮的玻璃折射和手势影响目录滑动。
/// （internal：堆叠卡片的下载按钮也要用。）
struct StaticDownloadPill: ViewModifier {
    func body(content: Content) -> some View {
        content
            .modifier(StaticFrostedGlass(shape: Capsule()))
    }
}

/// 顶行右边的音乐按钮：不要玻璃圆圈，只留音符图标；点一下弹歌单。
/// 放歌时不上下跳、不转圈——音符只跟着律动放大缩小（弱段缩一点、强段放大），
/// 强拍还有小音符飘出来；
/// 停歌/暂停立刻回到原大小停住，飘着的小音符也马上消失。
private struct MusicBounceButton: View {
    @ObservedObject var player: CatalogMusicPlayer
    let action: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var notes: [FloatingNote] = []

    /// 律动量 0~1：主要跟平滑律动量走（强段高、弱段低，慢慢起伏），
    /// 鼓点脉冲只轻轻点一下。没声/停歌接近 0。
    private var pulse: CGFloat {
        guard player.isPlaying else { return 0 }
        // 呼吸保底：电平再稳，波形相位也一直在走，叠一层约一秒一轮的
        // 起伏（幅度跟律动量走），放歌时按钮永远看得见在放大缩小。
        let breath = 0.5 + 0.5 * sin(player.wavePhase * 0.35)
        let value = player.groove * 0.55 + player.beatPulse * 0.35
            + breath * 0.25 * (0.4 + player.groove * 0.6)
        return min(1, CGFloat(value))
    }

    /// 放大缩小：放歌时弱段约 0.88 倍、强段约 1.22 倍，跟着律动呼吸；
    /// 停歌回 1 倍原大小。
    private var iconScale: CGFloat {
        player.isPlaying ? 0.84 + pulse * 0.48 : 1
    }

    var body: some View {
        // 固定 44×44 命中区：律动只放大图标本身，不放大整个按钮的点按范围，
        // 免得放歌时命中区涨到约 58pt、吃掉跟 iPhone/iPad 分段条之间
        // 的间隔，点分段条误触音乐（手机 iPad 同一份代码，哥哥真机两边都有）。
        // 飘音符改 overlay，不参与布局、不挡点按。
        Button(action: action) {
            Image(systemName: "music.note")
                .font(.system(size: 26, weight: .semibold))
                .foregroundStyle(.white)
                .scaleEffect(reduceMotion ? 1 : iconScale)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .frame(width: 44, height: 44)
        .overlay {
            ForEach(notes) { note in
                FloatingNoteView(note: note) { removeNote(note.id) }
            }
            .allowsHitTesting(false)
        }
        // 小音符跟着鼓点飘：明显一拍就飘一个，不再按固定时间飘；没歌不飘。
        .onChange(of: player.beatCount) { _, _ in
            if player.isPlaying, !reduceMotion, player.beatPulse > 0.25 { spawnNote() }
        }
        // 停歌/暂停：飘着的小音符马上消失，不等它们自己飘完。
        .onChange(of: player.isPlaying) { _, playing in
            if !playing { notes.removeAll() }
        }
    }

    private func spawnNote() {
        guard notes.count < 5 else { return }
        let symbols = ["♪", "♫"]
        // 按钮在右上角：音符往左上飘才留在屏里，往右飘直接出屏看不见。
        notes.append(FloatingNote(symbol: symbols.randomElement() ?? "♪",
                                  x: CGFloat.random(in: -16...4),
                                  swayX: CGFloat.random(in: (-22)...(-4)),
                                  tilt: Double.random(in: -24...24)))
    }

    private func removeNote(_ id: UUID) {
        notes.removeAll { $0.id == id }
    }
}

/// 从音乐按钮飘出来的一个小音符：往上飘、边飘边斜、慢慢变淡消失（1.5 秒），
/// 飘完通知外面把它删掉；停歌时外面会直接清空，不等飘完。
private struct FloatingNote: Identifiable {
    let id = UUID()
    let symbol: String
    let x: CGFloat
    let swayX: CGFloat
    let tilt: Double
}

private struct FloatingNoteView: View {
    let note: FloatingNote
    let onDone: () -> Void
    @State private var y: CGFloat = 0
    @State private var x: CGFloat = 0
    @State private var tilt: Double = 0
    @State private var opacity: Double = 1.0

    var body: some View {
        Text(note.symbol)
            .font(.system(size: 20, weight: .bold))
            .foregroundStyle(.white)
            .shadow(color: .black.opacity(0.45), radius: 3, y: 1)
            .opacity(opacity)
            .rotationEffect(.degrees(tilt))
            .offset(x: note.x + x, y: y)
            .onAppear {
                // 按钮贴着屏幕顶边：只往上飘一小截再斜着散开，
                // 飘太高直接出屏、看着像没音符（2026-12-18 真机）。
                // 先保持清楚飘一会儿，后半程才变淡。
                withAnimation(.easeOut(duration: 1.8)) {
                    y = -34
                    x = note.swayX
                    tilt = note.tilt
                }
                withAnimation(.easeIn(duration: 0.9).delay(0.9)) {
                    opacity = 0
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.9) { onDone() }
            }
    }
}

// MARK: - 增加壁纸（管理员）

/// 增加壁纸表单：标题、标签、选 .tendies 文件、选缩略图，按顺序传包、传图、追加条目并推表。
/// 只有登入的管理员能打开（入口在 iPhone 页管理员行）；推表靠本机钥匙串里的 GitHub 钥匙。
private struct AddWallpaperView: View {
    @ObservedObject var store: CatalogStore
    @EnvironmentObject private var accountStore: AccountStore
    @Environment(\.dismiss) private var dismiss
    let onAdded: () -> Void

    /// 分享预填：查看器分享进来时包、视频、标题都已填好，管理员只改标题和标签就传。
    /// 平时走管理员“增加壁纸”时四个都是默认值，全部自己填。
    init(store: CatalogStore, onAdded: @escaping () -> Void,
         prefilledTitle: String = "", prefilledTendiesName: String = "",
         prefilledTendiesData: Data? = nil, prefilledVideoData: Data? = nil) {
        self.store = store
        self.onAdded = onAdded
        _title = State(initialValue: prefilledTitle)
        _tendiesName = State(initialValue: prefilledTendiesName)
        _tendiesData = State(initialValue: prefilledTendiesData)
        _videoData = State(initialValue: prefilledVideoData)
    }

    @State private var title = ""
    @State private var tags = "动漫"
    /// 壁纸给哪个设备：iphone 或 ipad，选 ipad 的传上去就进 iPad 页。
    @State private var device = "iphone"
    @State private var tendiesName = ""
    @State private var tendiesData: Data?
    @State private var thumbItem: PhotosPickerItem?
    @State private var thumbImage: UIImage?
    @State private var thumbData: Data?
    @State private var videoItem: PhotosPickerItem?
    @State private var videoData: Data?
    // 选一次记一次数：相册选中项的编号在没授权时是空的，靠编号触发读取根本启动不了，
    // 所以改靠次数触发——选了就加一，次数一变读取任务就启动，不管有没有编号。
    @State private var thumbPickVersion = 0
    @State private var videoPickVersion = 0
    @State private var showingTendiesPicker = false
    @State private var message = ""
    // 出错时的错误代码与原始细节：长按可选，或点“复制错误代码”一键复制发给灵光。
    @State private var errorDetail = ""
    @State private var copiedError = false
    @State private var busy = false
    // 上传进度（0~1）；nil 表示当前不在上传（读文件/推表阶段可能暂时没有）。
    @State private var uploadProgress: Double?
    // 自动压缩提示：包/视频压完告诉用户“从 X MB 到 Y MB”，上传时显示在进度下面。
    @State private var compressNote = ""

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 12) {
                TextField("标题", text: $title)
                    .textFieldStyle(.roundedBorder)
                TextField("标签（逗号或顿号分隔）", text: $tags)
                    .textFieldStyle(.roundedBorder)
                Picker("给哪个设备", selection: $device) {
                    Text("iPhone").tag("iphone")
                    Text("iPad").tag("ipad")
                }
                .pickerStyle(.segmented)
                .disabled(busy)
                Button(tendiesName.isEmpty ? "选 .tendies 文件" : "已选：\(tendiesName).tendies") {
                    showingTendiesPicker = true
                }
                .buttonStyle(.bordered)
                .disabled(busy)
                PhotosPicker(selection: Binding(
                    get: { thumbItem },
                    set: { newValue in
                        thumbItem = newValue
                        if newValue != nil { thumbPickVersion += 1 }
                    }
                ), matching: .images) {
                    Text(thumbImage == nil ? "选缩略图（可不选）" : "已选缩略图")
                }
                .buttonStyle(.bordered)
                .disabled(busy)
                if let thumbImage {
                    Image(uiImage: thumbImage)
                        .resizable().scaledToFit().frame(height: 120)
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                }
                PhotosPicker(selection: Binding(
                    get: { videoItem },
                    set: { newValue in
                        videoItem = newValue
                        if newValue != nil { videoPickVersion += 1 }
                    }
                ), matching: .videos) {
                    Text(videoData == nil ? "选预览视频" : "已选预览视频")
                }
                .buttonStyle(.bordered)
                .disabled(busy)
                if busy {
                    ProgressView()
                    if let uploadProgress {
                        ProgressView(value: uploadProgress)
                            .progressViewStyle(.linear)
                        Text("正在上传 \(Int((uploadProgress * 100).rounded()))%，大文件传得慢是正常的")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    if !compressNote.isEmpty {
                        Text(compressNote)
                            .font(.caption).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                } else if (thumbItem != nil && thumbData == nil) || (videoItem != nil && videoData == nil) {
                    // 图/视频还在从相册读取：转圈动画提示，读完自动消失并放开上传按钮。
                    HStack(spacing: 8) {
                        ProgressView()
                        Text("图/视频还在读取，读完自动放开上传按钮。")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                if !message.isEmpty {
                    Text(message).font(.caption).foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                    if !errorDetail.isEmpty {
                        Text(errorDetail)
                            .font(.caption2)
                            .monospaced()
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                        Button(copiedError ? "已复制，去聊天里粘贴给灵光" : "复制错误代码") {
                            UIPasteboard.general.string = errorDetail
                            copiedError = true
                        }
                        .font(.caption)
                        .buttonStyle(.bordered)
                    }
                }
                Text("缩略图和预览视频都可选：选了视频就用视频当封面（卡片里点播放才播一遍）；没视频才会用图或包里的图自动生成封面；预览视频不选也能下载安装。")
                    .font(.caption).foregroundStyle(.secondary)
                Button("增加到目录") { Task { await add() } }
                    .buttonStyle(.borderedProminent)
                    .disabled(busy || title.trimmingCharacters(in: .whitespaces).isEmpty
                              || tendiesData == nil
                              || (thumbItem != nil && thumbData == nil)
                              || (videoItem != nil && videoData == nil))
                Text("构建 \(AppBuild.tag)")
                    .font(.caption2).foregroundStyle(.secondary)
                Spacer()
            }
            .padding()
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(AppBackgroundView())
            .navigationTitle("增加壁纸")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
            }
            // 不用 SwiftUI fileImporter：部分系统版本上它会把自定义后缀整排置灰点不动。
            // 改用 UIDocumentPicker（asCopy 取副本，免安全域处理），public.item 收一切文件。
            .sheet(isPresented: $showingTendiesPicker) {
                DocumentPicker(contentTypes: [.item]) { url in
                    guard let data = try? Data(contentsOf: url) else {
                        fail("没读到文件，重新选一次。", code: "E-101 壁纸包读取-无内容")
                        return
                    }
                    // 后缀不限死：.tendies 直接收；其他后缀按内容认（ZYLOVEv1 魔数或标准 zip 都算）。
                    let looksLikeZip = data.count > 4 && data[data.startIndex] == 0x50 && data[data.startIndex + 1] == 0x4B
                    let looksLikeTendies = url.pathExtension.lowercased() == "tendies"
                        || ZyLoveCrypto.isZyLove(data)
                        || looksLikeZip
                    guard looksLikeTendies else {
                        fail("这个文件认不出是壁纸包，重新选一次。", code: "E-102 壁纸包读取-内容不识别")
                        return
                    }
                    tendiesName = url.deletingPathExtension().lastPathComponent
                    tendiesData = data
                    message = ""
                    errorDetail = ""
                }
            }
            .task(id: thumbPickVersion) {
                guard let item = thumbItem else { return }
                do {
                    let data = try await Self.loadImageData(from: item)
                    if let image = UIImage(data: data),
                       let jpeg = CoverImageCompressor.compress(image) {
                        thumbImage = image
                        thumbData = jpeg
                    } else {
                        thumbItem = nil
                        fail("这张图没读到，重新选一次。", code: "E-201 图片读取-无内容")
                    }
                } catch is CancellationError {
                    // 换了新选择或离开页面导致的取消，不算失败，安静退出。
                    return
                } catch {
                    if Task.isCancelled { return }
                    thumbItem = nil
                    fail("图片 30 秒没读出来，已停止等待。重新选一次；反复失败就重启手机再试。", code: "E-203 图片读取-超时", detail: String(describing: error))
                }
            }
            .task(id: videoPickVersion) {
                guard let item = videoItem else { return }
                do {
                    videoData = try await Self.loadVideoData(from: item)
                } catch is CancellationError {
                    // 换了新选择或离开页面导致的取消，不算失败，安静退出。
                    return
                } catch {
                    // 旧任务超时后才回来、用户已经换了新选择时，不清新选择、不报错。
                    if Task.isCancelled { return }
                    videoItem = nil
                    fail("视频 30 秒没读出来，已停止等待。先在相册里把视频点开播一遍（最好连 WiFi），再重新选一次。", code: "E-204 视频读取-超时", detail: String(describing: error))
                }
            }
        }
    }

    /// 视频读取（视频当预览用，绝不跳过）：先走文件导出，系统把视频拷到临时文件再读，
    /// 不整段往内存里塞，本地小视频这条路最稳；导出文件读不到再回数据直读。
    /// 两通道都不行就抛超时，绝不让界面无限转圈。
    /// 批量导入页复用同一套读取逻辑。
    static func loadVideoData(from item: PhotosPickerItem) async throws -> Data {
        if let url = try await withReadTimeout(seconds: 30, work: {
            try await item.loadTransferable(type: URL.self)
        }) {
            if let data = try? Data(contentsOf: url) {
                return data
            }
        }
        if let data = try await withReadTimeout(seconds: 30, work: {
            try await item.loadTransferable(type: Data.self)
        }) {
            return data
        }
        throw URLError(.timedOut)
    }

    /// 图片读取（防干等版）：与视频同款，数据直读 30 秒，超时换导出文件通道再 30 秒。
    private static func loadImageData(from item: PhotosPickerItem) async throws -> Data {
        if let data = try await withReadTimeout(seconds: 30, work: {
            try await item.loadTransferable(type: Data.self)
        }) {
            return data
        }
        if let url = try await withReadTimeout(seconds: 30, work: {
            try await item.loadTransferable(type: URL.self)
        }) {
            return try Data(contentsOf: url)
        }
        throw URLError(.timedOut)
    }

    /// 给可能卡死的读取操作加真超时：到点就报错返回，不等卡住的任务。
    /// 旧版用任务组等第一个结果，卡住的子任务不响应取消时组会一直等，
    /// 所以 30 秒到了界面还在转；新版用“谁先到谁赢、输家直接丢弃”的办法，
    /// 超时到了就报错，卡住的后台任务不再挡界面。
    /// 超时和读取都用独立任务跑，不跟主界面抢道，保证到点一定能报错。
    private actor TimeoutGate {
        private var done = false
        func claim() -> Bool {
            if done { return false }
            done = true
            return true
        }
    }

    private static func withReadTimeout<T: Sendable>(seconds: TimeInterval,
                                                     work: @escaping @Sendable () async throws -> T?) async throws -> T? {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<T?, Error>) in
            let gate = TimeoutGate()
            Task.detached {
                do {
                    let result = try await work()
                    if await gate.claim() {
                        continuation.resume(returning: result)
                    }
                } catch {
                    if await gate.claim() {
                        continuation.resume(throwing: error)
                    }
                }
            }
            Task.detached {
                try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                if await gate.claim() {
                    continuation.resume(throwing: URLError(.timedOut))
                }
            }
        }
    }

    /// 统一报错：正文说人话，附上错误代码和原始细节，方便一键复制发回给灵光。
    private func fail(_ text: String, code: String, detail: String = "") {
        message = text
        errorDetail = detail.isEmpty ? code : "\(code) | \(detail)"
        copiedError = false
    }

    /// 增加流程：传包 → （选了视频传视频当封面，否则传图）→ 追加条目并推表。
    @MainActor
    private func add() async {
        guard let token = accountStore.loadToken() else {
            fail("先在管理员页保存 GitHub 钥匙。", code: "E-301 增加壁纸-缺少钥匙")
            return
        }
        guard let packageData = tendiesData else { return }
        // iPad 页尺寸检查：iPhone 细长的包不让传到 iPad 页（画布读不到时不拦）。
        if device == "ipad", let canvas = PackageCanvas.size(of: packageData),
           PackageCanvas.isIPhoneTall(canvas) {
            fail("这是 iPhone 尺寸，不能传到 iPad 页。", code: "E-306 增加壁纸-iPad 尺寸不对")
            return
        }
        // 包太大自动压小（超过 20M 才压，无损，只压包里的 PNG 图）。
        let (uploadPackageData, packageNote) = PackageCompressor.compressIfOversized(packageData)
        compressNote = packageNote ?? ""
        // 封面优先级：选了视频 → 视频直接当封面（不抽帧）；没视频才找图（选的图 > 包里的图）。
        var imageData: Data?
        if videoData == nil {
            imageData = thumbData ?? Self.autoThumbnail(from: uploadPackageData)
        }
        guard videoData != nil || imageData != nil else {
            fail("封面没着落：这个包里没找到图，点上方\"选缩略图\"手动选一张。", code: "E-302 增加壁纸-无封面来源")
            return
        }
        let id = CatalogStore.safeID(from: tendiesName)
        // 按包去重：同名可能是不同包、不同名可能是同一个包，只比名字会认错。
        // 包的描述符 UUID 才是包本身的身份，目录里已有同样 UUID 的就别再传。
        // （共用/占位 UUID 除外：多张老包共用一个，单凭它认不出，跳过这道。）
        let descriptorUUID = (try? TendiesPackage.inspect(uploadPackageData, zip: ZipFoundationAdapter()))?.descriptorUUID
        if let descriptorUUID, !isSharedPlaceholderDescriptorUUID(descriptorUUID),
           let dup = store.item(withUUID: descriptorUUID) {
            fail("目录里已有这张壁纸「\(dup.title)」（包一样），不用再传。", code: "E-305 增加壁纸-包已重复")
            return
        }
        guard !store.items.contains(where: { $0.id == id }) else {
            fail("已有同名壁纸，换个文件名。", code: "E-303 增加壁纸-条目重名")
            return
        }
        busy = true
        defer { busy = false; uploadProgress = nil }
        let parsedTags = tags
            .components(separatedBy: CharacterSet(charactersIn: ",，、"))
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        let finalTags = parsedTags.isEmpty ? ["动漫"] : parsedTags
        do {
            try await store.uploadWallpaperFile(name: "\(id).tendies", data: uploadPackageData, token: token,
                                                progress: { value in Task { @MainActor in uploadProgress = value } })
            // 视频优先：选了视频就不传静态封面图，thumbnail 和 preview 都指这个视频。
            var thumbnailURL = ""
            var previewURL = ""
            if let videoData {
                // 预览视频上传前先压到 1-2M 码率，8M 的视频压完明显变小；压不动就用原视频。
                var uploadVideoData = videoData
                if let compressed = await VideoCompressor.compressToPreview(videoData) {
                    let videoNote = "视频已自动压小：从 \(formatMB(videoData.count)) 压到 \(formatMB(compressed.count))。"
                    compressNote = compressNote.isEmpty ? videoNote : compressNote + " " + videoNote
                    uploadVideoData = compressed
                }
                // 预览视频每次用唯一新名：免得删了重传同名时撞上缓存，目录里一直显示旧视频。
                let videoName = CatalogStore.previewVideoName(for: id)
                try await store.uploadWallpaperFile(name: videoName, data: uploadVideoData, token: token,
                                                    progress: { value in Task { @MainActor in uploadProgress = value } })
                previewURL = CatalogStore.wallpapersRawBase + videoName
                thumbnailURL = previewURL
            } else {
                try await store.uploadWallpaperFile(name: "\(id)-thumb.jpg", data: imageData!, token: token,
                                                    progress: { value in Task { @MainActor in uploadProgress = value } })
                thumbnailURL = CatalogStore.wallpapersRawBase + "\(id)-thumb.jpg"
            }
            let newItem = CatalogItem(
                id: id, title: title.trimmingCharacters(in: .whitespaces), tags: finalTags,
                thumbnailURL: thumbnailURL,
                previewURL: previewURL,
                packageURL: CatalogStore.wallpapersRawBase + "\(id).tendies",
                pinned: false, downloads: 0, device: device, uuid: descriptorUUID,
                createdAt: Date().timeIntervalSince1970)
            // 新传的放第一个非置顶位置（置顶后面、其他旧条目前面），不再追加到最后。
            var updatedItems = store.items
            let insertAt = updatedItems.firstIndex(where: { !$0.pinned }) ?? updatedItems.endIndex
            updatedItems.insert(newItem, at: insertAt)
            try await store.pushCatalog(updatedItems, token: token)
            onAdded()
        } catch {
            fail("没推上去，请点“复制错误代码”发给灵光。", code: "E-304 上传目录-失败", detail: String(describing: error))
        }
    }

    /// 没选缩略图时的兜底：从包里挑背景层的图自动压一张。
    /// 找图条件放宽：assets 路径大小写不敏感、前后缀不限，常见图片格式都认；
    /// 实在没命中就全包逐张试解，挑像素最大的当封面，尽量不卡在封面这步。
    private static func autoThumbnail(from packageData: Data) -> Data? {
        let zip = ZipFoundationAdapter()
        // 包可能是 ZYLOVEv1 加密包，先还原成明文 zip 再翻资产。
        let plain: Data
        if ZyLoveCrypto.isZyLove(packageData) {
            guard let decrypted = try? ZyLoveCrypto.decrypt(packageData) else { return nil }
            plain = decrypted
        } else {
            plain = packageData
        }
        guard let entries = try? zip.listEntries(in: plain) else { return nil }
        let imageExts = ["jpeg", "jpg", "png", "heic", "heif", "webp", "tiff", "bmp", "gif"]
        let isImageEntry = { (path: String) -> Bool in
            imageExts.contains((path as NSString).pathExtension.lowercased())
        }
        // 资产图片里优先背景层，其次 assets 下第一张；
        // 都没有就把全包的图挨个解开，挑像素面积最大的那张。
        let assetImages = entries.filter { isImageEntry($0) && $0.lowercased().contains("assets") }
        if let picked = assetImages.first(where: { $0.lowercased().contains("background") })
            ?? assetImages.first,
            let data = try? zip.readEntry(picked, in: plain),
            let image = UIImage(data: data) {
            return Self.compressThumbnail(image)
        }
        var bestImage: UIImage?
        var bestPixels: CGFloat = 0
        for path in entries.filter(isImageEntry) {
            guard let data = try? zip.readEntry(path, in: plain),
                  let image = UIImage(data: data) else { continue }
            let pixels = image.size.width * image.size.height * image.scale
            if pixels > bestPixels {
                bestPixels = pixels
                bestImage = image
            }
            if bestPixels > 2_000_000 { break } // 够大就收手，别把大包全翻一遍。
        }
        guard let image = bestImage else { return nil }
        return Self.compressThumbnail(image)
    }

    /// 宽压到 660（卡片显示约 570 像素，660 肉眼看不出糊），控制封面图体积。
    private static func compressThumbnail(_ image: UIImage) -> Data? {
        let maxWidth: CGFloat = 660
        let size = image.size
        let scale = min(1, maxWidth / max(size.width, 1))
        let scaled = UIGraphicsImageRenderer(size: CGSize(width: size.width * scale, height: size.height * scale)).image { _ in
            image.draw(in: CGRect(x: 0, y: 0, width: size.width * scale, height: size.height * scale))
        }
        return scaled.jpegData(compressionQuality: 0.85)
    }
}

// MARK: - 预览播放器

/// 系统视频播放器播预览视频，关掉页面就停。
private struct PreviewPlayerView: View {
    let item: CatalogItem
    @State private var player: AVPlayer?
    @State private var statusObservation: NSKeyValueObservation?
    @State private var silentHeld = false

    var body: some View {
        VStack {
            if isImagePath(item.previewURL) {
                // 预览是图片：全屏看图（整张锁屏都看得见），不走视频播放器。
                CachedCoverImage(urlString: item.previewURL, contentMode: .fit)
                    .background(Color.black)
            } else if let player {
                VideoPlayer(player: player)
                    .onAppear {
                        Task { @MainActor in
                            if let current = player.currentItem {
                                await AudioSessionCoordinator.prepareSilentItem(current)
                            }
                            guard self.player === player else { return }
                            if !silentHeld {
                                silentHeld = true
                                AudioSessionCoordinator.beginSilentVideo()
                            }
                            player.play()
                        }
                    }
                    .onDisappear {
                        player.pause()
                        if silentHeld {
                            silentHeld = false
                            AudioSessionCoordinator.endSilentVideo()
                        }
                    }
            } else {
                Text("预览暂不可用").foregroundStyle(.secondary)
            }
        }
        // 关掉预览就把播放器彻底放掉：只暂停不释放，锁屏上还会留一个“未在播放”的播放器。
        .onDisappear {
            player?.pause()
            player?.replaceCurrentItem(with: nil)
            statusObservation = nil
            player = nil
            if silentHeld {
                silentHeld = false
                AudioSessionCoordinator.endSilentVideo()
            }
        }
        .onAppear {
            guard !isImagePath(item.previewURL) else { return }
            // 预览先走缓存线（assetBase）、失败回退香港线。
            let candidates = MirrorRoutes.mirrorURLs(for: item.previewURL)
            guard let url = candidates.first else { return }
            let p = AVPlayer(playerItem: AVPlayerItem(asset: catalogVideoAsset(url)))
            p.isMuted = true
            player = p
            // 主链（jsDelivr）播不起来就换同一文件的 raw 直链，只换一次。
            // 回调可能不在主线程，换播放器那步回到主线程做。
            if let fallbackURL = candidates.dropFirst().first
                ?? CatalogStore.rawGitHubURL(from: item.previewURL),
               let currentItem = p.currentItem {
                var didFallback = false
                statusObservation = currentItem.observe(\.status, options: [.new]) { [weak p] observed, _ in
                    guard observed.status == .failed, !didFallback else { return }
                    DispatchQueue.main.async { [weak p] in
                        guard let p, !didFallback else { return }
                        didFallback = true
                        let fallbackItem = AVPlayerItem(asset: catalogVideoAsset(fallbackURL))
                        p.replaceCurrentItem(with: fallbackItem)
                        Task { @MainActor in
                            await AudioSessionCoordinator.prepareSilentItem(fallbackItem)
                            p.play()
                        }
                    }
                }
            }
        }
    }
}


// MARK: - 换视频（管理员）

/// 给已有壁纸换预览视频：选一个视频传到仓库，覆盖同名预览文件，
/// 再把这条的预览和封面地址改成新视频，推表。
/// 没视频的条目也能用，按钮会显示“加视频”。
/// 只有登入的管理员能打开（入口在卡片上）；推表靠本机钥匙串里的 GitHub 钥匙。
private struct ReplaceVideoView: View {
    @ObservedObject var store: CatalogStore
    @EnvironmentObject private var accountStore: AccountStore
    @Environment(\.dismiss) private var dismiss
    let item: CatalogItem
    let onDone: () -> Void

    @State private var videoItem: PhotosPickerItem?
    @State private var videoData: Data?
    // 选一次记一次数：相册选中项的编号在没授权时是空的，靠编号触发读取根本启动不了，
    // 所以改靠次数触发——选了就加一，次数一变读取任务就启动，不管有没有编号。
    @State private var videoPickVersion = 0
    @State private var message = ""
    // 出错时的错误代码与原始细节：长按可选，或点“复制错误代码”一键复制发给灵光。
    @State private var errorDetail = ""
    @State private var copiedError = false
    @State private var busy = false
    // 上传进度（0~1）；nil 表示当前不在上传。
    @State private var uploadProgress: Double?

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 12) {
                Text("给「\(item.title)」换视频")
                    .font(.headline)
                Text(item.previewURL.isEmpty
                     ? "这张现在没有预览视频，选一个传上去，卡片就播视频当封面。"
                     : "选一个新视频传上去，会自动用新文件名保存，旧的预览文件自动删掉，卡片立刻显示新视频。")
                    .font(.caption).foregroundStyle(.secondary)
                PhotosPicker(selection: Binding(
                    get: { videoItem },
                    set: { newValue in
                        videoItem = newValue
                        if newValue != nil { videoPickVersion += 1 }
                    }
                ), matching: .videos) {
                    Text(videoData == nil ? "选预览视频" : "已选预览视频")
                }
                .buttonStyle(.bordered)
                .disabled(busy)
                if busy {
                    ProgressView()
                    if let uploadProgress {
                        ProgressView(value: uploadProgress)
                            .progressViewStyle(.linear)
                        Text("正在上传 \(Int((uploadProgress * 100).rounded()))%，大文件传得慢是正常的")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                } else if videoItem != nil && videoData == nil {
                    HStack(spacing: 8) {
                        ProgressView()
                        Text("视频还在读取，读完自动放开上传按钮。")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                if !message.isEmpty {
                    Text(message).font(.caption).foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                    if !errorDetail.isEmpty {
                        Text(errorDetail)
                            .font(.caption2)
                            .monospaced()
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                        Button(copiedError ? "已复制，去聊天里粘贴给灵光" : "复制错误代码") {
                            UIPasteboard.general.string = errorDetail
                            copiedError = true
                        }
                        .font(.caption)
                        .buttonStyle(.bordered)
                    }
                }
                Button(item.previewURL.isEmpty ? "加视频到目录" : "换视频并更新目录") { Task { await replace() } }
                    .buttonStyle(.borderedProminent)
                    .disabled(busy || videoData == nil)
                Text("构建 \(AppBuild.tag)")
                    .font(.caption2).foregroundStyle(.secondary)
                Spacer()
            }
            .padding()
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(AppBackgroundView())
            .navigationTitle("换视频")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
            }
            .task(id: videoPickVersion) {
                guard let pickerItem = videoItem else { return }
                do {
                    videoData = try await Self.loadVideoData(from: pickerItem)
                } catch is CancellationError {
                    return
                } catch {
                    if Task.isCancelled { return }
                    videoItem = nil
                    fail("视频 30 秒没读出来，已停止等待。先在相册里把视频点开播一遍（最好连 WiFi），再重新选一次。", code: "E-304 换视频-视频读取超时", detail: String(describing: error))
                }
            }
        }
    }

    /// 换视频流程：传视频（每次生成唯一新名，绕开缓存）→ 改这条的预览和封面地址 → 推表
    /// → 删旧预览文件 → 清旧 URL 本地缓存。换完卡片立刻显示新视频。
    @MainActor
    private func replace() async {
        guard let token = accountStore.loadToken() else {
            fail("先在管理员页保存 GitHub 钥匙。", code: "E-301 换视频-缺少钥匙")
            return
        }
        guard let videoData else { return }
        busy = true
        defer { busy = false; uploadProgress = nil }
        do {
            // 预览视频一律转成 mp4 再传：手机录的是 mov，不转就存成 .mov，
            // 目录里挂不上、卡片也不播。压不动就原样传，但后缀照样写 mp4。
            var uploadVideoData = videoData
            if let compressed = await VideoCompressor.compressToPreview(videoData) {
                uploadVideoData = compressed
            }
            // 每次换视频都用唯一新名：同名覆盖会被 CDN 和手机缓存认成旧文件，
            // 新视频传上去目录里还一直显示旧的；新名直接绕开缓存，不用手动改名。
            let videoName = CatalogStore.previewVideoName(for: item.id)
            try await store.uploadWallpaperFile(name: videoName, data: uploadVideoData, token: token,
                                                progress: { value in Task { @MainActor in uploadProgress = value } })
            let videoURL = CatalogStore.wallpapersRawBase + videoName
            let live = store.items.first { $0.id == item.id } ?? item
            let updated = CatalogItem(
                id: live.id, title: live.title, tags: live.tags,
                thumbnailURL: videoURL, previewURL: videoURL,
                packageURL: live.packageURL, pinned: live.pinned, downloads: live.downloads, device: live.device, uuid: live.uuid, createdAt: live.createdAt, package2URL: live.package2URL, enc2: live.enc2, keyVersion: live.keyVersion)
            let newItems = store.items.map { $0.id == item.id ? updated : $0 }
            try await store.pushCatalog(newItems, token: token)
            // 新文件已传上去、目录表已指向新名，再删旧的预览文件（只删这张的
            // 预览视频，.tendies 包不动；删错了可从 git 历史恢复）。
            await store.deleteOldPreviewVideos(id: item.id, keepName: videoName, token: token)
            // 清掉旧 URL 的本地缓存，卡片立刻显示新视频，不用等缓存过期。
            for oldURLString in [live.thumbnailURL, live.previewURL] where oldURLString != videoURL {
                CatalogStore.clearLocalCache(for: oldURLString)
            }
            onDone()
            dismiss()
        } catch {
            fail("没换上去，请点“复制错误代码”发给灵光。", code: "E-305 换视频-上传失败", detail: String(describing: error))
        }
    }

    /// 视频读取（视频当预览用，绝不跳过）：先走文件导出，系统把视频拷到临时文件再读，
    /// 不整段往内存里塞，本地小视频这条路最稳；导出文件读不到再回数据直读。
    /// 两通道都不行就抛超时，绝不让界面无限转圈。
    private static func loadVideoData(from pickerItem: PhotosPickerItem) async throws -> Data {
        if let url = try await withReadTimeout(seconds: 30, work: {
            try await pickerItem.loadTransferable(type: URL.self)
        }) {
            if let data = try? Data(contentsOf: url) {
                return data
            }
        }
        if let data = try await withReadTimeout(seconds: 30, work: {
            try await pickerItem.loadTransferable(type: Data.self)
        }) {
            return data
        }
        throw URLError(.timedOut)
    }

    /// 给可能卡死的读取操作加真超时：到点就报错返回，不等卡住的任务。
    private actor TimeoutGate {
        private var done = false
        func claim() -> Bool {
            if done { return false }
            done = true
            return true
        }
    }

    private static func withReadTimeout<T: Sendable>(seconds: TimeInterval,
                                                     work: @escaping @Sendable () async throws -> T?) async throws -> T? {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<T?, Error>) in
            let gate = TimeoutGate()
            Task.detached {
                do {
                    let result = try await work()
                    if await gate.claim() {
                        continuation.resume(returning: result)
                    }
                } catch {
                    if await gate.claim() {
                        continuation.resume(throwing: error)
                    }
                }
            }
            Task.detached {
                try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                if await gate.claim() {
                    continuation.resume(throwing: URLError(.timedOut))
                }
            }
        }
    }

    /// 统一报错：正文说人话，附上错误代码和原始细节，方便一键复制发回给灵光。
    private func fail(_ text: String, code: String, detail: String = "") {
        message = text
        errorDetail = detail.isEmpty ? code : "\(code) | \(detail)"
        copiedError = false
    }
}

// MARK: - 详情页（点卡片打开的二级页）

/// 点卡片打开的详情页：大封面、名字、标签、下载按钮；
/// 管理员在下面看到管理区：加视频/换视频、换壁纸、换名字、换标签、删除壁纸，
/// 按钮都是液态玻璃胶囊（下载条同款）。
/// 显示的名字、标签都从目录表里现查（live），详情页里改名、换标签后页面立刻跟着变；
/// 条目被删了就自动退回目录页。
private struct CatalogDetailView: View {
    let item: CatalogItem
    @ObservedObject var store: CatalogStore
    @ObservedObject var favorites: FavoritesStore
    @Environment(\.dismiss) private var dismiss
    let isAdmin: Bool
    let adminBusy: Bool
    let onPreview: () -> Void
    let onDownload: () async -> Void
    let onTogglePin: () -> Void
    let onDelete: () -> Void
    let onReplaceVideo: () -> Void
    /// 原位展开：大封面跟卡片封面同位匹配；关闭走 onClose 缩回原卡。
    var heroNamespace: Namespace.ID? = nil
    var heroID: String = ""
    var onClose: (() -> Void)? = nil
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// 背景和文字在封面放大时淡入；关闭时先淡出，再缩回原卡。
    @State private var chromeShown = false

    /// 编辑壁纸：换视频/换壁纸/换名字/换标签合并成一个编辑页，改完一次保存。
    @State private var showingEdit = false
    @State private var adminMessage = ""
    @State private var adminMessageIsError = false
    /// 分享壁纸：下好的包写进临时文件后调系统分享单。
    @State private var shareFileURL: URL?
    @State private var sharing = false
    @State private var heartBurst = false

    /// 目录表里最新那条（改名、换标签、换视频后都从这里读，不用打开时那份旧的）。
    private var live: CatalogItem {
        store.items.first { $0.id == item.id } ?? item
    }

    /// 封面宽：按现真机只小一点点（手机 300→284、iPad 420→400），
    /// 再按屏幕高度收一刀，给标题/标签/下载钮/底栏留够地方，一屏装下。
    private func coverWidth(for size: CGSize) -> CGFloat {
        let cap: CGFloat = UIDevice.current.userInterfaceIdiom == .pad ? 400 : 284
        let byHeight = max(size.height - 300, 260) * 9 / 19.5
        return min(cap, byHeight, max(size.width - 48, 200))
    }

    var body: some View {
        ZStack {
            AppBackgroundView()
                .opacity(chromeShown ? 1 : 0)
                .ignoresSafeArea()
            GeometryReader { geo in
            ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                // 大封面再小一号（哥哥 2026-12-29 定）：按屏幕高度算尺寸，
                // 封面+标题+标签+下载按钮一个屏幕装下不用滑，下载钮不被底栏盖。
                // 宽高都写死，不让封面图/预览层把高度撑过一屏（旧版只限宽不限高）。
                let coverW = coverWidth(for: geo.size)
                coverSection
                    .frame(width: coverW, height: coverW * 19.5 / 9)
                    .frame(maxWidth: .infinity, alignment: .center)
                VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 8) {
                    RoundedRectangle(cornerRadius: 2)
                        .fill(Color(hex: "#38BDF8"))
                        .frame(width: 4, height: 26)
                    Text(live.title)
                        .font(.title3).bold()
                        .foregroundStyle(.white)
                        .lineLimit(2)
                    if live.pinned {
                        Text("置顶")
                            .font(.caption2).bold()
                            .foregroundStyle(.white)
                            .padding(.horizontal, 6).padding(.vertical, 2)
                            .modifier(NativeClearGlass(shape: Capsule()))
                    }
                }
                Text(live.tags.map { "#\($0)" }.joined(separator: " ")
                    + (live.downloads > 0 ? " · 下载 \(live.downloads) 次" : ""))
                    .font(.subheadline).foregroundStyle(.white.opacity(0.85))
                // 下载主按钮：详情页不再是死胡同，管理员和普通用户都能下。
                Button {
                    Task { await onDownload() }
                } label: {
                    HStack(spacing: 8) {
                        if store.downloadingIDs.contains(live.id) {
                            ProgressView().tint(.white).controlSize(.small)
                            Text("下载中…")
                        } else if store.isDownloaded(live) {
                            Image(systemName: "checkmark.circle.fill")
                            Text("已下载 · 点按重新下载")
                        } else {
                            Image(systemName: "arrow.down.circle.fill")
                            Text("下载这张壁纸")
                        }
                    }
                    .font(.headline)
                    .foregroundStyle(.white)
                    .lineLimit(1).minimumScaleFactor(0.8)
                    // 按钮大小固定：下载/已下载/下载中同尺寸不跳（哥哥 2026-12-29 定）。
                    .frame(width: 260, height: 52)
                    .modifier(NativeClearGlass(shape: Capsule()))
                }
                .frame(maxWidth: .infinity, alignment: .center)
                .buttonStyle(PolishPressStyle())
                .disabled(store.downloadingIDs.contains(live.id))
                if isAdmin {
                    Text("管理").font(.caption).foregroundStyle(.secondary)
                    // 四个改动（换视频/换壁纸/换名字/换标签）收成一个“编辑壁纸”按钮，
                    // 点一下弹确认框选；分享、删除还是单独的按钮。
                    adminButton("编辑壁纸") { showingEdit = true }
                    adminButton("分享壁纸") { shareWallpaper() }
                    Button("删除壁纸", action: onDelete)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.red)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                        .modifier(LiquidGlassBar(interactive: false))
                        .buttonStyle(PressBounceButtonStyle())
                        .disabled(adminBusy)
                }
                if !adminMessage.isEmpty {
                    Text(adminMessage)
                        .font(.caption)
                        .foregroundStyle(adminMessageIsError ? .red : .secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 20)
                }
                .opacity(chromeShown ? 1 : 0)
                .offset(y: chromeShown ? 0 : 18)
            }
            .padding(.horizontal)
            .padding(.top, 48)
            .padding(.bottom, 88)
            }
            }
        }
        .overlay(alignment: .topLeading) {
            // 关闭钮：点一下文字背景先淡出，封面再缩回原来那张卡。
            Button {
                closeDetail()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.white)
            }
            .buttonStyle(StaticCardRoundButtonStyle(size: 36))
            .padding(.leading, 16)
            .padding(.top, 8)
            .opacity(chromeShown ? 1 : 0)
            .accessibilityLabel("关闭详情")
        }
        .onAppear {
            withAnimation(reduceMotion ? .easeOut(duration: 0.2)
                                       : .spring(response: 0.5, dampingFraction: 0.85).delay(0.1)) {
                chromeShown = true
            }
        }
        .navigationTitle(live.title)
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $showingEdit) {
            EditWallpaperView(store: store, item: live, onDone: {
                showingEdit = false
                adminMessage = "已保存。"
                adminMessageIsError = false
            })
        }
        .sheet(isPresented: Binding(
            get: { shareFileURL != nil },
            set: { if !$0 { shareFileURL = nil } }
        )) {
            if let shareFileURL {
                ShareSheet(activityItems: [shareFileURL])
            }
        }
        .onReceive(store.$items) { items in
            if !items.contains(where: { $0.id == item.id }) {
                if let onClose { onClose() } else { dismiss() }
            }
        }
    }

    /// 关闭：文字背景先淡出，再让外面把封面缩回原卡。
    private func closeDetail() {
        guard let onClose else { dismiss(); return }
        if reduceMotion {
            onClose()
            return
        }
        withAnimation(.easeOut(duration: 0.16)) { chromeShown = false }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { onClose() }
    }

    /// 大封面：封面图跟卡片同一张，从卡片位置放大；收藏心左上、图钉右上。
    private var coverSection: some View {
        ZStack(alignment: .top) {
            ZStack {
                heroCoverImage
                // 点封面播放/暂停预览（哥哥 2026-12-29 定：上滑预览去掉没用）。
                if let coverVideoURL {
                    CoverTapPlayView(videoURL: coverVideoURL)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipped()
            .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
            .overlay(alignment: .bottom) {
                Text(coverVideoURL == nil ? "这张没有预览视频" : "点封面播放")
                    .font(.caption2.weight(.semibold)).foregroundStyle(.white)
                    .padding(.horizontal, 10).padding(.vertical, 5)
                    .background(.black.opacity(0.45), in: Capsule())
                    .padding(.bottom, 10)
                    .opacity(chromeShown ? 1 : 0)
                    .allowsHitTesting(false)
            }
            HStack {
                // 左上下载次数小玻璃胶囊，新和次数一起显。
                DownloadCountCapsule(count: store.effectiveDownloads(live), isNew: live.isNewArrival)
                    .padding(.top, live.isNewArrival ? 6 : 0)
                // 收藏心跟在胶囊旁边。
                Button {
                    let adding = !favorites.isFavorite(live.id)
                    withAnimation(.spring(response: 0.35, dampingFraction: 0.55)) {
                        favorites.toggle(live.id)
                    }
                    PolishHaptic.tap()
                    if adding {
                        heartBurst = true
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.65) { heartBurst = false }
                    }
                } label: {
                    Image(systemName: favorites.isFavorite(live.id) ? "heart.fill" : "heart")
                        .foregroundStyle(favorites.isFavorite(live.id) ? .red : .white)
                        .contentTransition(.symbolEffect(.replace))
                        .overlay { if heartBurst { HeartBurstView() } }
                }
                .buttonStyle(StaticCardRoundButtonStyle())
                .accessibilityLabel(favorites.isFavorite(live.id) ? "取消收藏" : "收藏")
                if !live.previewURL.isEmpty, isImagePath(live.previewURL), URL(string: live.previewURL) != nil {
                    Button(action: onPreview) {
                        Image(systemName: "play.fill")
                            .foregroundStyle(.white)
                    }
                    .buttonStyle(RoundGlassButtonStyle())
                }
                Spacer()
                if isAdmin {
                    Button(action: onTogglePin) {
                        Image(systemName: live.pinned ? "pin.fill" : "pin")
                            .foregroundStyle(.white)
                    }
                    .buttonStyle(RoundGlassButtonStyle())
                    .disabled(adminBusy)
                }
            }
            .padding(8)
            .opacity(chromeShown ? 1 : 0)
        }
    }

    /// 大封面图：优先用跟卡片同一张封面图，放大过程不换图不闪；
    /// 卡片封面是视频时才用预览图。跟卡片封面同位匹配。
    @ViewBuilder
    private var heroCoverImage: some View {
        let image = Group {
            if !live.thumbnailURL.isEmpty, !Self.isVideoPath(live.thumbnailURL) {
                CachedCoverImage(urlString: live.thumbnailURL)
            } else if !live.previewURL.isEmpty, isImagePath(live.previewURL) {
                CachedCoverImage(urlString: live.previewURL)
            } else if let url = coverVideoURL {
                // 没选封面照片时，拿预览视频第一帧当封面显示，不留空图。
                InlineVideoCover(url: url, autoPlay: false)
            } else {
                RoundedRectangle(cornerRadius: 20)
                    .fill(.quaternary)
                    .overlay { Image(systemName: "photo").foregroundStyle(.secondary) }
            }
        }
        if let heroNamespace {
            image.matchedGeometryEffect(id: heroID, in: heroNamespace)
        } else {
            image
        }
    }

    /// 管理区按钮：液态玻璃胶囊，白字，跟下载条同款。
    private func adminButton(_ label: String, action: @escaping () -> Void) -> some View {
        Button(label, action: action)
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 12)
            .modifier(LiquidGlassBar(interactive: false))
            .buttonStyle(PressBounceButtonStyle())
            .disabled(adminBusy)
    }

    /// 分享壁纸（管理员）：把这张的 .tendies 包下下来（已下好的直接拿缓存），
    /// 写进临时文件调系统分享单。对方收到文件点开、选壁纸匣，就直接进安装页。
    private func shareWallpaper() {
        guard !sharing else { return }
        Task {
            sharing = true
            defer { sharing = false }
            var data: Data?
            if store.isDownloaded(live),
               let cached = try? Data(contentsOf: store.localURL(for: live)) {
                data = cached
            } else {
                data = await store.download(live)
            }
            guard let data else {
                adminMessage = "分享失败：壁纸包没下下来。"
                adminMessageIsError = true
                return
            }
            let base = live.title
                .replacingOccurrences(of: "/", with: "-")
                .replacingOccurrences(of: "\\", with: "-")
                .replacingOccurrences(of: ":", with: "-")
            let fileName = (base.isEmpty ? live.id : base) + ".tendies"
            let url = FileManager.default.temporaryDirectory.appendingPathComponent(fileName)
            do {
                try data.write(to: url, options: .atomic)
                shareFileURL = url
            } catch {
                adminMessage = "分享失败：\(error.localizedDescription)"
                adminMessageIsError = true
            }
        }
    }

    /// 封面视频：封面地址本身是视频就用它；否则预览是视频的也直接拿预览当封面播。
    private var coverVideoURL: URL? {
        if Self.isVideoPath(live.thumbnailURL) {
            return MirrorRoutes.mirrorURLs(for: live.thumbnailURL).first
        }
        if !live.previewURL.isEmpty, Self.isVideoPath(live.previewURL) {
            return MirrorRoutes.mirrorURLs(for: live.previewURL).first
        }
        return nil
    }

    /// 封面地址指到视频文件（.mp4/.mov）时，卡片直接播视频当封面。
    static func isVideoPath(_ path: String) -> Bool {
        ["mp4", "mov", "m4v"].contains((path as NSString).pathExtension.lowercased())
    }
}

// MARK: - 封面点按播放

/// 详情大封面点按播放：点一下播预览视频，再点暂停，播完自动回头重播。
/// 上滑跟手已去掉（哥哥 2026-12-29 定没用）。右下截图钮截当前帧存相册保留。
private struct CoverTapPlayView: View {
    let videoURL: URL
    @State private var player: AVPlayer?
    @State private var duration: Double = 0
    @State private var ready = false
    @State private var playing = false
    @State private var toast = ""
    @State private var saving = false
    @State private var silentHeld = false
    @State private var endObserver: NSObjectProtocol?

    var body: some View {
        ZStack {
            if let player, ready {
                LockPreviewPlayerLayer(player: player)
            }
            Color.clear
                .contentShape(Rectangle())
                .onTapGesture { togglePlay() }
            if !playing {
                Image(systemName: "play.fill")
                    .font(.system(size: 22, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 56, height: 56)
                    .background(.black.opacity(0.42), in: Circle())
                    .overlay(Circle().stroke(.white.opacity(0.35), lineWidth: 1))
                    .allowsHitTesting(false)
            }
            VStack {
                Spacer()
                HStack {
                    Spacer()
                    Button {
                        Task { await saveScreenshot() }
                    } label: {
                        Image(systemName: "camera")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.white)
                            .frame(width: 34, height: 34)
                            .background(.black.opacity(0.38), in: Circle())
                            .overlay(Circle().stroke(.white.opacity(0.28), lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                    .disabled(saving || !ready)
                    .opacity(saving || !ready ? 0.4 : 1)
                    .accessibilityLabel("截图存相册")
                }
            }
            .padding(10)
            if !toast.isEmpty {
                VStack {
                    Spacer()
                    Text(toast)
                        .font(.caption.weight(.semibold)).foregroundStyle(.white)
                        .padding(.horizontal, 12).padding(.vertical, 7)
                        .background(.black.opacity(0.65), in: Capsule())
                        .padding(.bottom, 44)
                }
                .allowsHitTesting(false)
                .transition(.opacity)
            }
        }
        .task { await setupPlayer() }
        .onDisappear {
            player?.pause()
            player?.replaceCurrentItem(with: nil)
            player = nil
            playing = false
            if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
            endObserver = nil
            if silentHeld {
                silentHeld = false
                AudioSessionCoordinator.endSilentVideo()
            }
        }
        .onReceive(NotificationCenter.default.publisher(
            for: UIApplication.willResignActiveNotification)) { _ in
            if playing {
                player?.pause()
                playing = false
                if silentHeld {
                    silentHeld = false
                    AudioSessionCoordinator.endSilentVideo()
                }
            }
        }
        .accessibilityLabel(playing ? "暂停预览" : "播放预览")
    }

    private func togglePlay() {
        guard let player, ready else { return }
        if playing {
            player.pause()
            playing = false
            if silentHeld {
                silentHeld = false
                AudioSessionCoordinator.endSilentVideo()
            }
        } else {
            if duration > 0, player.currentTime().seconds >= duration - 0.1 {
                player.seek(to: .zero)
            }
            if !silentHeld {
                silentHeld = true
                AudioSessionCoordinator.beginSilentVideo()
            }
            player.play()
            playing = true
        }
    }

    private func setupPlayer() async {
        var urls = [videoURL]
        if let fallback = CatalogStore.rawGitHubURL(from: videoURL.absoluteString),
           fallback != videoURL {
            urls.append(fallback)
        }
        for url in urls {
            if Task.isCancelled { return }
            let local = await Self.cachedVideoFile(for: url)
            if Task.isCancelled { return }
            let asset = catalogVideoAsset(local ?? url)
            let loaded = try? await asset.load(.duration)
            let seconds = loaded?.seconds ?? 0
            guard seconds.isFinite, seconds > 0.3 else { continue }
            let playItem = AVPlayerItem(asset: asset)
            await AudioSessionCoordinator.prepareSilentItem(playItem)
            if Task.isCancelled { return }
            let p = AVPlayer(playerItem: playItem)
            p.isMuted = true
            p.actionAtItemEnd = .pause
            player = p
            duration = seconds
            ready = true
            endObserver = NotificationCenter.default.addObserver(
                forName: .AVPlayerItemDidPlayToEndTime,
                object: p.currentItem, queue: .main) { _ in
                Task { @MainActor in
                    playing = false
                    if silentHeld {
                        silentHeld = false
                        AudioSessionCoordinator.endSilentVideo()
                    }
                }
            }
            return
        }
    }

    /// 预览视频先下到本地缓存，点播放不卡在远程加载。
    /// 缓存名用地址 SHA256（hashValue 每次启动都变、永远不命中）；
    /// 下载直落文件不进内存，查状态码防错误页毒缓存，带令牌头，
    /// 总量封顶 200MB 按修改时间删旧。
    private static func cachedVideoFile(for url: URL) async -> URL? {
        let dir = FileManager.default.urls(for: .cachesDirectory,
                                           in: .userDomainMask).first?
            .appendingPathComponent("cover-preview", isDirectory: true)
        guard let dir else { return nil }
        try? FileManager.default.createDirectory(at: dir,
                                                 withIntermediateDirectories: true)
        let digest = SHA256.hash(data: Data(url.absoluteString.utf8))
            .map { String(format: "%02x", $0) }.joined()
        let file = dir.appendingPathComponent(digest + "-" + url.lastPathComponent)
        if FileManager.default.fileExists(atPath: file.path) { return file }
        var request = URLRequest(url: url)
        request.timeoutInterval = 60
        CatalogAuth.apply(to: &request)
        guard let (tmp, response) = try? await URLSession.shared.download(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let size = (try? FileManager.default.attributesOfItem(atPath: tmp.path))?[.size] as? NSNumber,
              size.intValue > 10_000 else { return nil }
        do {
            try FileManager.default.moveItem(at: tmp, to: file)
        } catch { return nil }
        enforcePreviewCacheLimit(dir: dir)
        return file
    }

    private static func enforcePreviewCacheLimit(dir: URL) {
        let limit = 200 * 1024 * 1024
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: dir, includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey])
        else { return }
        var entries: [(URL, Int, Date)] = files.compactMap { f in
            guard let values = try? f.resourceValues(
                forKeys: [.fileSizeKey, .contentModificationDateKey]) else { return nil }
            return (f, values.fileSize ?? 0, values.contentModificationDate ?? .distantPast)
        }
        var total = entries.reduce(0) { $0 + $1.1 }
        entries.sort { $0.2 < $1.2 }
        for entry in entries where total > limit {
            try? FileManager.default.removeItem(at: entry.0)
            total -= entry.1
        }
    }

    private func saveScreenshot() async {
        guard !saving, duration > 0 else { return }
        saving = true
        defer { saving = false }
        let seconds = player?.currentTime().seconds ?? 0
        var image = await currentFrameImage(url: videoURL, seconds: seconds)
        if image == nil,
           let fallback = CatalogStore.rawGitHubURL(from: videoURL.absoluteString) {
            image = await currentFrameImage(url: fallback, seconds: seconds)
        }
        guard let image else {
            showToast("截图失败：画面还没加载出来")
            return
        }
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else {
            showToast("截图失败：没给存相册的权限，去设置里打开")
            return
        }
        do {
            try await PHPhotoLibrary.shared().performChanges {
                PHAssetChangeRequest.creationRequestForAsset(from: image)
            }
            showToast("截图已存到相册")
        } catch {
            showToast("截图失败：\(error.localizedDescription)")
        }
    }

    private func currentFrameImage(url: URL, seconds: Double) async -> UIImage? {
        let asset = catalogVideoAsset(url)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 1320, height: 2868)
        generator.requestedTimeToleranceBefore = CMTime(seconds: 0.25, preferredTimescale: 600)
        generator.requestedTimeToleranceAfter = CMTime(seconds: 0.25, preferredTimescale: 600)
        let time = CMTime(seconds: max(seconds, 0), preferredTimescale: 600)
        guard let cg = try? await generator.image(at: time).image else { return nil }
        return UIImage(cgImage: cg)
    }

    private func showToast(_ text: String) {
        withAnimation(.easeOut(duration: 0.2)) { toast = text }
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 2_200_000_000)
            withAnimation(.easeOut(duration: 0.25)) { toast = "" }
        }
    }
}

/// 预览视频画面层：铺满容器、裁切填满，跟卡片视频封面同款显示方式。
private struct LockPreviewPlayerLayer: UIViewRepresentable {
    let player: AVPlayer

    func makeUIView(context: Context) -> InlineVideoCover.PlayerContainerView {
        let view = InlineVideoCover.PlayerContainerView()
        let layer = AVPlayerLayer(player: player)
        layer.videoGravity = .resizeAspectFill
        view.layer.addSublayer(layer)
        view.playerLayer = layer
        return view
    }

    func updateUIView(_ uiView: InlineVideoCover.PlayerContainerView, context: Context) {
        uiView.playerLayer?.player = player
        uiView.setNeedsLayout()
    }
}

// MARK: - 换壁纸（管理员）

/// 给已有壁纸换壁纸包：选一个新 .tendies 包传到仓库，覆盖同名包文件；
/// 目录里的名字、标签、预览都不变，不用推表。
/// 只有登入的管理员能打开（入口在详情页管理区）；推表靠本机钥匙串里的 GitHub 钥匙。
private struct ReplacePackageView: View {
    @ObservedObject var store: CatalogStore
    @EnvironmentObject private var accountStore: AccountStore
    @Environment(\.dismiss) private var dismiss
    let item: CatalogItem
    let onDone: () -> Void

    @State private var showingPicker = false
    @State private var packageName = ""
    @State private var packageData: Data?
    @State private var message = ""
    @State private var errorDetail = ""
    @State private var copiedError = false
    @State private var busy = false
    @State private var uploadProgress: Double?

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 12) {
                Text("给「\(item.title)」换壁纸包")
                    .font(.headline)
                Text("选一个新 .tendies 包传上去，覆盖这张原来的包文件；目录里的名字、标签、预览都不变。")
                    .font(.caption).foregroundStyle(.secondary)
                Button(packageData == nil ? "选 .tendies 文件" : "已选：\(packageName)") {
                    showingPicker = true
                }
                .buttonStyle(.bordered)
                .disabled(busy)
                if busy {
                    ProgressView()
                    if let uploadProgress {
                        ProgressView(value: uploadProgress)
                            .progressViewStyle(.linear)
                        Text("正在上传 \(Int((uploadProgress * 100).rounded()))%，大文件传得慢是正常的")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                if !message.isEmpty {
                    Text(message).font(.caption).foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                    if !errorDetail.isEmpty {
                        Text(errorDetail)
                            .font(.caption2)
                            .monospaced()
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                        Button(copiedError ? "已复制，去聊天里粘贴给灵光" : "复制错误代码") {
                            UIPasteboard.general.string = errorDetail
                            copiedError = true
                        }
                        .font(.caption)
                        .buttonStyle(.bordered)
                    }
                }
                Button("换壁纸包") { Task { await replace() } }
                    .buttonStyle(.borderedProminent)
                    .disabled(busy || packageData == nil)
                Text("构建 \(AppBuild.tag)")
                    .font(.caption2).foregroundStyle(.secondary)
                Spacer()
            }
            .padding()
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(AppBackgroundView())
            .navigationTitle("换壁纸")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
            }
            // 不用 SwiftUI fileImporter：部分系统版本上它会把自定义后缀整排置灰点不动。
            // 改用 UIDocumentPicker（asCopy 取副本，免安全域处理），public.item 收一切文件。
            .sheet(isPresented: $showingPicker) {
                DocumentPicker(contentTypes: [.item]) { url in
                    guard let data = try? Data(contentsOf: url) else {
                        fail("没读到文件，重新选一次。", code: "E-401 换壁纸-无内容")
                        return
                    }
                    // 后缀不限死：.tendies 直接收；其他后缀按内容认（ZYLOVEv1 魔数或标准 zip 都算）。
                    let looksLikeZip = data.count > 4 && data[data.startIndex] == 0x50 && data[data.startIndex + 1] == 0x4B
                    let looksLikeTendies = url.pathExtension.lowercased() == "tendies"
                        || ZyLoveCrypto.isZyLove(data)
                        || looksLikeZip
                    guard looksLikeTendies else {
                        fail("这个文件认不出是壁纸包，重新选一次。", code: "E-402 换壁纸-内容不识别")
                        return
                    }
                    packageName = url.deletingPathExtension().lastPathComponent
                    packageData = data
                    message = ""
                    errorDetail = ""
                }
            }
        }
    }

    /// 换壁纸包流程：按原来包的文件名传上去覆盖（同名覆盖不用推表）。
    @MainActor
    private func replace() async {
        guard let token = accountStore.loadToken() else {
            fail("先在管理员页保存 GitHub 钥匙。", code: "E-403 换壁纸-缺少钥匙")
            return
        }
        guard let packageData else { return }
        busy = true
        defer { busy = false; uploadProgress = nil }
        do {
            let fileName = (item.packageURL as NSString).lastPathComponent
            try await store.uploadWallpaperFile(name: fileName, data: packageData, token: token,
                                                progress: { value in Task { @MainActor in uploadProgress = value } })
            onDone()
            dismiss()
        } catch {
            fail("没换上去，请点“复制错误代码”发给灵光。", code: "E-404 换壁纸-上传失败", detail: String(describing: error))
        }
    }

    /// 统一报错：正文说人话，附上错误代码和原始细节，方便一键复制发回给灵光。
    private func fail(_ text: String, code: String, detail: String = "") {
        message = text
        errorDetail = detail.isEmpty ? code : "\(code) | \(detail)"
        copiedError = false
    }
}

// MARK: - 换名字（管理员）

/// 给已有壁纸换标题：改完推表，详情页上的名字立刻跟着变。
/// 只有登入的管理员能打开（入口在详情页管理区）；推表靠本机钥匙串里的 GitHub 钥匙。
private struct RenameView: View {
    @ObservedObject var store: CatalogStore
    @EnvironmentObject private var accountStore: AccountStore
    @Environment(\.dismiss) private var dismiss
    let item: CatalogItem
    let onDone: () -> Void

    @State private var title = ""
    @State private var message = ""
    @State private var errorDetail = ""
    @State private var copiedError = false
    @State private var busy = false

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 12) {
                Text("给「\(item.title)」换名字")
                    .font(.headline)
                TextField("新名字", text: $title)
                    .textFieldStyle(.roundedBorder)
                if !message.isEmpty {
                    Text(message).font(.caption).foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                    if !errorDetail.isEmpty {
                        Text(errorDetail)
                            .font(.caption2)
                            .monospaced()
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                        Button(copiedError ? "已复制，去聊天里粘贴给灵光" : "复制错误代码") {
                            UIPasteboard.general.string = errorDetail
                            copiedError = true
                        }
                        .font(.caption)
                        .buttonStyle(.bordered)
                    }
                }
                Button("保存名字") { Task { await save() } }
                    .buttonStyle(.borderedProminent)
                    .disabled(busy || title.trimmingCharacters(in: .whitespaces).isEmpty
                              || title.trimmingCharacters(in: .whitespaces) == item.title)
                Text("构建 \(AppBuild.tag)")
                    .font(.caption2).foregroundStyle(.secondary)
                Spacer()
            }
            .padding()
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(AppBackgroundView())
            .navigationTitle("换名字")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
            }
            .onAppear {
                if title.isEmpty { title = item.title }
            }
        }
    }

    /// 换名字流程：拼一张新卡（只改标题）→ 推表。
    @MainActor
    private func save() async {
        guard let token = accountStore.loadToken() else {
            fail("先在管理员页保存 GitHub 钥匙。", code: "E-411 换名字-缺少钥匙")
            return
        }
        let newTitle = title.trimmingCharacters(in: .whitespaces)
        guard !newTitle.isEmpty else { return }
        busy = true
        defer { busy = false }
        let live = store.items.first { $0.id == item.id } ?? item
        let updated = CatalogItem(
            id: live.id, title: newTitle, tags: live.tags,
            thumbnailURL: live.thumbnailURL, previewURL: live.previewURL,
            packageURL: live.packageURL, pinned: live.pinned, downloads: live.downloads, device: live.device, uuid: live.uuid, createdAt: live.createdAt, package2URL: live.package2URL, enc2: live.enc2, keyVersion: live.keyVersion)
        let newItems = store.items.map { $0.id == item.id ? updated : $0 }
        do {
            try await store.pushCatalog(newItems, token: token)
            onDone()
            dismiss()
        } catch {
            fail("没推上去，请点“复制错误代码”发给灵光。", code: "E-412 换名字-推表失败", detail: String(describing: error))
        }
    }

    /// 统一报错：正文说人话，附上错误代码和原始细节，方便一键复制发回给灵光。
    private func fail(_ text: String, code: String, detail: String = "") {
        message = text
        errorDetail = detail.isEmpty ? code : "\(code) | \(detail)"
        copiedError = false
    }
}

// MARK: - 换标签（管理员）

/// 给已有壁纸换标签：逗号或顿号隔开，改完推表。
/// 只有登入的管理员能打开（入口在详情页管理区）；推表靠本机钥匙串里的 GitHub 钥匙。
private struct RetagView: View {
    @ObservedObject var store: CatalogStore
    @EnvironmentObject private var accountStore: AccountStore
    @Environment(\.dismiss) private var dismiss
    let item: CatalogItem
    let onDone: () -> Void

    @State private var tagsText = ""
    @State private var message = ""
    @State private var errorDetail = ""
    @State private var copiedError = false
    @State private var busy = false

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 12) {
                Text("给「\(item.title)」换标签")
                    .font(.headline)
                TextField("标签（逗号或顿号分隔）", text: $tagsText)
                    .textFieldStyle(.roundedBorder)
                if !message.isEmpty {
                    Text(message).font(.caption).foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                    if !errorDetail.isEmpty {
                        Text(errorDetail)
                            .font(.caption2)
                            .monospaced()
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                        Button(copiedError ? "已复制，去聊天里粘贴给灵光" : "复制错误代码") {
                            UIPasteboard.general.string = errorDetail
                            copiedError = true
                        }
                        .font(.caption)
                        .buttonStyle(.bordered)
                    }
                }
                Button("保存标签") { Task { await save() } }
                    .buttonStyle(.borderedProminent)
                    .disabled(busy || parsedTags.isEmpty)
                Text("构建 \(AppBuild.tag)")
                    .font(.caption2).foregroundStyle(.secondary)
                Spacer()
            }
            .padding()
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(AppBackgroundView())
            .navigationTitle("换标签")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
            }
            .onAppear {
                if tagsText.isEmpty { tagsText = item.tags.joined(separator: "，") }
            }
        }
    }

    /// 输入框里的标签：逗号/顿号隔开，去掉空格和空项；一个不剩就默认“动漫”。
    private var parsedTags: [String] {
        let parsed = tagsText
            .components(separatedBy: CharacterSet(charactersIn: ",，、"))
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        return parsed.isEmpty ? ["动漫"] : parsed
    }

    /// 换标签流程：拼一张新卡（只改标签）→ 推表。
    @MainActor
    private func save() async {
        guard let token = accountStore.loadToken() else {
            fail("先在管理员页保存 GitHub 钥匙。", code: "E-421 换标签-缺少钥匙")
            return
        }
        busy = true
        defer { busy = false }
        let live = store.items.first { $0.id == item.id } ?? item
        let updated = CatalogItem(
            id: live.id, title: live.title, tags: parsedTags,
            thumbnailURL: live.thumbnailURL, previewURL: live.previewURL,
            packageURL: live.packageURL, pinned: live.pinned, downloads: live.downloads, device: live.device, uuid: live.uuid, createdAt: live.createdAt, package2URL: live.package2URL, enc2: live.enc2, keyVersion: live.keyVersion)
        let newItems = store.items.map { $0.id == item.id ? updated : $0 }
        do {
            try await store.pushCatalog(newItems, token: token)
            onDone()
            dismiss()
        } catch {
            fail("没推上去，请点“复制错误代码”发给灵光。", code: "E-422 换标签-推表失败", detail: String(describing: error))
        }
    }

    /// 统一报错：正文说人话，附上错误代码和原始细节，方便一键复制发回给灵光。
    private func fail(_ text: String, code: String, detail: String = "") {
        message = text
        errorDetail = detail.isEmpty ? code : "\(code) | \(detail)"
        copiedError = false
    }
}

/// 系统分享单：把文件发出去（微信、隔空投送、存文件都行）。
/// iPad 上分享单是浮层，没给锚点会闪退，这里锚到主窗口中间。
private struct ShareSheet: UIViewControllerRepresentable {
    let activityItems: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        let controller = UIActivityViewController(activityItems: activityItems, applicationActivities: nil)
        if let popover = controller.popoverPresentationController {
            let keyWindow = UIApplication.shared.connectedScenes
                .compactMap { scene in scene as? UIWindowScene }
                .flatMap { scene in scene.windows }
                .first { window in window.isKeyWindow }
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

// MARK: - 批量导入（管理员）

/// 批量导入里的一张包：ZIP 里扫出来的一个 .tendies。
private struct BatchImportItem: Identifiable {
    let id = UUID()
    /// ZIP 里的文件名（去后缀），上传时当 id 用。
    let fileName: String
    /// 显示名：点名字能改，上传时当标题用。
    var displayName: String
    let data: Data
    var descriptorUUID: String?
    /// 封面小图：锁屏全貌，行里后台生成。
    var thumbData: Data?
    /// 预览视频：点“加视频”选，上传前压到 1-2M 码率。
    var videoData: Data?
    var status: BatchImportStatus = .pending
}

/// 批量导入里一张包的状态。
private enum BatchImportStatus: Equatable {
    case pending
    case uploading
    case done
    case skipped(String)
    case failed(String)
    /// 还能不能传：没传过的、失败的都能再传（失败的修好问题后重试）；
    /// 已传完的、已在目录里跳过的，不再传。
    var isRetryable: Bool {
        switch self {
        case .pending, .failed: return true
        case .uploading, .done, .skipped: return false
        }
    }
}

/// 管理页批量导入：选一个 ZIP（里面装很多 .tendies 包），一次全导进来，
/// 每张可改名、可加预览视频，最后“一键上传”把所有包+视频传到目录仓库并更新 catalog.json。
/// 只有管理员能进（入口在管理页，管理员登录后才显示）。
/// 性能：列表只渲染看得见的行，封面后台生成；解包+检查后台做、显示进度；
/// 上传后台一个一个传、每张显示进度，界面不冻住。
struct BatchImportView: View {
    @EnvironmentObject private var accountStore: AccountStore
    @Environment(\.dismiss) private var dismiss
    @StateObject private var store = CatalogStore()

    @State private var items: [BatchImportItem] = []
    /// 壁纸给哪个设备：iphone 或 ipad，整批通用；选 ipad 的进 iPad 页。
    @State private var device = "iphone"
    /// 标签：整批通用，逗号或顿号分隔。
    @State private var tags = "动漫"
    @State private var pickingZIP = false
    @State private var scanning = false
    @State private var scanNote = ""
    @State private var uploading = false
    @State private var currentUpload = ""
    @State private var uploadProgress: Double?
    @State private var uploadSummary = ""
    @State private var message = ""
    // 加视频：一次只给一张包选，记下目标行再弹相册。
    @State private var videoItem: PhotosPickerItem?
    @State private var videoPickVersion = 0
    @State private var videoTargetID: UUID?
    @State private var showingVideoPicker = false

    private var busy: Bool { scanning || uploading }
    private var retryableCount: Int { items.filter { $0.status.isRetryable }.count }

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 12) {
                Picker("给哪个设备", selection: $device) {
                    Text("iPhone").tag("iphone")
                    Text("iPad").tag("ipad")
                }
                .pickerStyle(.segmented)
                .disabled(busy)
                TextField("标签（逗号或顿号分隔，整批通用）", text: $tags)
                    .textFieldStyle(.roundedBorder)
                    .disabled(busy)
                if items.isEmpty {
                    Button(scanning ? "正在解包…" : "选 ZIP 文件") { pickingZIP = true }
                        .buttonStyle(.borderedProminent)
                        .disabled(busy)
                    Text("选一个 ZIP，里面装很多 .tendies 包，一次全导进来。")
                        .font(.caption).foregroundStyle(.secondary)
                } else {
                    HStack {
                        Text(scanNote).font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        Button("换一个 ZIP") { pickingZIP = true }
                            .buttonStyle(.bordered)
                            .disabled(busy)
                    }
                }
                if scanning {
                    ProgressView()
                }
                // 列表只渲染看得见的行（LazyVStack），封面每行后台生成。
                ScrollView {
                    LazyVStack(spacing: 10) {
                        ForEach($items) { $item in
                            BatchImportRow(item: $item, onAddVideo: {
                                videoTargetID = item.id
                                showingVideoPicker = true
                            })
                            .disabled(busy)
                        }
                    }
                }
                if uploading {
                    if !currentUpload.isEmpty {
                        Text(currentUpload).font(.caption).foregroundStyle(.secondary)
                    }
                    if let uploadProgress {
                        ProgressView(value: uploadProgress).progressViewStyle(.linear)
                    } else {
                        ProgressView()
                    }
                }
                if !uploadSummary.isEmpty {
                    Text(uploadSummary).font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if !message.isEmpty {
                    Text(message).font(.caption).foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Button("一键上传（\(retryableCount) 张）") { Task { await uploadAll() } }
                    .buttonStyle(.borderedProminent)
                    .disabled(busy || items.isEmpty || retryableCount == 0)
                Spacer()
            }
            .padding()
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(AppBackgroundView())
            .navigationTitle("批量导入壁纸包")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
            }
            .sheet(isPresented: $pickingZIP) {
                DocumentPicker(contentTypes: [.zip]) { url in
                    pickingZIP = false
                    guard let data = try? Data(contentsOf: url) else {
                        message = "没读到文件，重新选一次。"
                        return
                    }
                    message = ""
                    uploadSummary = ""
                    scanZIP(data)
                }
            }
            .photosPicker(isPresented: $showingVideoPicker, selection: Binding(
                get: { videoItem },
                set: { newValue in
                    videoItem = newValue
                    if newValue != nil { videoPickVersion += 1 }
                }
            ), matching: .videos)
            .task(id: videoPickVersion) {
                guard let item = videoItem, let target = videoTargetID else { return }
                do {
                    let data = try await AddWallpaperView.loadVideoData(from: item)
                    if let idx = items.firstIndex(where: { $0.id == target }) {
                        items[idx].videoData = data
                    }
                } catch {
                    message = "视频没读到，重新选一次。"
                }
                videoItem = nil
                videoTargetID = nil
            }
            .task {
                // 拉一次目录表：去重（按描述符 UUID）要用到。
                await store.fetch()
            }
        }
    }

    /// 解 ZIP：列出里面的 .tendies，一个一个读出来放进列表；
    /// 解包+检查在后台做，读完一张显示一张，界面不卡。
    private func scanZIP(_ zipData: Data) {
        scanning = true
        scanNote = "正在解包…"
        items = []
        Task.detached {
            let zip = ZipFoundationAdapter()
            guard let entries = try? zip.listEntries(in: zipData) else {
                await MainActor.run {
                    self.scanning = false
                    self.message = "这个 ZIP 打不开，重新选一次。"
                }
                return
            }
            let tendiesEntries = entries.filter {
                ($0 as NSString).pathExtension.lowercased() == "tendies"
            }
            var found: [BatchImportItem] = []
            for (index, path) in tendiesEntries.enumerated() {
                guard let data = try? zip.readEntry(path, in: zipData) else { continue }
                let baseName = ((path as NSString).lastPathComponent as NSString).deletingPathExtension
                let uuid = (try? TendiesPackage.inspect(data, zip: zip))?.descriptorUUID
                found.append(BatchImportItem(fileName: baseName, displayName: baseName,
                                            data: data, descriptorUUID: uuid))
                let note = "正在检查 \(index + 1)/\(tendiesEntries.count)…"
                let snapshot = found
                await MainActor.run {
                    self.items = snapshot
                    self.scanNote = note
                }
            }
            await MainActor.run {
                self.scanning = false
                self.scanNote = "共扫到 \(found.count) 个壁纸包。"
            }
        }
    }

    /// 一键上传：后台一个一个传、每张显示进度；传完一次推表。
    /// 包超过 20M 自动压小（无损，只压 PNG 图）；视频压到 1-2M 码率。
    @MainActor
    private func uploadAll() async {
        guard let token = accountStore.loadToken() else {
            message = "先在管理员页保存 GitHub 钥匙。"
            return
        }
        let pending = items.indices.filter { items[$0].status.isRetryable }
        guard !pending.isEmpty else {
            message = "没有待上传的包了。"
            return
        }
        uploading = true
        defer { uploading = false; currentUpload = ""; uploadProgress = nil }
        var newItems: [CatalogItem] = []
        var doneCount = 0, skippedCount = 0, failedCount = 0
        let total = pending.count
        for (n, index) in pending.enumerated() {
            let item = items[index]
            currentUpload = "正在传第 \(n + 1)/\(total) 张：\(item.displayName)"
            uploadProgress = nil
            // iPad 尺寸检查：iPhone 细长的包不让传到 iPad 页（画布读不到时不拦）。
            if device == "ipad" {
                let canvas = await Task.detached { PackageCanvas.size(of: item.data) }.value
                if let canvas, PackageCanvas.isIPhoneTall(canvas) {
                    items[index].status = .failed("这是 iPhone 尺寸，不能传到 iPad 页")
                    failedCount += 1
                    continue
                }
            }
            // 去重：目录里已有同样 UUID 的就跳过（共用/占位 UUID 除外）。
            if let uuid = item.descriptorUUID, !isSharedPlaceholderDescriptorUUID(uuid),
               store.item(withUUID: uuid) != nil {
                items[index].status = .skipped("目录里已有这张，跳过")
                skippedCount += 1
                continue
            }
            items[index].status = .uploading
            do {
                // 包太大自动压小（后台做，PNG 重压可能花几秒）。
                let (uploadData, _) = await Task.detached {
                    PackageCompressor.compressIfOversized(item.data)
                }.value
                // 视频压到 1-2M 码率；压不动就用原视频。
                var uploadVideo = item.videoData
                if let video = item.videoData,
                   let compressed = await VideoCompressor.compressToPreview(video) {
                    uploadVideo = compressed
                }
                // 文件名：同名加后缀，避免覆盖。
                let baseID = CatalogStore.safeID(from: item.fileName)
                let id = uniqueID(baseID, existing: newItems)
                try await store.uploadWallpaperFile(name: "\(id).tendies", data: uploadData, token: token,
                                                    progress: { value in Task { @MainActor in uploadProgress = value } })
                var thumbnailURL = ""
                var previewURL = ""
                if let video = uploadVideo {
                    // 预览视频每次用唯一新名，免得撞缓存。
                    let videoName = CatalogStore.previewVideoName(for: id)
                    try await store.uploadWallpaperFile(name: videoName, data: video, token: token,
                                                        progress: { value in Task { @MainActor in uploadProgress = value } })
                    previewURL = CatalogStore.wallpapersRawBase + videoName
                    thumbnailURL = previewURL
                } else {
                    // 没视频：用行里生成的封面图，没有就现抠一张。
                    var thumb = item.thumbData
                    if thumb == nil {
                        thumb = await Task.detached { ImportThumbnailMaker.make(from: item.data) }.value
                    }
                    if let thumb {
                        try await store.uploadWallpaperFile(name: "\(id)-thumb.jpg", data: thumb, token: token,
                                                            progress: { value in Task { @MainActor in uploadProgress = value } })
                        thumbnailURL = CatalogStore.wallpapersRawBase + "\(id)-thumb.jpg"
                    }
                }
                let parsedTags = tags.components(separatedBy: CharacterSet(charactersIn: ",，、"))
                    .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
                let finalTags = parsedTags.isEmpty ? ["动漫"] : parsedTags
                let title = item.displayName.trimmingCharacters(in: .whitespaces)
                newItems.append(CatalogItem(
                    id: id, title: title.isEmpty ? item.fileName : title, tags: finalTags,
                    thumbnailURL: thumbnailURL, previewURL: previewURL,
                    packageURL: CatalogStore.wallpapersRawBase + "\(id).tendies",
                    pinned: false, downloads: 0, device: device, uuid: item.descriptorUUID,
                    createdAt: Date().timeIntervalSince1970))
                items[index].status = .done
                doneCount += 1
            } catch {
                items[index].status = .failed("没推上去：\(error.localizedDescription)")
                failedCount += 1
            }
        }
        // 一次推表：新传的放第一个非置顶位置。
        if !newItems.isEmpty {
            var updated = store.items
            let insertAt = updated.firstIndex(where: { !$0.pinned }) ?? updated.endIndex
            updated.insert(contentsOf: newItems, at: insertAt)
            do {
                try await store.pushCatalog(updated, token: token)
            } catch {
                message = "文件传上去了，但目录表没推上去：\(error.localizedDescription)"
                return
            }
        }
        uploadSummary = "传完：成功 \(doneCount) 张，跳过 \(skippedCount) 张，失败 \(failedCount) 张。"
    }

    /// 文件名去重：目录里已有同名 id、或本批里已用过，就加 -2、-3 后缀。
    private func uniqueID(_ base: String, existing: [CatalogItem]) -> String {
        var id = base
        var n = 2
        while store.items.contains(where: { $0.id == id })
                || existing.contains(where: { $0.id == id }) {
            id = "\(base)-\(n)"
            n += 1
        }
        return id
    }
}

/// 批量导入里的一行：封面、名字（点名字能改）、大小、“加视频”按钮。
private struct BatchImportRow: View {
    @Binding var item: BatchImportItem
    let onAddVideo: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            // 封面：锁屏全貌小图，后台生成。
            Group {
                if let thumbData = item.thumbData, let image = UIImage(data: thumbData) {
                    Image(uiImage: image).resizable().scaledToFill()
                } else {
                    RoundedRectangle(cornerRadius: 10)
                        .fill(.quaternary)
                        .overlay { Image(systemName: "photo").foregroundStyle(.secondary) }
                }
            }
            .frame(width: 44, height: 88)
            .clipShape(RoundedRectangle(cornerRadius: 10))
            VStack(alignment: .leading, spacing: 2) {
                TextField("名字", text: $item.displayName)
                    .font(.subheadline.weight(.semibold))
                Text("\(formatMB(item.data.count)) · \(item.fileName)")
                    .font(.caption2).foregroundStyle(.secondary)
                switch item.status {
                case .pending:
                    EmptyView()
                case .uploading:
                    Text("正在上传…").font(.caption2).foregroundStyle(ThemeManager.shared.accentColor)
                case .done:
                    Text("✓ 已上传").font(.caption2).foregroundStyle(.green)
                case .skipped(let reason):
                    Text(reason).font(.caption2).foregroundStyle(.secondary)
                case .failed(let reason):
                    Text(reason).font(.caption2).foregroundStyle(.red)
                }
            }
            Spacer()
            Button(item.videoData == nil ? "加视频" : "✓ 已加视频") { onAddVideo() }
                .buttonStyle(.bordered)
                .controlSize(.small)
        }
        .padding(8)
        .polishCard(cornerRadius: 12)
        .task(id: item.id) {
            // 封面后台生成：只生成一次，生成完再显示（只渲染看得见的行，并发有限）。
            guard item.thumbData == nil else { return }
            let thumb = await Task.detached { ImportThumbnailMaker.make(from: item.data) }.value
            if let thumb { item.thumbData = thumb }
        }
    }
}


/// 群友上传壁纸页：选 .tendies 包（可再选预览视频），点分享发给管理员，
/// 管理员审核后进目录。QQ 交流群号可一键复制，去群里投稿也行。
struct SubmitWallpaperView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var theme = ThemeManager.shared
    @State private var packageURL: URL?
    @State private var packageName = ""
    @State private var title = ""
    @State private var nick = ""
    @State private var showingPicker = false
    @State private var showingPreviewPicker = false
    @State private var previewURL: URL?
    @State private var previewName = ""
    @State private var uploading = false
    @State private var message = ""
    @State private var copied = false

    /// 投稿箱地址（云端小程序把关，包存七牛，管理员带密码审核）。
    private var submitHosts: [String] { MirrorConfig.api }

    var body: some View {
        NavigationStack {
            // 背景单独铺满整屏垫最下层，表单在上边滚，键盘弹起不挤压。
            ZStack {
                AppBackgroundView()
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        // 说明卡：图标 + 一句话，不再光秃秃一行灰字。
                        HStack(alignment: .top, spacing: 12) {
                            PolishIconBadge(systemName: "square.and.arrow.up")
                            VStack(alignment: .leading, spacing: 4) {
                                Text("分享好壁纸").font(.headline)
                                Text("选好壁纸包点上传，管理员审核没问题就进目录，大家都能下。")
                                    .font(.caption).foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            Spacer()
                        }
                        .padding(14)
                        .polishCard()

                        glassField("壁纸名字", text: $title)
                        glassField("你的昵称（选填）", text: $nick)

                        pickRow(icon: "doc.badge.plus",
                                title: packageName.isEmpty ? "选壁纸包" : "已选壁纸包",
                                subtitle: packageName.isEmpty ? ".tendies 文件" : packageName,
                                picked: !packageName.isEmpty) {
                            showingPicker = true
                        }
                        pickRow(icon: "play.rectangle",
                                title: previewName.isEmpty ? "选预览视频/图" : "已选预览",
                                subtitle: previewName.isEmpty ? "没有可不填" : previewName,
                                picked: !previewName.isEmpty) {
                            showingPreviewPicker = true
                        }

                        Button {
                            Task { await upload() }
                        } label: {
                            HStack(spacing: 8) {
                                if uploading {
                                    ProgressView().tint(.white).controlSize(.small)
                                    Text("正在上传…")
                                } else {
                                    Image(systemName: "square.and.arrow.up")
                                    Text("上传投稿")
                                }
                            }
                            .font(.headline)
                            .foregroundStyle(.white)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 14)
                            .background(theme.accentGradient, in: Capsule())
                            .shadow(color: theme.accentColor.opacity(0.35), radius: 10, y: 4)
                        }
                        .buttonStyle(PolishPressStyle())
                        .disabled(packageURL == nil || uploading)
                        .opacity(packageURL == nil && !uploading ? 0.45 : 1)

                        if !message.isEmpty {
                            HStack(alignment: .top, spacing: 10) {
                                Image(systemName: message.contains("成功")
                                      ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                                    .foregroundStyle(message.contains("成功") ? .green : .orange)
                                Text(message)
                                    .font(.subheadline)
                                    .fixedSize(horizontal: false, vertical: true)
                                Spacer()
                            }
                            .padding(14)
                            .polishCard()
                        }

                        // QQ 群条：整行卡片，复制按钮是小玻璃胶囊。
                        HStack(spacing: 10) {
                            Image("QqPenguinBlue")
                                .resizable().scaledToFit()
                                .frame(width: 26, height: 26)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("QQ 交流群").font(.subheadline.weight(.semibold))
                                Text("153226955").font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button(copied ? "已复制" : "复制群号") {
                                UIPasteboard.general.string = "153226955"
                                copied = true
                                PolishHaptic.tap()
                            }
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 14).padding(.vertical, 8)
                            .background(.white.opacity(0.12), in: Capsule())
                            .overlay(Capsule().stroke(.white.opacity(0.18), lineWidth: 1))
                            .buttonStyle(PolishPressStyle())
                        }
                        .padding(14)
                        .polishCard()
                    }
                    .padding(20)
                    // iPad 上表单别拉满整屏宽，居中一列；手机上就是满宽。
                    .frame(maxWidth: 560)
                    .frame(maxWidth: .infinity)
                }
                .scrollDismissesKeyboard(.interactively)
            }
            .navigationTitle("上传壁纸")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
            }
            .sheet(isPresented: $showingPreviewPicker) {
                DocumentPicker(contentTypes: [.item]) { url in
                    previewURL = url
                    previewName = url.lastPathComponent
                }
            }
            .sheet(isPresented: $showingPicker) {
                DocumentPicker(contentTypes: [.item]) { url in
                    packageURL = url
                    packageName = url.lastPathComponent
                    if title.isEmpty {
                        title = url.deletingPathExtension().lastPathComponent
                    }
                }
            }
        }
    }

    /// 玻璃输入框：跟主题走的半透底 + 发丝边，不再是系统黑框。
    private func glassField(_ placeholder: String, text: Binding<String>) -> some View {
        TextField("", text: text,
                  prompt: Text(placeholder).foregroundStyle(.white.opacity(0.72)))
            .font(.body)
            .foregroundStyle(.white)
            .padding(.horizontal, 14).padding(.vertical, 13)
            .background(Color.black.opacity(0.22),
                        in: RoundedRectangle(cornerRadius: 14))
            .background(theme.cardBackground(for: .dark),
                        in: RoundedRectangle(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14)
                .stroke(.white.opacity(0.16), lineWidth: 1))
    }

    /// 选文件行：图标块 + 标题/文件名 + 右边箭头，选好变对勾。
    private func pickRow(icon: String, title: String, subtitle: String,
                         picked: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                PolishIconBadge(systemName: icon,
                                tint: picked ? .green : nil)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white)
                    Text(subtitle).font(.caption).foregroundStyle(.secondary)
                        .lineLimit(1).truncationMode(.middle)
                }
                Spacer()
                Image(systemName: picked ? "checkmark.circle.fill" : "chevron.right")
                    .foregroundStyle(picked ? .green : .secondary)
                    .font(.caption)
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .polishCard()
            .contentShape(RoundedRectangle(cornerRadius: 16))
        }
        .buttonStyle(PolishPressStyle())
    }

    /// 把包传到投稿箱：名字、昵称、文件一起发，成功失败都给一句话。
    private func upload() async {
        guard let packageURL, let data = try? Data(contentsOf: packageURL) else { return }
        uploading = true
        defer { uploading = false }
        let boundary = "win97-" + UUID().uuidString
        var body = Data()
        func field(_ name: String, _ value: String) {
            body.append("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(value)\r\n".data(using: .utf8)!)
        }
        field("title", title.isEmpty ? packageName : title)
        field("nick", nick.isEmpty ? "群友" : nick)
        let safePackageName = CatalogStore.safeID(from: (packageName as NSString).deletingPathExtension) + ".tendies"
        body.append("--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"\(safePackageName)\"\r\nContent-Type: application/octet-stream\r\n\r\n".data(using: .utf8)!)
        body.append(data)
        body.append("\r\n".data(using: .utf8)!)
        if let previewURL, var previewData = try? Data(contentsOf: previewURL) {
            let ext = previewURL.pathExtension.lowercased()
            var outName = CatalogStore.safeID(from: (previewName as NSString).deletingPathExtension)
                + (ext.isEmpty ? "" : ".\(ext)")
            if ["mp4", "mov", "m4v"].contains(ext) {
                if let c = await VideoCompressor.compressToPreview(previewData) {
                    previewData = c; outName = "preview.mp4"
                }
            } else if let img = UIImage(data: previewData), let c = CoverImageCompressor.compress(img) {
                previewData = c; outName = "preview.jpg"
            }
            body.append("--\(boundary)\r\nContent-Disposition: form-data; name=\"preview\"; filename=\"\(outName)\"\r\nContent-Type: application/octet-stream\r\n\r\n".data(using: .utf8)!)
            body.append(previewData)
            body.append("\r\n".data(using: .utf8)!)
        }
        body.append("--\(boundary)--\r\n".data(using: .utf8)!)
        for host in submitHosts {
            var request = URLRequest(url: URL(string: host + "/upload")!)
            request.httpMethod = "POST"
            request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
            request.timeoutInterval = 300
            do {
                let (respData, response) = try await URLSession.shared.upload(for: request, from: body)
                let text = String(data: respData, encoding: .utf8) ?? ""
                if (response as? HTTPURLResponse)?.statusCode == 200, text.contains("\"ok\":1") {
                    message = "上传成功，等管理员审核进目录。"
                } else {
                    message = "上传失败，稍后再试。\(text)"
                }
                return
            } catch {
                continue
            }
        }
        message = "上传失败，检查网络再试。"
    }
}

// MARK: - 编辑壁纸（管理员，合并页）

/// 管理员编辑一张壁纸：换名字、换标签、换视频、换壁纸包都在一页，
/// 改哪样选哪样，最后点一次保存一起生效。不选文件就是不换那样。
private struct EditWallpaperView: View {
    @ObservedObject var store: CatalogStore
    @EnvironmentObject private var accountStore: AccountStore
    @Environment(\.dismiss) private var dismiss
    let item: CatalogItem
    let onDone: () -> Void

    @State private var title = ""
    @State private var tagsText = ""
    @State private var videoItem: PhotosPickerItem?
    @State private var videoData: Data?
    @State private var videoPickVersion = 0
    @State private var coverItem: PhotosPickerItem?
    @State private var coverData: Data?
    @State private var coverPickVersion = 0
    @State private var showingPackagePicker = false
    @State private var packageName = ""
    @State private var packageData: Data?
    @State private var message = ""
    @State private var errorDetail = ""
    @State private var copiedError = false
    @State private var busy = false
    @State private var uploadProgress: Double?

    private var parsedTags: [String] {
        let parsed = tagsText
            .components(separatedBy: CharacterSet(charactersIn: ",，、"))
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        return parsed.isEmpty ? ["动漫"] : parsed
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text("名字").font(.caption).foregroundStyle(.secondary)
                    TextField("名字", text: $title).textFieldStyle(.roundedBorder)
                    Text("标签（逗号或顿号分隔）").font(.caption).foregroundStyle(.secondary)
                    TextField("标签", text: $tagsText).textFieldStyle(.roundedBorder)
                    Text("预览视频（不选就不换）").font(.caption).foregroundStyle(.secondary)
                    PhotosPicker(selection: Binding(
                        get: { videoItem },
                        set: { newValue in
                            videoItem = newValue
                            if newValue != nil { videoPickVersion += 1 }
                        }
                    ), matching: .videos) {
                        Text(videoData == nil ? (item.previewURL.isEmpty ? "加预览视频" : "换预览视频") : "已选新视频")
                            .frame(maxWidth: .infinity).padding(.vertical, 8)
                    }
                    .buttonStyle(.bordered)
                    .disabled(busy)
                    Text("封面照片（不选就不换）").font(.caption).foregroundStyle(.secondary)
                    PhotosPicker(selection: Binding(
                        get: { coverItem },
                        set: { newValue in
                            coverItem = newValue
                            if newValue != nil { coverPickVersion += 1 }
                        }
                    ), matching: .images) {
                        Text(coverData == nil ? "换封面照片" : "已选新封面")
                            .frame(maxWidth: .infinity).padding(.vertical, 8)
                    }
                    .buttonStyle(.bordered)
                    .disabled(busy)
                    Text("壁纸包（不选就不换）").font(.caption).foregroundStyle(.secondary)
                    Button(packageData == nil ? "换壁纸包（选 .tendies）" : "已选：\(packageName)") {
                        showingPackagePicker = true
                    }
                    .buttonStyle(.bordered)
                    .disabled(busy)
                    if busy {
                        ProgressView()
                        if let uploadProgress {
                            ProgressView(value: uploadProgress).progressViewStyle(.linear)
                            Text("正在上传 \(Int((uploadProgress * 100).rounded()))%")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    } else if videoItem != nil && videoData == nil {
                        HStack(spacing: 8) {
                            ProgressView()
                            Text("视频还在读取，读完就能保存。")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    if !message.isEmpty {
                        Text(message).font(.caption).foregroundStyle(.red)
                            .fixedSize(horizontal: false, vertical: true)
                        if !errorDetail.isEmpty {
                            Text(errorDetail).font(.caption2).monospaced()
                                .foregroundStyle(.secondary).textSelection(.enabled)
                                .fixedSize(horizontal: false, vertical: true)
                            Button(copiedError ? "已复制" : "复制错误代码") {
                                UIPasteboard.general.string = errorDetail
                                copiedError = true
                            }
                            .font(.caption).buttonStyle(.bordered)
                        }
                    }
                    Button("保存") { Task { await save() } }
                        .buttonStyle(.borderedProminent)
                        .frame(maxWidth: .infinity)
                        .disabled(busy || title.trimmingCharacters(in: .whitespaces).isEmpty
                                  || (videoItem != nil && videoData == nil)
                                  || (coverItem != nil && coverData == nil))
                    Text("构建 \(AppBuild.tag)").font(.caption2).foregroundStyle(.secondary)
                }
                .padding()
            }
            .background(AppBackgroundView())
            .navigationTitle("编辑壁纸")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
            }
            .onAppear {
                if title.isEmpty { title = item.title }
                if tagsText.isEmpty { tagsText = item.tags.joined(separator: "，") }
            }
            .task(id: coverPickVersion) {
                guard let pickerItem = coverItem else { return }
                if let data = try? await pickerItem.loadTransferable(type: Data.self),
                   let image = UIImage(data: data),
                   let compressed = CoverImageCompressor.compress(image) {
                    coverData = compressed
                } else {
                    coverItem = nil
                    fail("封面照片没读出来，重新选一次。", code: "E-506 编辑-封面读取失败")
                }
            }
            .task(id: videoPickVersion) {
                guard let pickerItem = videoItem else { return }
                if let url = try? await pickerItem.loadTransferable(type: URL.self),
                   let data = try? Data(contentsOf: url) {
                    videoData = data
                } else if let data = try? await pickerItem.loadTransferable(type: Data.self) {
                    videoData = data
                } else {
                    videoItem = nil
                    fail("视频没读出来，先在相册里点开播一遍再重新选。", code: "E-501 编辑-视频读取失败")
                }
            }
            .sheet(isPresented: $showingPackagePicker) {
                DocumentPicker(contentTypes: [.item]) { url in
                    guard let data = try? Data(contentsOf: url) else {
                        fail("没读到文件，重新选一次。", code: "E-502 编辑-包无内容")
                        return
                    }
                    let looksLikeZip = data.count > 4 && data[data.startIndex] == 0x50 && data[data.startIndex + 1] == 0x4B
                    guard url.pathExtension.lowercased() == "tendies" || ZyLoveCrypto.isZyLove(data) || looksLikeZip else {
                        fail("这个文件认不出是壁纸包，重新选一次。", code: "E-503 编辑-包不识别")
                        return
                    }
                    packageName = url.deletingPathExtension().lastPathComponent
                    packageData = data
                    message = ""
                    errorDetail = ""
                }
            }
        }
    }

    /// 一次保存：换了包先传包覆盖，换了视频传视频（唯一新名），
    /// 最后名字、标签、视频地址一起推表，旧预览文件清掉。
    @MainActor
    private func save() async {
        guard let token = accountStore.loadToken() else {
            fail("先在管理员页保存 GitHub 钥匙。", code: "E-504 编辑-缺少钥匙")
            return
        }
        busy = true
        defer { busy = false; uploadProgress = nil }
        do {
            let live = store.items.first { $0.id == item.id } ?? item
            if let packageData {
                let fileName = (live.packageURL as NSString).lastPathComponent
                try await store.uploadWallpaperFile(name: fileName, data: packageData, token: token,
                                                    progress: { value in Task { @MainActor in uploadProgress = value } })
            }
            var thumbnailURL = live.thumbnailURL
            var previewURL = live.previewURL
            var newVideoName: String?
            if let videoData {
                var uploadVideoData = videoData
                if let compressed = await VideoCompressor.compressToPreview(videoData) {
                    uploadVideoData = compressed
                }
                let videoName = CatalogStore.previewVideoName(for: item.id)
                try await store.uploadWallpaperFile(name: videoName, data: uploadVideoData, token: token,
                                                    progress: { value in Task { @MainActor in uploadProgress = value } })
                let videoURL = CatalogStore.wallpapersRawBase + videoName
                thumbnailURL = videoURL
                previewURL = videoURL
                newVideoName = videoName
            }
            if let coverData {
                let coverName = "\(item.id)-thumb-\(Int(Date().timeIntervalSince1970)).jpg"
                try await store.uploadWallpaperFile(name: coverName, data: coverData, token: token,
                                                    progress: { value in Task { @MainActor in uploadProgress = value } })
                thumbnailURL = CatalogStore.wallpapersRawBase + coverName
            }
            let updated = CatalogItem(
                id: live.id, title: title.trimmingCharacters(in: .whitespaces), tags: parsedTags,
                thumbnailURL: thumbnailURL, previewURL: previewURL,
                packageURL: live.packageURL, pinned: live.pinned, downloads: live.downloads, device: live.device, uuid: live.uuid, createdAt: live.createdAt, package2URL: live.package2URL, enc2: live.enc2, keyVersion: live.keyVersion)
            let newItems = store.items.map { $0.id == item.id ? updated : $0 }
            try await store.pushCatalog(newItems, token: token)
            if let newVideoName {
                await store.deleteOldPreviewVideos(id: item.id, keepName: newVideoName, token: token)
                for oldURLString in [live.thumbnailURL, live.previewURL] where oldURLString != previewURL {
                    CatalogStore.clearLocalCache(for: oldURLString)
                }
            }
            onDone()
            dismiss()
        } catch {
            fail("没保存上，请点“复制错误代码”发给灵光。", code: "E-505 编辑-保存失败", detail: String(describing: error))
        }
    }

    private func fail(_ text: String, code: String, detail: String = "") {
        message = text
        errorDetail = detail.isEmpty ? code : "\(code) | \(detail)"
        copiedError = false
    }
}
