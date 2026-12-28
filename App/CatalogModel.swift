// CatalogModel.swift
// 目录数据：一条壁纸的元数据、目录拉取、已下载管理。
// 目录表 catalog.json 放在仓库根目录，App 打开时按分发线路顺序拉取
// （多镜像：国内优先走代理镜像，国外优先走原站和 jsDelivr，
// 一条挂了自动试下一条）；全部失败就显示空状态，不崩。
// 壁纸包、预览视频、缩略图放仓库 wallpapers/ 目录。
// 管理端推完目录/传完壁纸后，自动清一下 CDN 缓存，用户端马上能看到新内容。

import Foundation

/// 目录里的一张壁纸：标题、标签、缩略图、预览视频、壁纸包地址，
/// 再加管理员置顶（pinned）和下载数（downloads）。
/// 排序规则（见 sortedItems）：置顶最前；新上架（7 天内）在置顶后按
/// 上架时间新→旧；7 天后/旧条目按下载数从多到少；同值按目录表顺序。
/// 下载数 = 目录表里的数字 + 本机下载计数；下载成功向后台报数
/// （POST /download-count），后台汇总接通后拉 /download-counts 合并显示。
/// 后台还没这个接口时上报静默失败、本机计数照样显示和排序，不影响下载。
struct CatalogItem: Identifiable, Decodable, Equatable {
    let id: String
    let title: String
    let tags: [String]
    let thumbnailURL: String
    let previewURL: String
    let packageURL: String
    let pinned: Bool
    let downloads: Int
    /// 壁纸给哪个设备：iphone 或 ipad，老目录表没有这字段时默认 iphone。
    let device: String
    /// 包的描述符 UUID（包里的东西，不是名字）：分享/自动导入时按它去重，
    /// 同名可能是不同包、不同名可能是同一个包，只比名字会认错。
    /// 老目录表没有这字段时为 nil，比不上就跳过，不拦着用。
    let uuid: String?
    /// 上架时间（秒级时间戳）：管理员在 App 内上传时自动写入。
    /// 老目录表没有这字段时为 nil——不知道上架时间就不标「新上架」，
    /// 不拿下载数 0 冒充新（build54 全目录 0 次、全标新上架就是这么来的）。
    let createdAt: Double?

    /// 最近 7 天内上架才算新：没上架时间、或上架超过 7 天，都不算。
    /// 恰好 7 天仍算新，刚过 7 天落回按下载排。
    var isNewArrival: Bool {
        guard let createdAt, createdAt > 0 else { return false }
        let age = Date().timeIntervalSince1970 - createdAt
        return age >= -86_400 && age <= 7 * 86_400
    }

    /// 卡片左上药丸文案（网格/堆叠/排行同口径）：7 天内只显「新」
    /// （哪怕已有下载次数也不显次数）；7 天后/旧条目有次数显「↓ 次数」；
    /// 0 次空白不显药丸。
    func badgeText(downloadCount: Int) -> String? {
        if isNewArrival { return "新" }
        if downloadCount > 0 { return "↓ \(downloadCount)" }
        return nil
    }

    enum CodingKeys: String, CodingKey {
        case id, title, tags, pinned, downloads, device, uuid, createdAt, addedAt, created, date
        case thumbnailURL = "thumbnail"
        case previewURL = "preview"
        case packageURL = "package"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        title = try c.decode(String.self, forKey: .title)
        tags = try c.decode([String].self, forKey: .tags)
        // 老条目链接里可能带中文文件名：先编码成能打开的地址，不然封面/预览/包都加载不了。
        thumbnailURL = Self.encodedURL(try c.decode(String.self, forKey: .thumbnailURL))
        previewURL = Self.encodedURL(try c.decode(String.self, forKey: .previewURL))
        packageURL = Self.encodedURL(try c.decode(String.self, forKey: .packageURL))
        // 老目录表没有这两个字段时默认不置顶、下载数 0，不让旧表解码失败。
        pinned = try c.decodeIfPresent(Bool.self, forKey: .pinned) ?? false
        downloads = try c.decodeIfPresent(Int.self, forKey: .downloads) ?? 0
        device = try c.decodeIfPresent(String.self, forKey: .device) ?? "iphone"
        uuid = try c.decodeIfPresent(String.self, forKey: .uuid)
        // 上架时间认几种写法：createdAt/addedAt/created/date，数字（秒或毫秒
        // 时间戳）或 ISO8601 字符串都行；都没有就是 nil，不编造日期。
        createdAt = Self.decodeCreatedAt(c)
    }

    private static func decodeCreatedAt(_ c: KeyedDecodingContainer<CodingKeys>) -> Double? {
        for key in [CodingKeys.createdAt, .addedAt, .created, .date] {
            if let value = try? c.decodeIfPresent(Double.self, forKey: key), value > 0 {
                // 毫秒时间戳（13 位）换算成秒。
                return value > 10_000_000_000 ? value / 1000 : value
            }
            if let text = try? c.decodeIfPresent(String.self, forKey: key), !text.isEmpty {
                if let value = Double(text), value > 0 {
                    return value > 10_000_000_000 ? value / 1000 : value
                }
                let iso = ISO8601DateFormatter()
                if let date = iso.date(from: text) { return date.timeIntervalSince1970 }
            }
        }
        return nil
    }

    /// 链接编码：中文等非英文字符转成百分号编码，已编码的不重复编。
    private static func encodedURL(_ value: String) -> String {
        let allowed = CharacterSet.urlPathAllowed
            .union(CharacterSet(charactersIn: ":/?#[]@!$&'()*+,;=%"))
        return value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
    }

    /// 管理员改目录时直接拼一张新卡（改置顶、增加都用这个，不走解码）。
    init(id: String, title: String, tags: [String], thumbnailURL: String, previewURL: String, packageURL: String, pinned: Bool, downloads: Int, device: String = "iphone", uuid: String? = nil, createdAt: Double? = nil) {
        self.id = id
        self.title = title
        self.tags = tags
        self.thumbnailURL = thumbnailURL
        self.previewURL = previewURL
        self.packageURL = packageURL
        self.pinned = pinned
        self.downloads = downloads
        self.device = device
        self.uuid = uuid
        self.createdAt = createdAt
    }
}

/// catalog.json 的顶层结构。
struct CatalogDocument: Decodable {
    let items: [CatalogItem]
    let updatedAt: Double?
}

/// 目录拉取/下载失败原因（带中文说明，免得 404 也报“格式不对”）。
enum CatalogError: LocalizedError {
    case notFound
    case fileNotFound
    var errorDescription: String? {
        switch self {
        case .notFound: return "目录表没找到（请检查目录地址）"
        case .fileNotFound: return "壁纸文件没找到（可能还没上传）"
        }
    }
}

/// 已下载的一张壁纸：元数据 + 本地文件名（存在沙盒里，供“我的”页列出）。
struct DownloadedItem: Identifiable, Codable, Equatable {
    let id: String
    let title: String
    let tags: [String]
    let fileName: String
    let downloadedAt: Date
}

