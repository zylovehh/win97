// CustomSongSource.swift
// 音源：默认落雪整合脚本运行时拉取（地址读服务器配置，换源不用编包），
// 用户也可以自己导入音源脚本（文件或链接）顶掉默认的，存在本机。
// 搜歌点添加/点播时用脚本拿这首歌的播放地址，在线收听，歌不放服务器。

import Foundation

/// 音源脚本：用户导入的优先；没导入就用默认落雪整合脚本，
/// 运行时按服务器配置地址拉取、缓存本机，拉不到用上次缓存的。
/// 取流只走脚本这一条路，不再走官方取流通道（哥哥真机：太难用）。
actor CustomSongSource {
    static let shared = CustomSongSource()

    private var runtime: CustomSourceRuntime?
    private var capabilities: [String: [String]] = [:]
    private var loadedScriptStamp: String = ""

    private var dirURL: URL {
        let base = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("CustomSongSource", isDirectory: true)
    }
    private var scriptURL: URL { dirURL.appendingPathComponent("script.js") }
    private var metaURL: URL { dirURL.appendingPathComponent("meta.json") }
    private var defaultScriptURL: URL { dirURL.appendingPathComponent("default-script.js") }
    private var defaultStampURL: URL { dirURL.appendingPathComponent("default-script.stamp") }

    /// 默认落雪整合脚本地址兜底：服务器配置没配/配错时用这两条。
    /// 配置里给了地址就以配置为准，换源只改配置不用编包。
    private static let fallbackScriptURLs = [
        "https://raw.githubusercontent.com/pdone/lx-music-source/main/allinone/latest.js",
        "https://gh-proxy.org/raw.githubusercontent.com/pdone/lx-music-source/main/allinone/latest.js",
    ]

    struct Meta: Codable {
        var name: String
        var version: String
        var author: String
        var platforms: [String]
    }

    /// 已导入脚本的信息；没导入返回 nil。
    nonisolated func currentMeta() -> Meta? {
        let base = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let url = base.appendingPathComponent("CustomSongSource/meta.json")
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(Meta.self, from: data)
    }

    /// 从链接导入：下载脚本全文，验能初始化，再存本机。
    func importFromLink(_ link: String) async -> String {
        let text = link.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: text), ["http", "https"].contains(url.scheme ?? "") else {
            return "链接不对，粘贴音源脚本的直链试试。"
        }
        var request = URLRequest(url: url)
        request.timeoutInterval = 20
        request.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 16_6 like Mac OS X) AppleWebKit/605.1.15",
                         forHTTPHeaderField: "User-Agent")
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let script = String(data: data, encoding: .utf8), script.count > 50 else {
            return "脚本下载不下来，检查链接再试。"
        }
        return await importScript(script)
    }

    /// 从文件导入。
    func importFromFile(_ url: URL) async -> String {
        guard let script = try? String(contentsOf: url, encoding: .utf8), script.count > 50 else {
            return "这个文件读不出脚本，换 .js 音源文件试试。"
        }
        return await importScript(script)
    }

    /// 验脚本能初始化（声明了哪些平台），通过才存本机顶掉旧的。
    private func importScript(_ script: String) async -> String {
        let info = Self.parseHeader(script)
        let candidate = CustomSourceRuntime(name: info.name)
        do {
            let caps = try await candidate.load(script: script, info: info.dict)
            let platforms = caps.keys.sorted()
            guard !platforms.isEmpty else {
                candidate.close()
                return "这个脚本没声明能用的平台，导入不了。"
            }
            try FileManager.default.createDirectory(at: dirURL, withIntermediateDirectories: true)
            try script.write(to: scriptURL, atomically: true, encoding: .utf8)
            let meta = Meta(name: info.name, version: info.version, author: info.author,
                            platforms: platforms)
            try JSONEncoder().encode(meta).write(to: metaURL, options: .atomic)
            runtime?.close()
            runtime = candidate
            capabilities = caps
            loadedScriptStamp = Self.stamp(script)
            return "音源「\(info.name)」已导入，支持 \(platforms.joined(separator: "/"))。"
        } catch {
            candidate.close()
            return "脚本导入失败：\(error.localizedDescription)"
        }
    }

    /// 移除已导入的音源。
    func remove() -> String {
        runtime?.close()
        runtime = nil
        capabilities = [:]
        loadedScriptStamp = ""
        try? FileManager.default.removeItem(at: scriptURL)
        try? FileManager.default.removeItem(at: metaURL)
        return "自定义音源已移除，回到默认落雪音源。"
    }

    /// 取流失败分两类：确属会员/无版权才报会员，其余（网络、脚本、
    /// 地址验真不过、不对版）都报暂时放不了，别误导排查。
    enum PlaybackFailure {
        case member
        case unavailable
    }

    struct PlaybackOutcome {
        var url: URL?
        var failure: PlaybackFailure?
    }

    /// 用脚本拿这首歌的播放地址；只拿这一首，绝不换别的歌顶替。
    /// accept 验真（对版/整首）不过就换下一档音质接着试，
    /// 音质顺序照旧 320k→128k→flac。
    func playbackURL(for song: FoundSong,
                     accept: @Sendable (URL) async -> Bool) async -> PlaybackOutcome {
        guard let runtime = await ensureRuntime() else {
            return PlaybackOutcome(url: nil, failure: .unavailable)
        }
        let platform = song.sourceCode
        guard let qualitys = capabilities[platform], !qualitys.isEmpty else {
            return PlaybackOutcome(url: nil, failure: .unavailable)
        }
        let info = Self.musicInfo(for: song, platform: platform)
        // 音质从高到低试：脚本声明的顺序不一，优先 320k/128k 这种稳的。
        let order = ["320k", "128k", "flac", "flac24bit", "hires", "master"]
        let sorted = qualitys.sorted {
            (order.firstIndex(of: $0) ?? 99) < (order.firstIndex(of: $1) ?? 99)
        }
        var errors: [String] = []
        var rejectedCandidate = false
        for quality in sorted.prefix(3) {
            do {
                let address = try await runtime.musicURL(
                    platform: platform, quality: quality, musicInfo: info)
                guard let url = CustomSourceRuntime.url(address), url.host != nil else {
                    errors.append("Invalid music URL")
                    continue
                }
                if await accept(url) {
                    return PlaybackOutcome(url: url, failure: nil)
                }
                // 拿到地址但验真不过（不对版/试听片段/残缺）：换下一档。
                rejectedCandidate = true
            } catch {
                errors.append(error.localizedDescription)
            }
        }
        if rejectedCandidate {
            return PlaybackOutcome(url: nil, failure: .unavailable)
        }
        return PlaybackOutcome(url: nil,
                               failure: Self.isMemberFailure(errors) ? .member : .unavailable)
    }

    /// 脚本每一档都明确说会员/无版权/无链接、且没有网络类错误，
    /// 才算会员失败；只要混着超时/连接/脚本报错，一律算暂时放不了。
    private static func isMemberFailure(_ errors: [String]) -> Bool {
        guard !errors.isEmpty else { return false }
        let memberMarks = ["会员", "vip", "版权", "付费", "收费", "试听",
                           "无链接", "没有链接", "暂无", "未找到",
                           "no url", "not found", "no link"]
        let networkMarks = ["超时", "timeout", "timed out", "network", "连接",
                            "502", "503", "504", "aesencrypt",
                            "invalid music url", "failed", "error", "冷却"]
        return errors.allSatisfy { message in
            let text = message.lowercased()
            return memberMarks.contains { text.contains($0) }
                && !networkMarks.contains { text.contains($0) }
        }
    }

    /// 懒加载脚本（App 重开后第一次用时）：用户导入的优先，
    /// 没导入就拉默认落雪整合脚本（配置地址优先，缓存本机兜底）。
    private func ensureRuntime() async -> CustomSourceRuntime? {
        if let script = try? String(contentsOf: scriptURL, encoding: .utf8) {
            return await loadRuntime(script: script)
        }
        guard let script = await defaultScript() else { return nil }
        return await loadRuntime(script: script)
    }

    private func loadRuntime(script: String) async -> CustomSourceRuntime? {
        let stamp = Self.stamp(script)
        if let runtime, stamp == loadedScriptStamp { return runtime }
        let info = Self.parseHeader(script)
        let candidate = CustomSourceRuntime(name: info.name)
        guard let caps = try? await candidate.load(script: script, info: info.dict),
              !caps.isEmpty else {
            candidate.close()
            return nil
        }
        runtime?.close()
        runtime = candidate
        capabilities = caps
        loadedScriptStamp = stamp
        return candidate
    }

    /// 默认落雪脚本：缓存 6 小时内直接用；过期先拉新的，
    /// 拉不到（没网/地址挂）用旧缓存，不让搜歌整个停摆。
    /// 配置 enabled=false 是真关停：写死兜底地址和本机缓存都不许用
    /// （用户自己导入的脚本不受配置管，照常能用）。
    private func defaultScript() async -> String? {
        if MirrorConfig.musicSource?.enabled == false { return nil }
        let cached = try? String(contentsOf: defaultScriptURL, encoding: .utf8)
        let stampText = (try? String(contentsOf: defaultStampURL, encoding: .utf8)) ?? ""
        let fetchedAt = Double(stampText.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
        if let cached, cached.count > 10000,
           Date().timeIntervalSince1970 - fetchedAt < 6 * 3600 {
            return cached
        }
        let configured = MirrorConfig.musicSource?.resolvedScriptURLs ?? []
        let urls = configured.isEmpty ? Self.fallbackScriptURLs : configured
        for text in urls {
            guard let url = URL(string: text) else { continue }
            var request = URLRequest(url: url)
            request.timeoutInterval = 20
            request.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 16_6 like Mac OS X) AppleWebKit/605.1.15",
                             forHTTPHeaderField: "User-Agent")
            guard let (data, response) = try? await URLSession.shared.data(for: request),
                  (response as? HTTPURLResponse)?.statusCode == 200,
                  let script = String(data: data, encoding: .utf8),
                  script.count > 10000 else { continue }
            try? FileManager.default.createDirectory(at: dirURL, withIntermediateDirectories: true)
            try? script.write(to: defaultScriptURL, atomically: true, encoding: .utf8)
            try? String(Date().timeIntervalSince1970)
                .write(to: defaultStampURL, atomically: true, encoding: .utf8)
            return script
        }
        return (cached?.count ?? 0) > 10000 ? cached : nil
    }

    private static func stamp(_ script: String) -> String {
        "\(script.count)-\(script.hashValue)"
    }

    /// 脚本头注释里的 @name/@version/@author 等。
    private static func parseHeader(_ script: String) -> (name: String, version: String, author: String, dict: [String: String]) {
        var dict: [String: String] = [:]
        for line in script.prefix(4000).components(separatedBy: "\n") {
            let trimmed = line.trimmingCharacters(in: CharacterSet(charactersIn: " /*\t"))
            guard trimmed.hasPrefix("@") else { continue }
            let parts = trimmed.dropFirst().split(separator: " ", maxSplits: 1)
            guard parts.count == 2 else { continue }
            dict[String(parts[0])] = String(parts[1]).trimmingCharacters(in: .whitespaces)
        }
        let name = dict["name"] ?? "自定义音源"
        var info = dict
        info["name"] = name
        info["version"] = dict["version"] ?? ""
        info["author"] = dict["author"] ?? ""
        info["description"] = dict["description"] ?? ""
        info["homepage"] = dict["homepage"] ?? ""
        info["rawScript"] = script
        return (name, dict["version"] ?? "", dict["author"] ?? "", info)
    }

    /// 组脚本要的 musicInfo：平台歌曲把柄必须对版，歌名歌手原样给。
    private static func musicInfo(for song: FoundSong, platform: String) -> [String: Any] {
        let seconds = max(0, Int(song.duration.rounded()))
        var info: [String: Any] = [
            "name": song.title,
            "singer": song.artist,
            "albumName": song.albumName,
            "interval": String(format: "%02d:%02d", seconds / 60, seconds % 60),
            "source": platform,
            "img": song.img,
            "albumId": song.albumID,
            "types": [] as [Any],
            "_types": [:] as [String: Any],
            "typeUrl": [:] as [String: Any],
        ]
        switch platform {
        case "wy":
            info["songmid"] = song.netID > 0 ? "\(song.netID)" : song.songmid
        case "tx":
            info["songmid"] = song.songmid
            info["strMediaMid"] = song.mediaMid.isEmpty ? song.songmid : song.mediaMid
            info["songId"] = song.songId
        case "kg":
            info["hash"] = song.fileHash.uppercased()
            info["songmid"] = song.mixID.isEmpty ? song.fileHash.uppercased() : song.mixID
            info["albumAudioId"] = song.mixID
        case "kw":
            info["songmid"] = song.songmid
        case "mg":
            // 脚本优先用 songmid 而非 copyrightId，songmid 必须给 copyrightId
            // （老歌单里 songmid 存的是 songId，这里纠正过来）。
            info["songmid"] = song.copyrightId.isEmpty ? song.songmid : song.copyrightId
            info["copyrightId"] = song.copyrightId
            info["songId"] = song.songId
        default:
            info["songmid"] = song.songmid
        }
        return info
    }
}