/// 多镜像线路（照 Camlo 的做法搬过来：CloudGalleryManager.buildRepoURLs）。
/// GitHub 上的一个文件，按地区排 7 条线路，一条挂了自动试下一条：
/// 国内（中国）优先走代理镜像——GitHub 原站在国内经常慢甚至打不开；
/// 国外优先走原站和 jsDelivr——本机实测原站和 Fastly 最快（0.8 秒）。
/// 镜像列表配置：优先读服务器 version.json 里 mirrors 那节（查更新时拉到就存本地），
/// 拉不到用内置兜底。以后哪条镜像挂了，改服务器配置就行，不用发新版。
/// proxy：前缀 + raw 直链；cdn：前缀 + 用户/仓库@分支/路径。
enum MirrorConfig {
    static let fallbackProxy = ["https://gh-proxy.com/", "https://ghproxy.net/"]
    static let fallbackCDN = ["https://cdn.zytendies.cc.cd/gh/", "https://jsd.onmicrosoft.cn/gh/",
                              "https://cdn.jsdelivr.net/gh/", "https://fastly.jsdelivr.net/gh/"]
    static var proxy: [String] {
        let saved = UserDefaults.standard.stringArray(forKey: "win97-mirror-proxy") ?? []
        return saved.isEmpty ? fallbackProxy : saved
    }
    static var cdn: [String] {
        let saved = UserDefaults.standard.stringArray(forKey: "win97-mirror-cdn") ?? []
        return saved.isEmpty ? fallbackCDN : saved
    }
    static let fallbackNames = ["腾讯加速", "国内", "jsDelivr", "Fastly"]
    /// 线路显示名（version.json mirrors.names，与 cdn 一一对应）；没存过用内置名。
    static var names: [String] {
        let saved = UserDefaults.standard.stringArray(forKey: "win97-mirror-names") ?? []
        return saved.count == cdn.count ? saved : fallbackNames
    }
    /// 注册/登录/投稿服务器地址：优先读服务器 version.json 里 api 那节
    /// （每次打开 App 查更新时拉到就存本地），拉不到用内置兜底。
    /// 以后换域名只改服务器配置，群友不用更新 App。
    static let fallbackAPI = ["https://api.zytendies.cc.cd",
                              "https://win97-submit.zy5226858.workers.dev"]
    static var api: [String] {
        let saved = UserDefaults.standard.stringArray(forKey: "win97-api-hosts") ?? []
        return saved.isEmpty ? fallbackAPI : saved
    }
    /// 目录歌曲（服务器配置）：version.json 的 music 节，歌名/歌手/地址。
    /// 打开 App 拉到就存本地；以后换歌只改服务器配置，不用发新版。
    /// 没拉到配置时用下面这首兜底，同样走下载缓存，不再打包进 App。
    /// 下载页地址：优先读服务器 version.json 里 downloadPage 那节
    /// （每次打开 App 查更新时拉到就存本地），拉不到用根地址兜底。
    /// 以后换下载地址只改服务器配置，群友不用更新 App。
    static let fallbackDownloadPage = "https://www.zytendies.cc.cd"
    static var downloadPage: String {
        let saved = UserDefaults.standard.string(forKey: "win97-download-page") ?? ""
        return saved.hasPrefix("https://") ? saved : fallbackDownloadPage
    }
    static let fallbackMusic = [MusicConfigTrack(
        title: "BMF", artist: "SZA",
        url: "https://cdn.zytendies.cc.cd/gh/zylovehh/win97@main/App/BMF-SZA.mp3",
        duration: 180,
        artwork: "https://is1-ssl.mzstatic.com/image/thumb/Music221/v4/50/fa/17/50fa1760-8a36-5cef-93bf-aab5b5257b18/196871766913.jpg/600x600bb.jpg")]
    static var music: [MusicConfigTrack] {
        guard let data = UserDefaults.standard.data(forKey: "win97-music-tracks"),
              let tracks = try? JSONDecoder().decode([MusicConfigTrack].self, from: data) else { return fallbackMusic }
        let valid = tracks.filter { !$0.title.isEmpty && $0.url.hasPrefix("https://") }
        return valid.isEmpty ? fallbackMusic : valid
    }
    /// 版本对照表（服务器配置）：version.json 的 support 节。
    /// 拉到就存本地，以后支持范围变了只改配置；没拉到用内置表兜底。
    static let fallbackSupport: [SupportRangeRow] = [
        .init(version: "iOS 17.0 – 17.7.x", direct: false, tunnel: false, universal: true, kernel: true),
        .init(version: "iOS 18.0 – 18.7.1", direct: false, tunnel: true, universal: true, kernel: true),
        .init(version: "iOS 18.7.2 起", direct: false, tunnel: true, universal: true, kernel: false),
        .init(version: "iOS 26.0 – 26.1", direct: true, tunnel: false, universal: true, kernel: false),
        .init(version: "iOS 26.2 – 27.2 beta 2", direct: true, tunnel: true, universal: true, kernel: false),
        .init(version: "iOS 27.2 beta 3 – 27.2.1", direct: true, tunnel: false, universal: true, kernel: false),
        .init(version: "iOS 27.3 beta 1 – beta 3", direct: false, tunnel: false, universal: true, kernel: false),
        .init(version: "iOS 26.7.3", direct: false, tunnel: false, universal: true, kernel: false),
    ]
    /// 教学视频（服务器配置）：version.json 的 tutorial 节，标题 + 地址。
    /// 地址可以是 mp4 直链（App 内直接播），也可以是抖音等页面链接（跳过去看）。
    /// 以后换教学视频只改服务器配置，不用发新版；没配置时教学页引导进群看。
    static var tutorial: TutorialVideoConfig? {
        guard let data = UserDefaults.standard.data(forKey: "win97-tutorial-video"),
              let config = try? JSONDecoder().decode(TutorialVideoConfig.self, from: data),
              config.url.hasPrefix("https://") else { return nil }
        return config
    }
    static var support: [SupportRangeRow] {
        guard let data = UserDefaults.standard.data(forKey: "win97-support-rows"),
              let rows = try? JSONDecoder().decode([SupportRangeRow].self, from: data),
              !rows.isEmpty, rows.allSatisfy({ !$0.version.isEmpty }) else { return fallbackSupport }
        return rows
    }
    /// 存服务器下发的镜像列表（空的/不像地址的不存，免得配置写错把线路全弄没）。
    static func save(proxy: [String]?, cdn: [String]?, names: [String]? = nil, api: [String]? = nil, music: [MusicConfigTrack]? = nil, downloadPage: String? = nil, support: [SupportRangeRow]? = nil, tutorial: TutorialVideoConfig? = nil) {
        if let proxy, !proxy.isEmpty, proxy.allSatisfy({ $0.hasPrefix("https://") }) {
            UserDefaults.standard.set(proxy, forKey: "win97-mirror-proxy")
        }
        if let cdn, !cdn.isEmpty, cdn.allSatisfy({ $0.hasPrefix("https://") }) {
            UserDefaults.standard.set(cdn, forKey: "win97-mirror-cdn")
            if let names, names.count == cdn.count, names.allSatisfy({ !$0.isEmpty }) {
                UserDefaults.standard.set(names, forKey: "win97-mirror-names")
            }
        }
        if let api, !api.isEmpty, api.allSatisfy({ $0.hasPrefix("https://") }) {
            // 去掉末尾斜杠，免得拼地址时出现双斜杠。
            let clean = api.map { $0.hasSuffix("/") ? String($0.dropLast()) : $0 }
            UserDefaults.standard.set(clean, forKey: "win97-api-hosts")
        }
        if let downloadPage, downloadPage.hasPrefix("https://") {
            UserDefaults.standard.set(downloadPage, forKey: "win97-download-page")
        }
        if let music, !music.isEmpty,
           music.allSatisfy({ !$0.title.isEmpty && $0.url.hasPrefix("https://") }),
           let data = try? JSONEncoder().encode(music) {
            UserDefaults.standard.set(data, forKey: "win97-music-tracks")
        }
        if let tutorial, tutorial.url.hasPrefix("https://"),
           let data = try? JSONEncoder().encode(tutorial) {
            UserDefaults.standard.set(data, forKey: "win97-tutorial-video")
        }
        if let support, !support.isEmpty,
           support.allSatisfy({ !$0.version.isEmpty }),
           let data = try? JSONEncoder().encode(support) {
            UserDefaults.standard.set(data, forKey: "win97-support-rows")
        }
    }
}

/// 服务器配置里的一首目录歌曲（version.json 的 music 节）。
struct MusicConfigTrack: Codable, Equatable {
    var title: String
    var artist: String
    var url: String
    /// 秒；没写/不知道就 0，播的时候从文件里读。
    var duration: Double?
    /// 专辑封面地址；没写就读音频文件里自带的，再没有转盘显示音符。
    var artwork: String?
}

/// 服务器配置里的教学视频（version.json 的 tutorial 节）。
struct TutorialVideoConfig: Codable, Equatable {
    var title: String?
    var url: String
}

/// 版本对照表一行（version.json 的 support 节）：系统版本 + 四种方式是否支持。
struct SupportRangeRow: Codable, Equatable, Identifiable {
    var version: String
    var direct: Bool
    var tunnel: Bool
    var universal: Bool
    var kernel: Bool
    var id: String { version }
}

enum MirrorRoutes {
    /// 是否优先走国内镜像：地区是中国，或时区是上海/重庆。
    /// 语言故意不算——海外华人手机多半也是简体中文，但在马来西亚这类地方
    /// GitHub 原站很快，按语言算会把他们错划成国内、反而变慢。
    static var prefersCNMirror: Bool {
        let region = Locale.current.region?.identifier.uppercased() ?? ""
        if region == "CN" { return true }
        let tz = TimeZone.current.identifier
        return tz == "Asia/Shanghai" || tz == "Asia/Chongqing"
    }

    /// 一个仓库文件的全部镜像地址（按地区排好序，去重）。
    /// slug 是 "用户/仓库"，branch 是分支，path 是仓库里的相对路径。
    static func repoFileURLs(slug: String, branch: String, path: String) -> [URL] {
        let cleanPath = path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let raw = "https://raw.githubusercontent.com/\(slug)/\(branch)/\(cleanPath)"
        let proxies = MirrorConfig.proxy.map { "\($0)\(raw)" }
        let cdns = MirrorConfig.cdn.map { "\($0)\(slug)@\(branch)/\(cleanPath)" }
        // 七牛云（win97-catalog 专属国内加速）：测试域名是 HTTP，得配 ATS 例外；
        // 国内优先走它，断了自动切回原来那 7 条；国外不用它。
        // 注意：七牛云空间里必须已经传好目录文件，没传好之前别推这版（会先 404 再回落）。
        let qiniuPath = cleanPath.hasPrefix("wallpapers/") ? String(cleanPath.dropFirst("wallpapers/".count)) : cleanPath
        let qiniu = "http://tpgz89ph6.hd-bkt.clouddn.com/\(qiniuPath)"
        let ordered: [String]
        if prefersCNMirror {
            // 七牛云只镜像 win97-catalog 这个仓库（main 分支），别的仓库不加。
            if slug == "zylovehh/win97-catalog", branch == "main" {
                ordered = cdns + proxies + [qiniu, raw]
            } else {
                ordered = proxies + cdns + [raw]
            }
        } else {
            ordered = [raw] + cdns + proxies
        }
        var ordered2 = ordered
        if let pref = UserDefaults.standard.string(forKey: "win97-preferred-route"), !pref.isEmpty,
           let i = ordered2.firstIndex(where: { $0.contains(pref) }) {
            ordered2.insert(ordered2.remove(at: i), at: 0)
        }
        var seen = Set<String>()
        return ordered2.compactMap { str in
            guard seen.insert(str).inserted else { return nil }
            return URL(string: str)
        }
    }

    /// 一个仓库的根地址（不带具体文件），按地区排好序，供目录表这类按根拼地址的调用方用。
    static func repoBaseURLs(slug: String, branch: String) -> [String] {
        let raw = "https://raw.githubusercontent.com/\(slug)/\(branch)"
        let proxies = MirrorConfig.proxy.map { "\($0)\(raw)" }
        let cdns = MirrorConfig.cdn.map { "\($0)\(slug)@\(branch)" }
        // 七牛云（同上）：只镜像 win97-catalog/main，国内优先。
        let qiniu = "http://tpgz89ph6.hd-bkt.clouddn.com"
        if prefersCNMirror {
            if slug == "zylovehh/win97-catalog", branch == "main" {
                return cdns + proxies + [qiniu, raw]
            }
            return proxies + cdns + [raw]
        } else {
            return [raw] + cdns + proxies
        }
    }

    /// 一个现成的下载地址（jsDelivr / raw / 镜像代理形式都认），拆出仓库、分支、路径，
    /// 返回按地区排好的全部镜像地址；拆不出来就原样返回这一条（不拦着下）。
    static func mirrorURLs(for address: String) -> [URL] {
        guard let (slug, branch, path) = parseRepoFile(address) else {
            return URL(string: address).map { [$0] } ?? []
        }
        return repoFileURLs(slug: slug, branch: branch, path: path)
    }

    /// 下载前自动测速：每条线路并发拉一小段计时，快的排前面，挂的排最后自动跳过。
    /// 用户手动选了线路就尊重手动选择放最前。测速结果按域名缓存 10 分钟，不反复测。
    private static var probeCache: [String: (Date, TimeInterval)] = [:]
    private static let probeLock = NSLock()

    static func fastestFirst(_ urls: [URL]) async -> [URL] {
        guard urls.count > 1 else { return urls }
        var rest = urls
        var head: [URL] = []
        if let pref = UserDefaults.standard.string(forKey: "win97-preferred-route"), !pref.isEmpty,
           let i = rest.firstIndex(where: { $0.absoluteString.contains(pref) }) {
            head = [rest.remove(at: i)]
        }
        let scored = await withTaskGroup(of: (URL, TimeInterval).self) { group in
            for url in rest {
                group.addTask { (url, await probe(url)) }
            }
            var out: [(URL, TimeInterval)] = []
            for await item in group { out.append(item) }
            return out
        }
        let sorted = scored.sorted { $0.1 < $1.1 }.map(\.0)
        return head + sorted
    }

    /// 测一条线路：拉前 64KB 计时，挂了/超时记无穷大排最后。
    private static func probe(_ url: URL) async -> TimeInterval {
        let host = url.host ?? url.absoluteString
        probeLock.lock()
        if let (when, score) = probeCache[host], Date().timeIntervalSince(when) < 600 {
            probeLock.unlock()
            return score
        }
        probeLock.unlock()
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
        request.timeoutInterval = 5
        request.setValue("bytes=0-65535", forHTTPHeaderField: "Range")
        let start = Date()
        var score = TimeInterval.infinity
        if let (data, response) = try? await URLSession.shared.data(for: request),
           let code = (response as? HTTPURLResponse)?.statusCode,
           code == 200 || code == 206, !data.isEmpty {
            score = Date().timeIntervalSince(start)
        }
        probeLock.lock()
        probeCache[host] = (Date(), score)
        probeLock.unlock()
        return score
    }

    /// 从一个地址里拆出（仓库 slug、分支、路径）：
    /// jsDelivr 系（fastly/cdn/gcore）：https://<host>/gh/<用户>/<仓库>@<分支>/<路径>
    /// jsdmirror：https://cdn.jsdmirror.com/gh/<用户>/<仓库>@<分支>/<路径>
    /// raw 直链：https://raw.githubusercontent.com/<用户>/<仓库>/<分支>/<路径>
    /// 代理镜像（ghfast/gh-proxy/ghproxy.net）：去掉前缀后按 raw 直链再拆。
    /// 拆不出来返回 nil。
    static func parseRepoFile(_ address: String) -> (slug: String, branch: String, path: String)? {
        // 代理前缀先剥掉，里面就是一条 raw 直链。
        for prefix in MirrorConfig.proxy + MirrorConfig.fallbackProxy + ["https://ghfast.top/"] {
            if address.hasPrefix(prefix) {
                return parseRepoFile(String(address.dropFirst(prefix.count)))
            }
        }
        // jsDelivr 系 / jsdmirror：.../gh/<slug>@<branch>/<path>
for host in MirrorConfig.cdn + MirrorConfig.fallbackCDN {
            guard address.hasPrefix(host) else { continue }
            let rest = String(address.dropFirst(host.count))
            guard let at = rest.firstIndex(of: "@"),
                  let slash = rest[rest.index(after: at)...].firstIndex(of: "/") else { return nil }
            let slug = String(rest[..<at])
            let branch = String(rest[rest.index(after: at)..<slash])
            let path = String(rest[rest.index(after: slash)...])
            guard slug.contains("/"), !branch.isEmpty, !path.isEmpty else { return nil }
            return (slug, branch, path)
        }
        // raw 直链：.../<用户>/<仓库>/<分支>/<路径>
        let rawHost = "https://raw.githubusercontent.com/"
        guard address.hasPrefix(rawHost) else { return nil }
        let rest = String(address.dropFirst(rawHost.count))
        let parts = rest.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count >= 4 else { return nil }
        let slug = "\(parts[0])/\(parts[1])"
        let branch = String(parts[2])
        let path = parts[3...].joined(separator: "/")
        guard !path.isEmpty else { return nil }
        return (slug, branch, path)
    }
}

/// 目录仓库：拉目录表、下载壁纸包、管理已下载列表。
/// 已下载记录存在 UserDefaults，文件存在沙盒 Documents/downloaded-wallpapers/。
@MainActor
final class CatalogStore: ObservableObject {
    /// 目录表拉取顺序（多镜像，按地区排，见 MirrorRoutes）：
    /// 国内优先走代理镜像（GitHub 原站在国内经常慢），国外优先走原站和 jsDelivr。
    /// 改仓库名或分支要同步改这里。
    static var catalogHosts: [String] {
        var hosts = MirrorRoutes.repoBaseURLs(slug: "zylovehh/win97-catalog", branch: "main")
        if let custom = UserDefaults.standard.string(forKey: "win97-catalog-server"), !custom.isEmpty {
            hosts.insert(custom.trimmingCharacters(in: CharacterSet(charactersIn: "/")), at: 0)
        }
        return hosts
    }

    /// 目录表地址（主线路；实际拉取在 fetch 里按 catalogHosts 顺序尝试）。
    static let catalogURLString = catalogHosts[0] + "/" + catalogPath

    /// 目录仓库（公开目录仓库，管理员改置顶、增删时推到这里）。
    static let catalogRepo = "zylovehh/win97-catalog"
    static let catalogPath = "catalog.json"
    static let wallpapersDir = "wallpapers"
    /// 新壁纸写进目录表的地址前缀（大文件走 Fastly 加速；下载实际按目录表里的地址走）。
    static let wallpapersRawBase = "https://fastly.jsdelivr.net/gh/zylovehh/win97-catalog@main/wallpapers/"

    @Published private(set) var items: [CatalogItem] = []
    @Published private(set) var downloaded: [DownloadedItem] = []
    /// 本机下载计数（id → 次数）：下载成功就加一，存 UserDefaults，
    /// 卡片左上显示和目录排序都按 effectiveDownloads 算。
    @Published private(set) var localDownloadCounts: [String: Int] = [:]
    /// 后台汇总的下载数（id → 次数）：拉到才有，拉不到保持空。
    @Published private(set) var remoteDownloadCounts: [String: Int] = [:]
    @Published private(set) var downloadingIDs: Set<String> = []
    @Published var errorMessage = ""
    @Published private(set) var loading = false
    /// 目录表里要求的最低 App 版本（没有就不拦；发新版时跟着版本号一起提）。
    private(set) var minAppVersion: Double?

    /// 从目录表原始数据里宽松地读最低版本号（数字或字符串都认）。
    /// 读不到、读错了都不拦（当没有这个字段），绝不能因为这个字段坏了整表。
    static func readMinAppVersion(from data: Data) -> Double? {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let raw = obj["minAppVersion"] else { return nil }
        if let n = raw as? Double { return n }
        if let n = raw as? Int { return Double(n) }
        if let s = raw as? String { return Double(s) }
        return nil
    }

    private let downloadedDefaultsKey = "win97-downloaded"
    private let localCountsDefaultsKey = "win97-local-download-counts"

    /// 目录表本地缓存文件：上次拉到的整表存这里，下次打开先显示它、后台再拉新表换上，
    /// 不用每次打开都等网络转圈（2026-12-16 目录加速）。
    private var catalogCacheURL: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("catalog-cache.json")
    }

    init() {
        loadDownloaded()
        loadLocalDownloadCounts()
        loadCachedCatalog()
    }

    /// 一张壁纸显示用的下载次数：目录表数字和后台汇总取大者，再加本机计数。
    /// 后台确认收到上报后本机计数清零（见 reportDownload），不会重复加。
    func effectiveDownloads(_ item: CatalogItem) -> Int {
        max(item.downloads, remoteDownloadCounts[item.id] ?? 0)
            + (localDownloadCounts[item.id] ?? 0)
    }

    private func loadLocalDownloadCounts() {
        localDownloadCounts = UserDefaults.standard
            .dictionary(forKey: localCountsDefaultsKey) as? [String: Int] ?? [:]
    }

    private func saveLocalDownloadCounts() {
        UserDefaults.standard.set(localDownloadCounts, forKey: localCountsDefaultsKey)
    }

    /// 下载成功记一笔：本机计数先加（卡片立刻涨数、排序立刻生效），
    /// 再向后台报数；后台没这个接口或连不上都静默，本机计数保留。
    private func recordDownloadCount(_ item: CatalogItem) {
        localDownloadCounts[item.id, default: 0] += 1
        saveLocalDownloadCounts()
        Task { await reportDownload(item) }
    }

    /// 向后台报一次下载：逐个接口地址试，后台回 ok=1 才算收到，
    /// 收到就把本机这张的待报计数清掉（后台汇总里已经含了这次）。
    private func reportDownload(_ item: CatalogItem) async {
        for host in MirrorConfig.api {
            guard let url = URL(string: host + "/download-count") else { continue }
            var req = URLRequest(url: url)
            req.httpMethod = "POST"
            req.timeoutInterval = 10
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try? JSONSerialization.data(withJSONObject: [
                "id": item.id, "title": item.title, "device": item.device])
            guard let (data, response) = try? await URLSession.shared.data(for: req),
                  (response as? HTTPURLResponse)?.statusCode == 200,
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  (obj["ok"] as? Int) == 1 else { continue }
            if let pending = localDownloadCounts[item.id], pending > 0 {
                localDownloadCounts[item.id] = pending - 1
                if localDownloadCounts[item.id] == 0 { localDownloadCounts[item.id] = nil }
                saveLocalDownloadCounts()
            }
            if let total = obj["downloads"] as? Int {
                remoteDownloadCounts[item.id] = total
            }
            return
        }
    }

    /// 正在拉汇总的标记：进 App、回目录页、下拉刷新可能同时触发，
    /// 同一时刻只拉一次，拉完下一次刷新照常拉最新总数。
    private var fetchingRemoteCounts = false

    /// 拉后台汇总下载数：GET /download-counts，认 {"counts": {"id": 次数}}。
    /// 后台还没接口时回的不是这个格式，静默跳过，显示照旧。
    func fetchRemoteDownloadCounts() async {
        guard !fetchingRemoteCounts else { return }
        fetchingRemoteCounts = true
        defer { fetchingRemoteCounts = false }
        for host in MirrorConfig.api {
            guard let url = URL(string: host + "/download-counts") else { continue }
            var req = URLRequest(url: url)
            req.timeoutInterval = 10
            guard let (data, response) = try? await URLSession.shared.data(for: req),
                  (response as? HTTPURLResponse)?.statusCode == 200,
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let counts = obj["counts"] as? [String: Any] else { continue }
            var parsed: [String: Int] = [:]
            for (id, value) in counts {
                if let n = value as? Int { parsed[id] = n }
            }
            // 后台回了合法格式就认（空表也认，清掉旧汇总），
            // 回的不是这个格式（还没接口时的兜底页）才换下一条地址。
            remoteDownloadCounts = parsed
            return
        }
    }

    /// 先把缓存的旧目录表显示出来（有的话）；新表拉到后 fetch 会换上。
    private func loadCachedCatalog() {
        guard let data = try? Data(contentsOf: catalogCacheURL),
              let doc = try? JSONDecoder().decode(CatalogDocument.self, from: data) else { return }
        let min = Self.readMinAppVersion(from: data)
        minAppVersion = min
        if let min, UpdateChecker.versionCode(UpdateChecker.localVersionNumber()) < UpdateChecker.versionCode(min) {
            return // 旧表要求更新版本就不显示，等 fetch 给出提示。
        }
        items = Self.sortedItems(doc.items)
    }

    /// 已下载文件存放目录（沙盒 Documents/downloaded-wallpapers/）。
    var downloadedDirectory: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("downloaded-wallpapers")
    }

    /// 某张壁纸是否已下载（记录在且文件还在）。
    func isDownloaded(_ item: CatalogItem) -> Bool {
        guard downloaded.contains(where: { $0.id == item.id }) else { return false }
        return FileManager.default.fileExists(atPath: localURL(for: item).path)
    }

    /// 已下载条目对应的本地文件地址。
    func localURL(for item: CatalogItem) -> URL {
        downloadedDirectory.appendingPathComponent(safeFileName(for: item.id))
    }

    /// 已下载条目对应的本地文件地址（按记录）。
    func localURL(for record: DownloadedItem) -> URL {
        downloadedDirectory.appendingPathComponent(record.fileName)
    }

    /// 拉目录表：按线路顺序尝试（仓库直链 → Fastly → Gcore），
    /// 第一条通的生效；全失败就留空 + 报错文案，绝不崩。
    func fetch() async {
        // 每次刷新目录都拉最新下载总数，和目录表并行拉；
        // 目录表全线路失败也不耽误计数刷新。
        Task { await fetchRemoteDownloadCounts() }
        // 有缓存旧表先显示着，后台拉新表，不转圈挡画面。
        loading = items.isEmpty
        defer { loading = false }
        // 各线路同时拉，不挨个等：慢的那条不拖目录刷新。
        // 回来的里面取张数最多的，张数一样取预览视频多的（旧缓存里新视频是空的）。
        let ts = String(Int(Date().timeIntervalSince1970))
        let urls: [URL] = Self.catalogHosts.compactMap { host in
            guard var components = URLComponents(string: host + "/" + Self.catalogPath) else { return nil }
            components.queryItems = [URLQueryItem(name: "ts", value: ts)]
            return components.url
        }
        var lastError: Error?
        var bestDoc: CatalogDocument?
        var bestData: Data?
        await withTaskGroup(of: Result<(CatalogDocument, Data), Error>.self) { group in
            for url in urls {
                group.addTask {
                    do {
                        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
                        request.timeoutInterval = 15
                        let (data, response) = try await URLSession.shared.data(for: request)
                        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
                            throw CatalogError.notFound
                        }
                        return .success((try JSONDecoder().decode(CatalogDocument.self, from: data), data))
                    } catch {
                        return .failure(error)
                    }
                }
            }
            for await result in group {
                switch result {
                case .success(let (doc, data)):
                    let previewCount = doc.items.filter { !$0.previewURL.isEmpty }.count
                    let bestPreviewCount = bestDoc?.items.filter { !$0.previewURL.isEmpty }.count ?? -1
                    let stamp = doc.updatedAt ?? 0
                    let bestStamp = bestDoc?.updatedAt ?? 0
                    if bestDoc == nil || stamp > bestStamp
                        || (stamp == bestStamp && doc.items.count > bestDoc!.items.count)
                        || (stamp == bestStamp && doc.items.count == bestDoc!.items.count && previewCount > bestPreviewCount) {
                        bestDoc = doc
                        bestData = data
                    }
                case .failure(let error):
                    lastError = error
                }
            }
        }
        if let bestDoc, let bestData {
            // 目录只给最新版：表里写了最低版本，低于它的 App 不显示目录。
            let min = Self.readMinAppVersion(from: bestData)
            minAppVersion = min
            if let min, UpdateChecker.versionCode(UpdateChecker.localVersionNumber()) < UpdateChecker.versionCode(min) {
                items = []
                errorMessage = "目录只给最新版：请先把 App 更新到 V\(UpdateChecker.versionString(min)) 再看目录。"
                return
            }
            items = Self.sortedItems(bestDoc.items)
            errorMessage = ""
            try? bestData.write(to: catalogCacheURL, options: .atomic)
            return
        }
        // 全线路失败：有缓存旧表就继续显示旧表，不清空；没缓存才报错。
        if items.isEmpty {
            errorMessage = "目录没拉到：\(lastError?.localizedDescription ?? "所有线路都不可用")"
        }
    }

    /// 下载一张壁纸：存到沙盒并记入已下载，成功返回包数据（供安装页直接用）。
    /// 下载中、失败都不抛崩溃，失败只写 errorMessage。
    /// 目录表里有的包只写了相对路径（wallpapers/xxx.tendies），没写完整地址，
    /// 直接拿去下会失败（没域名），这里先拼成 Fastly 加速的完整地址再下。
    /// 注意 wallpapersRawBase 末尾已经是 wallpapers/，相对路径开头的 wallpapers/ 要去掉再拼，
    /// 不然会拼出两层 wallpapers。
    /// 多镜像兜底（见 MirrorRoutes）：不管目录表里写的是 Fastly 还是 raw，
    /// 都拆出仓库、分支、路径，按地区排 7 条线路逐条试——超 20M 的包 jsDelivr 直接 403、
    /// 缓存过期会 404、有的手机网络还根本到不了某条线路（断网、超时、连不上，连状态码都没有），
    /// 这几种都自动换下一条，不换源就永远下不来。
    func download(_ item: CatalogItem) async -> Data? {
        let packageAddress: String
        if item.packageURL.hasPrefix("http") {
            packageAddress = item.packageURL
        } else {
            let path = item.packageURL.hasPrefix("wallpapers/")
                ? String(item.packageURL.dropFirst("wallpapers/".count))
                : item.packageURL.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            packageAddress = Self.wallpapersRawBase + path
        }
        guard !downloadingIDs.contains(item.id) else { return nil }
        downloadingIDs.insert(item.id)
        defer { downloadingIDs.remove(item.id) }
        // 多镜像：按地区排好的线路逐条试，一条通了就行。
        for url in await MirrorRoutes.fastestFirst(MirrorRoutes.mirrorURLs(for: packageAddress)) {
            if let data = await Self.fetchData(from: url) {
                return saveDownload(data, for: item)
            }
        }
        errorMessage = "下载失败：所有线路都拉不到，请检查网络后重试"
        return nil
    }

    /// 拉一次：200 且拿到数据才返回，否则 nil（断网、超时、403/404 都算拉不到）。
    /// 单条线路 15 秒超时，超时就换下一条，别一条卡住整趟下载。
    /// 破本地缓存：同一个地址的文件可能被替换过（比如重编的同名 IPA/包），
    /// 不破缓存会拿到旧文件。
    private static func fetchData(from url: URL) async -> Data? {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
        request.timeoutInterval = 15
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return data
    }

    /// jsDelivr 地址换成 GitHub 直链：
    /// https://fastly.jsdelivr.net/gh/<用户>/<仓库>@<分支>/<路径>
    /// → https://raw.githubusercontent.com/<用户>/<仓库>/<分支>/<路径>。
    /// 不是 jsDelivr 的地址返回 nil（不用换源）。
    static func rawGitHubURL(from address: String) -> URL? {
        for host in ["https://fastly.jsdelivr.net/gh/", "https://cdn.jsdelivr.net/gh/"] {
            guard address.hasPrefix(host) else { continue }
            let rest = String(address.dropFirst(host.count))
            guard let at = rest.firstIndex(of: "@") else { return nil }
            let repoPart = String(rest[..<at])
            let afterAt = String(rest[rest.index(after: at)...])
            guard let slash = afterAt.firstIndex(of: "/") else { return nil }
            let branch = String(afterAt[..<slash])
            let path = String(afterAt[afterAt.index(after: slash)...])
            return URL(string: "https://raw.githubusercontent.com/\(repoPart)/\(branch)/\(path)")
        }
        return nil
    }

    /// 下载成功后的落盘 + 记账（主源和换源共用）。
    private func saveDownload(_ data: Data, for item: CatalogItem) -> Data? {
        do {
            try FileManager.default.createDirectory(
                at: downloadedDirectory, withIntermediateDirectories: true)
            try data.write(to: localURL(for: item), options: .atomic)
            let record = DownloadedItem(
                id: item.id, title: item.title, tags: item.tags,
                fileName: safeFileName(for: item.id), downloadedAt: Date())
            downloaded.removeAll { $0.id == item.id }
            downloaded.insert(record, at: 0)
            saveDownloaded()
            recordDownloadCount(item)
            errorMessage = ""
            return data
        } catch {
            errorMessage = "下载失败：\(error.localizedDescription)"
            return nil
        }
    }

    /// 删除一张已下载：文件和记录一起删。
    func delete(_ record: DownloadedItem) {
        try? FileManager.default.removeItem(at: localURL(for: record))
        downloaded.removeAll { $0.id == record.id }
        saveDownloaded()
    }

    /// 同步已下载状态：文件没了的记录摘掉（目录里回到未下载），
    /// 文件还在的保持已下载。清理缓存后、回目录页时调：
    /// downloaded 是 @Published，重新赋值目录卡片就会跟着刷新，
    /// 不再文件已清还显「已下载」。
    func refreshDownloadedState() {
        let kept = downloaded.filter {
            FileManager.default.fileExists(atPath: localURL(for: $0).path)
        }
        downloaded = kept
        saveDownloaded()
    }

    /// 读已下载记录，并把文件已不在的记录清掉。
    private func loadDownloaded() {
        guard let data = UserDefaults.standard.data(forKey: downloadedDefaultsKey),
              let records = try? JSONDecoder().decode([DownloadedItem].self, from: data)
        else { return }
        downloaded = records.filter {
            FileManager.default.fileExists(atPath: localURL(for: $0).path)
        }
        if downloaded.count != records.count { saveDownloaded() }
    }

    private func saveDownloaded() {
        if let data = try? JSONEncoder().encode(downloaded) {
            UserDefaults.standard.set(data, forKey: downloadedDefaultsKey)
        }
    }

    /// 目录排序口径：置顶最前（组内按下载数）；新上架（createdAt 7 天内，
    /// 没置顶的）紧跟置顶后、按上架时间新→旧；7 天后和旧条目（无时间）
    /// 按下载数从多到少；同值保持目录表顺序（序号 tiebreak 保证稳定）。
    /// downloads 传有效次数（目录表+后台+本机）时显示层用同一口径。
    static func sortedItems(_ input: [CatalogItem],
                            downloads: (CatalogItem) -> Int) -> [CatalogItem] {
        func group(_ item: CatalogItem) -> Int {
            if item.pinned { return 0 }
            if item.isNewArrival { return 1 }
            return 2
        }
        return input.enumerated().sorted { a, b in
            let ga = group(a.element), gb = group(b.element)
            if ga != gb { return ga < gb }
            if ga == 1 {
                let ta = a.element.createdAt ?? 0, tb = b.element.createdAt ?? 0
                if ta != tb { return ta > tb }
            } else {
                let ca = downloads(a.element), cb = downloads(b.element)
                if ca != cb { return ca > cb }
            }
            return a.offset < b.offset
        }.map { $0.element }
    }

    static func sortedItems(_ input: [CatalogItem]) -> [CatalogItem] {
        sortedItems(input) { $0.downloads }
    }

    // MARK: - 管理员改目录（推到 GitHub 仓库）

    /// 目录推送失败原因（带中文说明）。
    enum PushError: LocalizedError {
        case http(Int)
        var errorDescription: String? {
            switch self {
            case .http(let code):
                let hint: String
                switch code {
                case 401: hint = "钥匙失效了，去管理员页重新保存一把"
                case 403: hint = "这把钥匙没有写权限，检查授权范围"
                case 409, 422: hint = "仓库刚变了，再点一次就行"
                case 404: hint = "仓库里没找到要写的文件"
                default: hint = "网络或服务暂时不给力"
                }
                return "推到仓库失败：\(hint)（状态码 \(code)）"
            }
        }
    }

    /// 把一整份目录表推到仓库（改置顶、增删都走这里），成功后刷新本机目录顺序。
    /// 推之前先拉仓库最新表合并一次：别人同时加的条目不丢，自己删的条目不回来；
    /// 这样仓库刚变了也不会报 409，基本一次就推上去，不用等几秒再点一次。
    func pushCatalog(_ newItems: [CatalogItem], token: String) async throws {
        let (merged, knownSHA, serverMin) = await mergedCatalog(newItems, token: token)
        let dicts: [[String: Any]] = merged.map { item in
            var dict: [String: Any] =
                ["id": item.id, "title": item.title, "tags": item.tags,
                 "thumbnail": item.thumbnailURL, "preview": item.previewURL,
                 "package": item.packageURL, "pinned": item.pinned, "downloads": item.downloads,
                 "device": item.device]
            // 有描述符 UUID 才写进表：老条目没这字段就留空，不硬塞。
            if let uuid = item.uuid { dict["uuid"] = uuid }
            // 上架时间同理：有才写，推表时不把已有的上架时间弄丢。
            if let createdAt = item.createdAt { dict["createdAt"] = createdAt }
            return dict
        }
        // 最低版本跟着一起推（没有就不写，绝不因为这个字段丢了整表）。
        var top: [String: Any] = ["items": dicts]
        if let min = serverMin ?? minAppVersion { top["minAppVersion"] = min }
        let data = try JSONSerialization.data(
            withJSONObject: top, options: [.withoutEscapingSlashes])
        try await githubPut(
            path: Self.catalogPath, contentBase64: data.base64EncodedString(),
            message: "Update catalog via app", token: token, knownSHA: knownSHA)
        items = Self.sortedItems(merged)
        minAppVersion = serverMin ?? minAppVersion
        errorMessage = ""
        // 清 CDN 缓存改后台悄悄清，不等它：推表成功就立刻放开按钮，
        // 缓存清不清只影响别人晚几秒看到新目录，不影响这次操作。
        Task { await purgeCDNCache(paths: [Self.catalogPath]) }
    }

    /// 推前合并：以本地 newItems 为准（用户这次的操作），再把仓库里有、
    /// 本地这次没有、且本地原来也没有的条目（别人同时加的）补进来，插到置顶后面。
    /// 本地原来有、这次没了的，是用户刚删的，不补回来。
    /// 拉不到最新表就直接用本地的，不挡推送。
    /// 顺带把拉表时拿到的版本标识（sha）一起带回来，推表时直接用，省一次单独查询。
    private func mergedCatalog(_ newItems: [CatalogItem], token: String) async -> ([CatalogItem], String?, Double?) {
        guard let (serverItems, sha, serverMin) = try? await githubCatalogItems(token: token) else { return (newItems, nil, minAppVersion) }
        let baseIDs = Set(items.map { $0.id })
        let newIDs = Set(newItems.map { $0.id })
        let extras = serverItems.filter { !newIDs.contains($0.id) && !baseIDs.contains($0.id) }
        guard !extras.isEmpty else { return (newItems, sha, serverMin) }
        var merged = newItems
        let insertAt = merged.firstIndex(where: { !$0.pinned }) ?? merged.endIndex
        merged.insert(contentsOf: extras, at: insertAt)
        return (merged, sha, serverMin)
    }

    /// 从 GitHub 接口拉当前目录表（带钥匙走 API 不走 CDN，拿到的就是最新版）。
    /// 404 当空表，不算错；其他错直接抛，让调用方决定。
    /// 顺带返回文件的版本标识（sha），推表时直接用，省一次单独查询。
    private func githubCatalogItems(token: String) async throws -> ([CatalogItem], String?, Double?) {
        var request = URLRequest(url: githubContentsURL(path: Self.catalogPath))
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("Win97", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status == 404 { return ([], nil, nil) }
        guard status == 200 else { throw PushError.http(status) }
        guard let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let b64 = dict["content"] as? String,
              let raw = Data(base64Encoded: b64.replacingOccurrences(of: "\n", with: "")),
              let doc = try? JSONDecoder().decode(CatalogDocument.self, from: raw)
        else { throw PushError.http(status) }
        return (doc.items, dict["sha"] as? String, Self.readMinAppVersion(from: raw))
    }

    /// 预览视频文件名：每次换视频都生成唯一新名（id + 秒级时间戳），
    /// 文件名要好认，不用 UUID。同名覆盖会被 CDN 和手机缓存认成同一个文件，
    /// 新视频传上去目录里还一直显示旧的；新名直接绕开缓存。
    static func previewVideoName(for id: String) -> String {
        "\(safeID(from: id))-preview-\(Int(Date().timeIntervalSince1970)).mp4"
    }

    /// 清掉某个 URL 的本地缓存（换视频后用）：新文件名已经绕开缓存，
    /// 这里再清掉旧 URL 的那份，卡片立刻显示新视频，不用等缓存过期。
    static func clearLocalCache(for urlString: String) {
        guard let url = URL(string: urlString) else { return }
        URLCache.shared.removeCachedResponse(for: URLRequest(url: url))
        // 封面播不起来时会走 raw 直链当备用：那条也清掉。
        if let rawURL = rawGitHubURL(from: urlString) {
            URLCache.shared.removeCachedResponse(for: URLRequest(url: rawURL))
        }
    }

    /// 上传一个壁纸文件到仓库 wallpapers/ 目录（已有同名就覆盖，重试不报错）。
    /// progress：上传进度回调（0~1，可能从非主线程调用），nil 表示不关心进度。
    func uploadWallpaperFile(name: String, data: Data, token: String,
                             progress: ((Double) -> Void)? = nil) async throws {
        try await githubPut(
            path: "\(Self.wallpapersDir)/\(name)", contentBase64: data.base64EncodedString(),
            message: "Upload \(name) via app", token: token, progress: progress)
        // 清掉该文件的 CDN 缓存（目录本身的缓存由随后的 pushCatalog 统一清），后台悄悄清，不等它。
        Task { await purgeCDNCache(paths: ["\(Self.wallpapersDir)/\(name)"]) }
    }

    /// 删掉某张壁纸的旧预览视频（换视频后清理）：只删 `<id>-preview*.mp4`，
    /// .tendies 包和其他文件一律不动。删错了可从 git 历史恢复。
    /// 调用时机：新视频已传上去、目录表已指向新名之后；删除是 best effort，
    /// 删不掉不报错（新视频已生效，旧文件只占一点仓库空间）。
    func deleteOldPreviewVideos(id: String, keepName: String, token: String) async {
        guard let entries = try? await githubListDirectory(path: Self.wallpapersDir, token: token) else { return }
        var deletedPaths: [String] = []
        for entry in entries
        where entry.name.hasPrefix("\(id)-preview") && entry.name.hasSuffix(".mp4") && entry.name != keepName {
            let path = "\(Self.wallpapersDir)/\(entry.name)"
            do {
                try await githubDelete(path: path, sha: entry.sha,
                                       message: "Delete old preview \(entry.name) via app", token: token)
                deletedPaths.append(path)
            } catch {
                continue
            }
        }
        if !deletedPaths.isEmpty {
            await purgeCDNCache(paths: deletedPaths)
        }
    }

    /// 让 CDN 缓存失效（best effort）：逐条请求 purge 接口，失败静默忽略，
    /// 不影响推目录主流程。下次用户拉取时 CDN 会回源拿最新内容。
    private func purgeCDNCache(paths: [String]) async {
        for path in paths {
            guard let url = URL(string:
                "https://purge.jsdelivr.net/gh/\(Self.catalogRepo)@main/\(path)")
            else { continue }
            var request = URLRequest(url: url)
            request.timeoutInterval = 10
            _ = try? await URLSession.shared.data(for: request)
        }
    }

    /// GitHub contents 接口地址。
    private func githubContentsURL(path: String) -> URL {
        URL(string: "https://api.github.com/repos/\(Self.catalogRepo)/contents/\(path)")!
    }

    /// 读仓库里某个文件的当前版本标识（sha），文件不存在返回 nil（不是错）。
    private func githubSHA(path: String, token: String) async throws -> String? {
        var request = URLRequest(url: githubContentsURL(path: path))
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("Win97", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status == 404 { return nil }
        guard status == 200 else { throw PushError.http(status) }
        guard let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let sha = dict["sha"] as? String
        else { throw PushError.http(status) }
        return sha
    }

    /// 删仓库里某个文件（DELETE contents 接口）：要带文件的 sha。
    private func githubDelete(path: String, sha: String, message: String, token: String) async throws {
        var request = URLRequest(url: githubContentsURL(path: path))
        request.httpMethod = "DELETE"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("Win97", forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: ["message": message, "sha": sha])
        let (_, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else { throw PushError.http(status) }
    }

    /// 列仓库里某个目录下的文件（名字 + sha），目录不存在返回空。
    private func githubListDirectory(path: String, token: String) async throws -> [(name: String, sha: String)] {
        var request = URLRequest(url: githubContentsURL(path: path))
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("Win97", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status == 404 { return [] }
        guard status == 200 else { throw PushError.http(status) }
        guard let arr = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            throw PushError.http(status)
        }
        return arr.compactMap { dict in
            guard let name = dict["name"] as? String, let sha = dict["sha"] as? String else { return nil }
            return (name, sha)
        }
    }

    /// 写（新建或覆盖）仓库里某个文件：内容先转 base64；已有文件要带上它的 sha 才能覆盖。
    /// 连续操作（删除/置顶连着点）时接口偶尔报 409 版本冲突，自动等一拍重取再推，最多重试两次。
    /// knownSHA：调用方拉表时顺带拿到的版本标识，第一次直接用，省一次单独查询；重试时重新拉最新的。
    private func githubPut(path: String, contentBase64: String, message: String, token: String,
                           progress: ((Double) -> Void)? = nil, knownSHA: String? = nil) async throws {
        let baseBody: [String: Any] = ["message": message, "content": contentBase64]
        var lastStatus = 0
        for attempt in 0..<3 {
            var body = baseBody
            let sha: String?
            if attempt == 0, let known = knownSHA {
                sha = known
            } else {
                sha = try await githubSHA(path: path, token: token)
            }
            if let sha {
                body["sha"] = sha
            }
            let bodyData = try JSONSerialization.data(withJSONObject: body)
            var request = URLRequest(url: githubContentsURL(path: path))
            request.httpMethod = "PUT"
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
            request.setValue("Win97", forHTTPHeaderField: "User-Agent")
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = bodyData
            let (data, response): (Data, URLResponse)
            if let progress {
                // 带进度的上传：每次发出数据块都会回传一次已传比例。
                let delegate = UploadProgressDelegate(handler: progress)
                let session = URLSession(configuration: .ephemeral, delegate: delegate, delegateQueue: nil)
                (data, response) = try await session.data(for: request)
                session.finishTasksAndInvalidate()
            } else {
                (data, response) = try await URLSession.shared.data(for: request)
            }
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            lastStatus = status
            if status == 200 || status == 201 { return }
            // 版本冲突就等一小拍重试；其他错直接抛。
            guard (status == 409 || status == 422), attempt < 2 else { break }
            try await Task.sleep(nanoseconds: 900_000_000)
        }
        throw PushError.http(lastStatus)
    }

    /// 按包的描述符 UUID 找目录条目：同名可能是不同包、不同名可能是同一个包，
    /// 只比名字会认错。条目没记 uuid 时比不上，返回 nil。
    func item(withUUID uuid: String) -> CatalogItem? {
        items.first { $0.uuid == uuid }
    }

    /// id 转安全串：只留字母数字、下划线、横线，其余换成下划线（增加壁纸时用文件名当 id）。
    /// 文件名/id 自动转英文：中文先转拼音（长腿美女 → chang-tui-mei-nv），
    /// 再只留英文字母、数字、横线、下划线。带中文的文件名链接打不开、封面不显示，
    /// 以后上传一律走这里，包、封面、预览视频全是英文名。
    static func safeID(from name: String) -> String {
        var text = name
        let mutable = NSMutableString(string: text)
        if CFStringTransform(mutable, nil, kCFStringTransformMandarinLatin, false) {
            CFStringTransform(mutable, nil, kCFStringTransformStripDiacritics, false)
            text = mutable as String
        }
        let allowed = CharacterSet(charactersIn:
            "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_")
        var cleaned = text.unicodeScalars
            .map { allowed.contains($0) ? String($0) : "-" }.joined()
        while cleaned.contains("--") {
            cleaned = cleaned.replacingOccurrences(of: "--", with: "-")
        }
        cleaned = cleaned.trimmingCharacters(in: CharacterSet(charactersIn: "-_"))
        return cleaned.isEmpty ? "wallpaper" : cleaned
    }

    /// id 转安全文件名：只留字母数字、下划线、横线，其余换成下划线。
    private func safeFileName(for id: String) -> String {
        Self.safeID(from: id) + ".tendies"
    }
}

/// 上传进度回调的辅助类：URLSession 每发出一块数据就触发一次，把已传比例交给外面。
private final class UploadProgressDelegate: NSObject, URLSessionTaskDelegate {
    private let handler: (Double) -> Void

    init(handler: @escaping (Double) -> Void) {
        self.handler = handler
    }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    didSendBodyData bytesSent: Int64, totalBytesSent: Int64,
                    totalBytesExpectedToSend: Int64) {
        guard totalBytesExpectedToSend > 0 else { return }
        handler(min(1, Double(totalBytesSent) / Double(totalBytesExpectedToSend)))
    }
}

