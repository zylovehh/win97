// CatalogMusicPlayer.swift
// 目录页内置歌单：播包里自带的一首歌 + 用户自己加的本地歌曲。
// 音量默认 10%（用户 2026-12-03 定）：播放器音量初始值就是 0.1，一打开就是 10%，
// 不是满格；歌单里有音量滑块，随时调大调小，只影响这一次进 App；
// 音量不存起来，每次进 App 都回到 10%。
// 播放用 AVAudioPlayer；音量表（isMeteringEnabled）驱动音乐按钮的跳动。
// 断点续播：切后台 / 退出时把当前那首歌 + 播到的位置存下来，进软件接着播。

import AVFoundation
import CryptoKit
import Foundation
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// 歌单里的一首歌：内置歌（包里自带）或本地歌（用户从文件里加进来的）。
struct PlaylistTrack: Identifiable, Equatable {
    let id: String
    var title: String
    var artist: String
    /// 秒；0 表示还不知道（本地歌读不到时长时）。
    var duration: TimeInterval
    /// 内置歌：包里的文件名（如 "Listening for the Weather-Bic Runga.m4a"）。
    /// 本地歌：Documents/LocalMusic/ 里的文件名。
    let fileName: String
    let isBuiltIn: Bool
    /// 本地歌去重用（文件内容的 SHA256）；内置歌为空。
    let sha256: String
    /// 配置歌的远程地址（version.json 的 music 节）；内置/本地歌为 nil。
    /// 配置歌先下到 Documents/RemoteMusic/ 缓存再播。
    var remoteURL: String? = nil
    /// 专辑封面地址（配置歌/内置歌）；本地歌优先读文件里自带的封面。
    var artworkURL: String? = nil

    /// 时长文案（3:13 这种）；不知道就显示“–:––”。
    var durationText: String {
        guard duration > 0 else { return "–:––" }
        let total = Int(duration.rounded())
        return "\(total / 60):\(String(format: "%02d", total % 60))"
    }
}

/// 播放模式：循环播放（默认）、单曲循环、随机播放。点一下换一种，轮着切。
/// 三种模式对整个歌单都起作用（内置歌 + 本地歌）；每次进 App 都回到默认的循环播放。
enum PlayMode {
    /// 循环播放：一首接一首播，播到最后回到第一首（默认）。
    case repeatAll
    /// 单曲循环：一首歌播完再播同一首。
    case repeatOne
    /// 随机播放：歌单打乱顺序播，不连着播同一首。
    case shuffle

    var label: String {
        switch self {
        case .repeatAll: return "循环播放"
        case .repeatOne: return "单曲循环"
        case .shuffle: return "随机播放"
        }
    }

    var icon: String {
        switch self {
        case .repeatAll: return "repeat"
        case .repeatOne: return "repeat.1"
        case .shuffle: return "shuffle"
        }
    }

    /// 下一种模式：循环播放 → 单曲循环 → 随机播放 → 循环播放……
    var next: PlayMode {
        switch self {
        case .repeatAll: return .repeatOne
        case .repeatOne: return .shuffle
        case .shuffle: return .repeatAll
        }
    }
}

/// 本地歌索引：Documents/LocalMusic/index.json 里存的记录。
private struct LocalTrackRecord: Codable {
    var id: String
    var fileName: String
    var title: String
    var artist: String
    var duration: TimeInterval
    var sha256: String
}

/// 目录页的音乐播放器：内置一首歌 + 本地歌，播完自动下一首，循环播。
/// 音量默认 0.1（10%），不持久化——每次进 App 都回到 10%。
@MainActor
final class CatalogMusicPlayer: NSObject, ObservableObject, AVAudioPlayerDelegate {
    /// 默认音量 10%（用户 2026-12-03 定）。
    static let defaultVolume: Double = 0.1

    /// 内置歌单（包里自带的一首，真名真歌手）。
    /// 时长先写实测值（Listening for the Weather 208 秒），启动后从文件里再读一遍校对。
    @Published private(set) var builtInTracks: [PlaylistTrack] = [
        PlaylistTrack(id: "builtin-bmf", title: "BMF", artist: "SZA", duration: 180, fileName: "BMF-SZA.mp3", isBuiltIn: true, sha256: "", artworkURL: "https://is1-ssl.mzstatic.com/image/thumb/Music221/v4/50/fa/17/50fa1760-8a36-5cef-93bf-aab5b5257b18/196871766913.jpg/600x600bb.jpg"),
    ]
    /// 服务器配置的歌曲（version.json 的 music 节，打开 App 拉到存本地）；
    /// 排在歌单最前面，同名同歌手的内置歌被它顶掉不重复。
    /// 没配置时为空，歌单就用内置歌兜底（BMF 等）。
    @Published private(set) var configTracks: [PlaylistTrack] = []
    /// 用户加的本地歌（Documents/LocalMusic/ 里）。
    @Published private(set) var localTracks: [PlaylistTrack] = []
    /// 正在播的那首（没播时为 nil）。
    @Published private(set) var currentTrack: PlaylistTrack?
    /// 正在播为 true，暂停/停了为 false。
    @Published private(set) var isPlaying = false
    /// 当前音量（0...1），音乐按钮的跳动幅度就从这里来；改它就同步改播放器的音量。
    @Published var volume: Double = defaultVolume {
        didSet { player?.volume = Float(volume) }
    }
    /// 音量表读数（0...1）：放歌时约 0.03 秒刷一次，读真实平均/峰值电平；
    /// 停了就回 0，按钮停在原位。
    @Published private(set) var level: Double = 0
    /// 鼓点脉冲（0...1）：电平突然冲过最近一段的平均线时按冲出多少给值，不垫底——
    /// 强拍接近满格、弱拍只有一小截，随后在拍间快速落回接近 0，跳动才有起伏；
    /// 音乐按钮的跳幅和速度主要跟它走。
    @Published private(set) var beatPulse: Double = 0
    /// 平滑律动量（0...1）：跟整体响度慢慢起伏——强段高、弱段低，
    /// 起得稍快、落得慢，音乐按钮主要跟它走，跳得平缓不夸张；
    /// 鼓点脉冲只在上面轻轻点一下，不再主导跳幅。
    @Published private(set) var groove: Double = 0
    /// 鼓点计数：每抓到一个明显鼓点加一，按钮靠它左右换向、飘小音符。
    @Published private(set) var beatCount: Int = 0
    /// 波形相位：放歌时每刷一次电平就往前走一小步，歌单卡的波形条靠它
    /// 一根错一根地持续起伏；律动强走得快一点、弱走得慢一点。
    /// 没有它，响度一稳波形条就定在同一个高度，看着像动几下停了。
    @Published private(set) var wavePhase: Double = 0
    /// 播放进度（秒）：歌单卡片的进度条用，约 0.25 秒刷一次不抖。
    @Published private(set) var playbackPosition: TimeInterval = 0
    /// 当前歌的专辑封面：歌单转盘里转的就是它；读不到时为 nil，转盘退回音符样子。
    @Published private(set) var currentArtwork: UIImage?

    /// 拖进度条跳到指定秒数（没在播也能拖，拖完从那里接着播/停着）。
    func seek(to seconds: TimeInterval) {
        guard let player else { return }
        let clamped = min(max(seconds, 0), max(player.duration - 0.5, 0))
        player.currentTime = clamped
        playbackPosition = clamped
    }
    /// 播放模式（默认循环播放）：点歌单里的模式按钮换一种，轮着切；
    /// 不存起来，每次进 App 都回到默认的循环播放。
    @Published var playMode: PlayMode = .repeatAll

    private var player: AVAudioPlayer?
    private var meterTimer: Timer?
    /// 最近一段电平的慢平均线：鼓点就是电平突然冲过这条线。
    private var meterBaseline: Double = 0
    /// 最近一段峰值电平的慢平均线（分贝）：峰值突然高出它一截就是一拍。
    private var peakBaselineDB: Double = -30
    /// 上一个鼓点的时间：两个鼓点至少隔 0.14 秒，免得一拍里连打好几下。
    private var lastBeatAt = Date.distantPast
    private var localRecords: [LocalTrackRecord] = []
    /// 断点续播上次存盘的时间：播的时候每 5 秒存一次，别太频繁。
    private var lastResumeSaveAt = Date.distantPast

    /// 全部歌：配置歌在前，内置歌（同名的被配置歌顶掉）在中，本地歌在后。
    var allTracks: [PlaylistTrack] {
        let configKeys = Set(configTracks.map { "\($0.title)|\($0.artist)" })
        return configTracks
            + builtInTracks.filter { !configKeys.contains("\($0.title)|\($0.artist)") }
            + localTracks
    }

    /// 配置歌缓存文件夹：Documents/RemoteMusic/，不存在就建一个。
    private var remoteMusicDir: URL {
        let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("RemoteMusic", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// 把服务器配置的歌曲读进歌单（本地存的那份）。
    private func loadConfigTracks() {
        configTracks = MirrorConfig.music.enumerated().map { i, t in
            let ext = (URL(string: t.url)?.pathExtension).flatMap { $0.isEmpty ? nil : $0 } ?? "mp3"
            return PlaylistTrack(id: "config-\(i)-\(t.title)", title: t.title, artist: t.artist,
                                 duration: t.duration ?? 0, fileName: "config-\(i).\(ext)",
                                 isBuiltIn: false, sha256: "", remoteURL: t.url, artworkURL: t.artwork)
        }
    }

    /// 本地歌文件夹：Documents/LocalMusic/，不存在就建一个。
    private var localMusicDir: URL {
        let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("LocalMusic", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// 本地歌索引文件：Documents/LocalMusic/index.json。
    private var localIndexURL: URL { localMusicDir.appendingPathComponent("index.json") }

    override init() {
        super.init()
        // 播歌要走播放声道：静音键拨了也能播。
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .default)
        loadConfigTracks()
        loadLocalTracks()
        // 打开 App 拉一次服务器配置（version.json），拉到新歌单就刷新；
        // 拉不到就用本地存的/内置歌兜底，不挡播放。
        Task { [weak self] in
            _ = await UpdateChecker.fetchRemoteVersion()
            self?.loadConfigTracks()
        }
        // 切后台 / 被电话打断时，把当前那首歌 + 播到的位置存下来（断点续播用）。
        NotificationCenter.default.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.saveResumeState() }
        }
        NotificationCenter.default.addObserver(forName: UIApplication.willResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.saveResumeState() }
        }
        // 内置歌的时长以文件里实际读到的为准（写死的 211 只是先顶着，
        // 读不到就继续用它俩，不让歌单里出现“–:––”）。
        Task { [weak self] in await self?.refreshBuiltInDurations() }
    }

    deinit {
        meterTimer?.invalidate()
        player?.stop()
    }

    // MARK: - 播放控制

    /// 进软件就自己放：只在本次启动里放一次。
    /// 先看上次有没有没播完的歌（断点续播）：有就接着从那个位置播；
    /// 上次那首播完了、或者没存下来过，就跟以前一样从第一首播。
    private var didAutoplay = false
    func autoplayIfNeeded() {
        guard !didAutoplay else { return }
        didAutoplay = true
        guard player == nil || !(player?.isPlaying ?? false) else { return }
        if let (track, position) = savedResume(),
           let idx = allTracks.firstIndex(where: { $0.id == track.id }) {
            playTrack(at: idx, startPosition: position)
            return
        }
        if let first = allTracks.first { play(first) }
    }

    /// 点歌单里的一首就播它；点正在播的那首是暂停/续播（不从头重播）。
    func play(_ track: PlaylistTrack) {
        if currentTrack?.id == track.id {
            togglePlayPause()
            return
        }
        guard let index = allTracks.firstIndex(where: { $0.id == track.id }) else { return }
        playTrack(at: index)
    }

    /// 暂停/续播：没播过任何歌时从第一首开始播；停掉后按的那首就从那首续播。
    func togglePlayPause() {
        if let player, player.isPlaying {
            player.pause()
            isPlaying = false
            resetMeter()
            stopMetering()
        } else if let player {
            player.play()
            isPlaying = true
            startMetering()
        } else if let current = currentTrack,
                  let idx = allTracks.firstIndex(where: { $0.id == current.id }) {
            playTrack(at: idx)
        } else if let first = allTracks.first {
            play(first)
        }
    }

    /// 点一下换一种播放模式：循环播放 → 单曲循环 → 随机播放 → 循环播放……
    func cyclePlayMode() {
        playMode = playMode.next
    }

    /// 下一首（播完自动下一首也走这里，按当前模式走）：
    /// 循环播放播到最后回到第一首；单曲循环再播同一首；随机播放随机挑一首。
    func playNext() {
        guard !allTracks.isEmpty else { return }
        switch playMode {
        case .repeatOne:
            // 单曲循环：再播同一首（没在播就从第一首开始）。
            if let current = currentTrack,
               let idx = allTracks.firstIndex(where: { $0.id == current.id }) {
                playTrack(at: idx)
            } else if let first = allTracks.first {
                play(first)
            }
        case .shuffle:
            // 随机播放：随机挑一首；多于一首时不连着播同一首。
            let current = currentTrack.flatMap { track in allTracks.firstIndex(where: { $0.id == track.id }) }
            var next = Int.random(in: 0..<allTracks.count)
            if allTracks.count > 1 {
                while next == current { next = Int.random(in: 0..<allTracks.count) }
            }
            playTrack(at: next)
        case .repeatAll:
            let current = currentTrack.flatMap { track in allTracks.firstIndex(where: { $0.id == track.id }) } ?? -1
            playTrack(at: (current + 1) % allTracks.count)
        }
    }

    /// 上一首（播到第一首就回到最后一首）。
    func playPrevious() {
        guard !allTracks.isEmpty else { return }
        let current = currentTrack.flatMap { track in allTracks.firstIndex(where: { $0.id == track.id }) } ?? 0
        playTrack(at: (current - 1 + allTracks.count) % allTracks.count)
    }

    /// 彻底停掉（不保留当前歌，下次播从第一首开始；断点续播的存盘也清掉）。
    func stop() {
        stopMetering()
        player?.stop()
        player = nil
        isPlaying = false
        currentTrack = nil
        currentArtwork = nil
        resetMeter()
        UserDefaults.standard.removeObject(forKey: "win97-last-track-id")
        UserDefaults.standard.removeObject(forKey: "win97-last-position")
    }

    // MARK: - 断点续播

    /// 把当前那首歌 + 播到的位置（秒）存下来（普通设置里，键名 win97- 开头）。
    /// 播完了的（离结尾不到 3 秒）不存——下次进软件就从第一首播。
    /// 切后台、被电话打断、播的时候每 5 秒都会调一次。
    func saveResumeState() {
        guard let track = currentTrack else { return }
        let position: TimeInterval = player?.currentTime ?? 0
        if track.duration > 3, position >= track.duration - 3 {
            UserDefaults.standard.removeObject(forKey: "win97-last-track-id")
            UserDefaults.standard.removeObject(forKey: "win97-last-position")
            return
        }
        UserDefaults.standard.set(track.id, forKey: "win97-last-track-id")
        UserDefaults.standard.set(position, forKey: "win97-last-position")
    }

    /// 读存下来的断点：歌找不到了（本地文件被删了）就返回 nil，
    /// 调用方跳过它、从第一首播；上次那首播完了（离结尾不到 3 秒）也返回 nil。
    private func savedResume() -> (track: PlaylistTrack, position: TimeInterval)? {
        guard let id = UserDefaults.standard.string(forKey: "win97-last-track-id"),
              !id.isEmpty,
              let track = allTracks.first(where: { $0.id == id }) else { return nil }
        let position = max(0, UserDefaults.standard.double(forKey: "win97-last-position"))
        if track.duration > 3, position >= track.duration - 3 { return nil }
        return (track, position)
    }

    /// 播的时候每 5 秒存一次断点（太频繁没必要）。
    private func maybeSaveResume() {
        let now = Date()
        guard now.timeIntervalSince(lastResumeSaveAt) >= 5 else { return }
        lastResumeSaveAt = now
        saveResumeState()
    }

    // MARK: - 内部播放

    /// 按下标播一首：文件没了（本地歌被删了）就跳过、播下一首；
    /// 全都播不了就停掉，不让界面卡在“正在播”上。
    /// startPosition 大于 0 时从那个位置开始播（断点续播用）。
    private func playTrack(at index: Int, startPosition: TimeInterval = 0) {
        guard !allTracks.isEmpty else { return }
        var idx = index % allTracks.count
        var tried = 0
        while tried < allTracks.count {
            let track = allTracks[idx]
            if let url = url(for: track), FileManager.default.fileExists(atPath: url.path) {
                startPlayer(with: url, track: track, startPosition: startPosition)
                return
            }
            // 配置歌还没缓存：先下载，好了再播；下不下来就跳下一首。
            if let remote = track.remoteURL, let remoteURL = URL(string: remote),
               let dest = url(for: track) {
                let nextIdx = (idx + 1) % allTracks.count
                Task { [weak self] in
                    guard let self else { return }
                    if let (tmp, response) = try? await URLSession.shared.download(from: remoteURL),
                       (response as? HTTPURLResponse)?.statusCode == 200 {
                        try? FileManager.default.removeItem(at: dest)
                        if (try? FileManager.default.moveItem(at: tmp, to: dest)) != nil {
                            self.startPlayer(with: dest, track: track, startPosition: startPosition)
                            return
                        }
                    }
                    if self.allTracks.count > 1 { self.playTrack(at: nextIdx) } else { self.stop() }
                }
                return
            }
            idx = (idx + 1) % allTracks.count
            tried += 1
        }
        stop()
    }

    /// 真正起播放器：建 AVAudioPlayer、开音量表、设音量（默认 10%）、开始播。
    /// startPosition 大于 0 时先跳到那个位置再播（断点续播用）。
    private func startPlayer(with url: URL, track: PlaylistTrack, startPosition: TimeInterval = 0) {
        stopMetering()
        resetMeter()
        player?.stop()
        guard let newPlayer = try? AVAudioPlayer(contentsOf: url) else {
            stop()
            return
        }
        newPlayer.isMeteringEnabled = true
        newPlayer.volume = Float(volume)
        newPlayer.delegate = self
        newPlayer.prepareToPlay()
        if startPosition > 0 {
            newPlayer.currentTime = startPosition
        }
        newPlayer.play()
        player = newPlayer
        currentTrack = track
        isPlaying = true
        loadArtwork(for: track, fileURL: url)
        startMetering()
    }

    /// 一首歌播完了（系统回调，比轮询 currentTime 靠谱）：播完就按当前模式走下一首，
    /// 单曲循环就再播同一首；没播完就断了（电话打断）的不跳，停住。
    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        guard flag else { return }
        Task { @MainActor in self.playNext() }
    }

    /// 读专辑封面：先读音频文件里自带的（本地歌多半有），没有再按封面地址下。
    /// 后台读，不卡播放；读回来时歌已经切走就丢掉，不串封面。
    private func loadArtwork(for track: PlaylistTrack, fileURL: URL) {
        currentArtwork = nil
        let artworkURL = track.artworkURL.flatMap(URL.init(string:))
        Task { [weak self] in
            var image: UIImage?
            let asset = AVURLAsset(url: fileURL)
            if let metadata = try? await asset.load(.commonMetadata) {
                for item in metadata where item.commonKey == .commonKeyArtwork {
                    if let data = try? await item.load(.dataValue) {
                        image = UIImage(data: data)
                        break
                    }
                }
            }
            if image == nil, let artworkURL,
               let (data, response) = try? await URLSession.shared.data(from: artworkURL),
               (response as? HTTPURLResponse)?.statusCode == 200 {
                image = UIImage(data: data)
            }
            guard let self, self.currentTrack?.id == track.id else { return }
            self.currentArtwork = image
        }
    }

    /// 一首歌的音频文件地址：内置歌走包里，本地歌走 Documents/LocalMusic/。
    private func url(for track: PlaylistTrack) -> URL? {
        if track.remoteURL != nil {
            return remoteMusicDir.appendingPathComponent(track.fileName)
        }
        if track.isBuiltIn {
            return Bundle.main.url(
                forResource: (track.fileName as NSString).deletingPathExtension,
                withExtension: (track.fileName as NSString).pathExtension)
        }
        return localMusicDir.appendingPathComponent(track.fileName)
    }

    // MARK: - 音量表（音乐按钮跳动 + 播完自动下一首 + 断点续播存盘）

    /// 约 0.03 秒刷一次音量表（约每秒 33 次），才跟得上鼓点；
    /// 旧的 0.08 秒一刷，鼓点早就过去了，跳起来像固定节奏。
    private func startMetering() {
        stopMetering()
        meterTimer = Timer.scheduledTimer(withTimeInterval: 0.03, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.updateMeter() }
        }
    }

    private func stopMetering() {
        meterTimer?.invalidate()
        meterTimer = nil
    }

    /// 电平清零：暂停/停歌/没歌时按钮立刻静止，不留余跳。
    private func resetMeter() {
        level = 0
        beatPulse = 0
        groove = 0
        meterBaseline = 0
        peakBaselineDB = -30
    }

    /// 刷一次音量表：播着就读分贝换算成 0...1；不播了就停住（中途断了：电话打断、
    /// 切后台被停）。播完自动下一首走系统回调 audioPlayerDidFinishPlaying，
    /// 这里不再轮询 currentTime 去猜播没播完——轮询不准，播完会漏跳、播一首就停。
    /// 播着的时候每 5 秒存一次断点。
    private func updateMeter() {
        guard let player else {
            resetMeter()
            return
        }
        if !player.isPlaying {
            resetMeter()
            isPlaying = false
            stopMetering()
            return
        }
        player.updateMeters()
        // 电平读数是歌曲本身的响度，不随播放音量变小——上一版按音量一成
        // 给读数加了 20 分贝，响段直接顶到满格封顶，律动量收敛成常数，
        // 按钮定住不动、鼓点也抓不到（2026-12-18 真机）。不加补偿。
        // 所有声道都读，取最响的那个：平均电平看整体响度，峰值电平抓鼓点。
        // 换算区间按歌曲实际电平收窄：平均 -42...-6dB、峰值 -30...0dB，
        // 强弱段的差别才拉得开；旧的 -55...0 太宽，响段全挤在顶上不动。
        var avgDB: Float = -160
        var peakDB: Float = -160
        for ch in 0..<max(1, player.numberOfChannels) {
            avgDB = max(avgDB, player.averagePower(forChannel: ch))
            peakDB = max(peakDB, player.peakPower(forChannel: ch))
        }
        func norm(_ db: Float, floor: Double, ceil: Double) -> Double {
            let v = min(1, max(0, (Double(db) - floor) / (ceil - floor)))
            return v * v * (3 - 2 * v)
        }
        let raw = min(1, norm(avgDB, floor: -42, ceil: -6) * 0.55
                        + norm(peakDB, floor: -30, ceil: 0) * 0.45)
        // 快起慢落：鼓点一来立刻冲上去，落下稍慢一点，跳动才有弹性又不碎抖。
        if raw > level {
            level = level * 0.2 + raw * 0.8
        } else {
            level = max(raw, level * 0.82)
        }
        // 平滑律动：目标跟响度走（太小声压到 0），每 0.03 秒只挪一小步——
        // 往上挪三成（约 0.1 秒跟上强段），往下只挪半成多（约半秒慢慢落），
        // 强弱段之间是平缓起伏，不是逐拍蹦。
        // raw 按新区间算常在 0.45...0.95：目标从 0.35 起算、0.9 满格，
        // 弱段落得下、强段顶得上，不再一响就封顶定住。
        let grooveTarget = min(1, max(0, (raw - 0.35) / 0.55))
        groove += (grooveTarget - groove) * (grooveTarget > groove ? 0.30 : 0.055)
        // 波形相位持续往前走：强段走快、弱段走慢，波形条一直起伏不停。
        wavePhase += 0.22 + groove * 0.3 + beatPulse * 0.12
        // 抓鼓点：电平突然高出最近一段的平均线一截，就是一拍。
        // 脉冲不垫底、跟冲出多少成正比：绝对冲出量算一部分，再按相对平均线
        // 冲出多少算一部分——安静段的强拍也跳得高，响段的弱拍只小跳；
        // 强拍接近满格、弱拍一小截，没冲出就不跳，起伏才拉得开。
        let onset = raw - meterBaseline
        meterBaseline += (raw - meterBaseline) * 0.02
        // 峰值分贝也抓一遍：响段 raw 容易贴顶、冲出量小，但峰值分贝
        // 鼓点那一下仍会跳高几分贝，两种抓法有一边抓到就算一拍。
        let peakOnsetDB = Double(peakDB) - peakBaselineDB
        peakBaselineDB += (Double(peakDB) - peakBaselineDB) * 0.03
        let now = Date()
        let rawBeat = onset > 0.025 && raw > 0.08
        let peakBeat = peakOnsetDB > 3 && peakDB > -25
        if (rawBeat || peakBeat), now.timeIntervalSince(lastBeatAt) >= 0.14 {
            lastBeatAt = now
            let relative = onset / max(0.14, meterBaseline * 0.5)
            beatPulse = min(1, max(onset * 3.0 + relative * 0.45,
                                   0.45 + peakOnsetDB / 12))
            beatCount += 1
        } else if raw > 0.15, now.timeIntervalSince(lastBeatAt) > 1.5 {
            // 保底拍：播着歌却一秒半没抓到鼓点（电平太稳/太响贴顶），
            // 也轻轻点一下、飘一个音符，按钮绝不许看着像死了一样不动。
            lastBeatAt = now
            beatPulse = max(beatPulse, 0.55)
            beatCount += 1
        } else {
            // 拍间回落放慢：每 0.03 秒落到八成八，约半秒落到一成上下，
            // 跟律动量一起平缓起伏，不逐拍硬蹦。
            beatPulse *= 0.88
            if beatPulse < 0.01 { beatPulse = 0 }
        }
        if abs(player.currentTime - playbackPosition) > 0.25 {
            playbackPosition = player.currentTime
        }
        maybeSaveResume()
    }

    // MARK: - 内置歌时长

    /// 从包里实际读一首内置歌的时长，读到就替换写死的那个数，读不到就留着写死的。
    private func refreshBuiltInDurations() async {
        for i in builtInTracks.indices {
            let track = builtInTracks[i]
            guard let url = url(for: track) else { continue }
            let (_, _, duration) = await Self.readMetadata(for: url)
            if duration > 0, abs(duration - track.duration) > 1 {
                builtInTracks[i].duration = duration
            }
        }
    }

    /// 读一个音频文件的歌名/歌手/时长（读不到的返回 nil/0，调用方用文件名顶上）。
    /// 注意：这里不用 asset.load(KeyPath) 那套异步取法——它在真机编译器上会报
    /// “failed to produce diagnostic” 编不过；本地文件直接读属性就能拿到，
    /// 读不到就回 nil/0，不崩。
    private static func readMetadata(for url: URL) async -> (title: String?, artist: String?, duration: TimeInterval) {
        let asset = AVURLAsset(url: url)
        var title: String?
        var artist: String?
        let metadata = asset.commonMetadata
        title = metadata.first { $0.commonKey == AVMetadataKey.commonKeyTitle }?.stringValue
        artist = metadata.first { $0.commonKey == AVMetadataKey.commonKeyArtist }?.stringValue
        var duration: TimeInterval = 0
        let seconds = CMTimeGetSeconds(asset.duration)
        if seconds.isFinite, seconds > 0 { duration = seconds }
        return (title, artist, duration)
    }

    // MARK: - 本地歌（Documents/LocalMusic/）

    /// 启动时读本地歌索引：文件没了的条目直接清掉（播到时也不用再跳过），
    /// 索引文件坏了就当没有本地歌，不崩。
    private func loadLocalTracks() {
        guard let data = try? Data(contentsOf: localIndexURL),
              let records = try? JSONDecoder().decode([LocalTrackRecord].self, from: data) else {
            localRecords = []
            localTracks = []
            return
        }
        let fm = FileManager.default
        let kept = records.filter { fm.fileExists(atPath: localMusicDir.appendingPathComponent($0.fileName).path) }
        if kept.count != records.count {
            localRecords = kept
            saveLocalIndex()
        } else {
            localRecords = records
        }
        localTracks = localRecords.map {
            PlaylistTrack(id: $0.id, title: $0.title, artist: $0.artist, duration: $0.duration,
                          fileName: $0.fileName, isBuiltIn: false, sha256: $0.sha256)
        }
    }

    private func saveLocalIndex() {
        guard let data = try? JSONEncoder().encode(localRecords) else { return }
        try? data.write(to: localIndexURL, options: .atomic)
    }

    /// 从文件选择器加一首本地歌：拷进 Documents/LocalMusic/，读歌名歌手时长加进歌单。
    /// 返回一句人话结果（歌单里显示）：加好了、已在歌单里了、读不出来。
    func addLocalSong(from pickedURL: URL) async -> String {
        guard let data = try? Data(contentsOf: pickedURL), !data.isEmpty else {
            return "这首歌没读到，重新选一次。"
        }
        // 先认是不是能播的音频：AVAudioPlayer 建不出来就不是音频，别往歌单里加。
        guard (try? AVAudioPlayer(data: data)) != nil else {
            return "这不是能播的音频文件，换一首试试。"
        }
        // 按文件内容去重：同一首再加就提示已在歌单里，不重复拷。
        let hash = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        if localRecords.contains(where: { $0.sha256 == hash }) {
            return "这首已经在歌单里了。"
        }
        // 文件名：用原来的名字，重名就加个数字，不覆盖已有的。
        let base = pickedURL.deletingPathExtension().lastPathComponent
        let ext = pickedURL.pathExtension.isEmpty ? "mp3" : pickedURL.pathExtension
        var fileName = "\(base).\(ext)"
        var n = 2
        while FileManager.default.fileExists(atPath: localMusicDir.appendingPathComponent(fileName).path) {
            fileName = "\(base) \(n).\(ext)"
            n += 1
        }
        let dest = localMusicDir.appendingPathComponent(fileName)
        do {
            try data.write(to: dest, options: .atomic)
        } catch {
            return "没存下来：\(error.localizedDescription)"
        }
        // 读歌名歌手时长：标签里没有就用文件名当歌名、歌手写“本地歌曲”。
        let (metaTitle, metaArtist, duration) = await Self.readMetadata(for: dest)
        let title: String
        if let metaTitle, !metaTitle.isEmpty {
            title = metaTitle
        } else {
            title = base
        }
        let artist: String
        if let metaArtist, !metaArtist.isEmpty {
            artist = metaArtist
        } else {
            artist = "本地歌曲"
        }
        let record = LocalTrackRecord(id: UUID().uuidString, fileName: fileName,
                                      title: title, artist: artist, duration: duration, sha256: hash)
        localRecords.append(record)
        saveLocalIndex()
        localTracks = localRecords.map {
            PlaylistTrack(id: $0.id, title: $0.title, artist: $0.artist, duration: $0.duration,
                          fileName: $0.fileName, isBuiltIn: false, sha256: $0.sha256)
        }
        return "已加进歌单。"
    }

    /// 左滑删一首本地歌：从歌单里拿掉，文件也从 Documents/LocalMusic/ 里删掉；
    /// 正在播的那首被删了就停掉（点别的歌再播）。内置歌不让删（包里自带的，删了就没了）。
    func removeLocalSong(_ track: PlaylistTrack) {
        guard !track.isBuiltIn else { return }
        if currentTrack?.id == track.id { stop() }
        if let record = localRecords.first(where: { $0.id == track.id }) {
            try? FileManager.default.removeItem(at: localMusicDir.appendingPathComponent(record.fileName))
        }
        localRecords.removeAll { $0.id == track.id }
        saveLocalIndex()
        localTracks = localRecords.map {
            PlaylistTrack(id: $0.id, title: $0.title, artist: $0.artist, duration: $0.duration,
                          fileName: $0.fileName, isBuiltIn: false, sha256: $0.sha256)
        }
    }

}

// MARK: - 歌单（点音乐按钮弹出来的 sheet）

/// 歌单：第一个正在播放卡里带播放控制（循环播放 / 上一曲 / 暂停 / 下一曲），下面是内置歌单
/// （内置一首 + 本地歌合一组，本地歌左滑能删、内置歌不给删）、
/// 添加本地歌曲、音量滑块（默认 10%，每次进 App 都回到 10%）。
struct CatalogPlaylistView: View {
    @ObservedObject var player: CatalogMusicPlayer
    @Environment(\.dismiss) private var dismiss
    @State private var showingAudioPicker = false
    @State private var addMessage = ""

    var body: some View {
        NavigationStack {
            List {
                Section {
                    nowPlayingCard
                        .listRowBackground(Color.clear)
                        .listRowInsets(EdgeInsets(top: 6, leading: 4, bottom: 6, trailing: 4))
                }
                // 内置歌单：内置一首在前，本地歌在后，合在一组里；
                // 本地歌下面那行小字还标“本地歌曲”，能认出来。
                // 左滑删除只给本地歌：内置一首不给删。
                Section("内置歌单") {
                    ForEach(player.allTracks) { track in
                        if track.isBuiltIn {
                            trackRow(track)
                        } else {
                            trackRow(track)
                                // 左滑删除：往左一滑出红色的“删除”，点一下（或滑到底）就删掉，
                                // 文件也一起删；删光了本地歌，这组里就只剩内置一首。
                                .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                                    Button(role: .destructive) {
                                        player.removeLocalSong(track)
                                    } label: {
                                        Label("删除", systemImage: "trash")
                                    }
                                }
                        }
                    }
                }
                Section {
                    Button {
                        showingAudioPicker = true
                    } label: {
                        Label("添加本地歌曲", systemImage: "plus.circle")
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .playlistGlassCapsule(horizontalPadding: 14, interactive: false)
                    }
                    .buttonStyle(PolishPressStyle())
                    .listRowBackground(Color.clear)
                    if !addMessage.isEmpty {
                        Text(addMessage)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .listRowBackground(Color.white.opacity(0.10))
                    }
                }
                Section {
                    HStack(spacing: 12) {
                        Image(systemName: "speaker.fill")
                            .foregroundStyle(.secondary)
                        Slider(value: $player.volume, in: 0...1)
                        Image(systemName: "speaker.wave.3.fill")
                            .foregroundStyle(.secondary)
                        Text("\(Int(player.volume * 100))%")
                            .font(.caption)
                            .frame(width: 36, alignment: .trailing)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(Color.white.opacity(0.08), in: Capsule())
                    // 静态透镜高光：滑块拖动时不跟手，免得整行偏折影响调音量。
                    .lensGlass(Capsule(), interactive: false)
                    .listRowBackground(Color.clear)
                } header: {
                    Text("音量")
                } footer: {
                    Text("每次进 App 默认回到 10%。")
                }
            }
            // 液态玻璃：列表底色去掉，整张 sheet 透出后边的目录。
            .scrollContentBackground(.hidden)
            .toolbarBackground(.hidden, for: .navigationBar)
            .navigationTitle("歌单")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    // 标题按钮跟歌单卡一样半透明玻璃：不走系统实心底，
                    // 拉大拉小都透出后边的目录，边缘一道发丝高光认得出是按钮。
                    Button { dismiss() } label: {
                        Text("完成")
                            .font(.body.weight(.medium))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 8)
                            // 真液态玻璃一层就够，不再叠白底和描边。
                            .modifier(LiquidGlassBar())
                    }
                    .buttonStyle(PolishPressStyle())
                }
            }
            .sheet(isPresented: $showingAudioPicker) {
                DocumentPicker(contentTypes: [.audio]) { url in
                    Task { addMessage = await player.addLocalSong(from: url) }
                }
            }        }
        // 拉大档不用 .large：系统到大档会把玻璃底换成不透明黑。
        // 停在 92% 高度，拉大了还是半透明玻璃，透出后边的目录。
        .presentationDetents([.medium, .fraction(0.92)])
        .presentationDragIndicator(.visible)
        .modifier(SheetGlassBackground())
    }

    /// 歌单里的一行：歌名+歌手+时长；正在播的那首右边有个蓝色声波，
    /// 播着的时候三根竖条上下跳动，停了就定住不动（不消失）。
    /// 点正在播的那首就暂停/续播，点别的就切过去播。
    private func trackRow(_ track: PlaylistTrack) -> some View {
        Button {
            player.play(track)
        } label: {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(track.title)
                        .font(.subheadline)
                    Text(track.artist)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if player.currentTrack?.id == track.id {
                    PlayingEqualizer(isPlaying: player.isPlaying)
                }
                Text(track.durationText)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .buttonStyle(PolishPressStyle())
        .listRowBackground(player.currentTrack?.id == track.id
                           ? ThemeManager.shared.accentColor.opacity(0.22) : Color.white.opacity(0.10))
        .accessibilityLabel("\(track.title)，\(track.artist)\(player.currentTrack?.id == track.id ? "，正在播放" : "")")
    }

    /// 播放控制：四个按钮并排——播放模式（只留图标：循环/单曲循环/随机，
    /// 点一下换一种，图标会变）、上一曲、暂停/续播、下一曲；
    /// 对整个歌单都起作用（内置歌 + 本地歌），放在正在播放卡里。
    /// 上一曲箭头朝左、字在右；下一曲字在左、箭头朝右，别画反。
    /// 暂停键夹在上一曲和下一曲中间：播着显示暂停、停了显示播放。
    private var playbackControls: some View {
        HStack(spacing: 6) {
            Button {
                player.cyclePlayMode()
            } label: {
                Image(systemName: player.playMode.icon)
                    .frame(maxWidth: .infinity)
                    .playlistGlassCapsule()
            }
            .buttonStyle(PolishPressStyle())
            .accessibilityLabel("播放模式：\(player.playMode.label)")
            Button {
                player.playPrevious()
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "backward.end.fill")
                    Text("上一曲")
                }
                .frame(maxWidth: .infinity)
                .playlistGlassCapsule()
            }
            .buttonStyle(PolishPressStyle())
            Button {
                player.togglePlayPause()
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                    Text(player.isPlaying ? "暂停" : "播放")
                }
                .frame(maxWidth: .infinity)
                .playlistGlassCapsule()
            }
            .buttonStyle(PolishPressStyle())
            Button {
                player.playNext()
            } label: {
                HStack(spacing: 6) {
                    Text("下一曲")
                    Image(systemName: "forward.end.fill")
                }
                .frame(maxWidth: .infinity)
                .playlistGlassCapsule()
            }
            .buttonStyle(PolishPressStyle())
        }
        .font(.subheadline)
    }

    /// 正在播放卡：转盘 + 歌名歌手 + 跟节拍起伏的波形 + 可拖进度条 + 播放控制。
    private var nowPlayingCard: some View {
        let track = player.currentTrack
        let duration = max(track?.duration ?? 0, 1)
        return VStack(spacing: 12) {
            HStack(spacing: 14) {
                ZStack {
                    if let artwork = player.currentArtwork {
                        // 专辑封面裁成圆盘转：中间留个唱片孔，边缘一圈细亮边认轮廓。
                        Image(uiImage: artwork)
                            .resizable()
                            .scaledToFill()
                            .frame(width: 64, height: 64)
                            .clipShape(Circle())
                        Circle().stroke(.white.opacity(0.35), lineWidth: 1)
                        Circle().fill(.black.opacity(0.55)).frame(width: 14, height: 14)
                        Circle().stroke(.white.opacity(0.5), lineWidth: 1).frame(width: 14, height: 14)
                    } else {
                        Circle()
                            .fill(ThemeManager.shared.accentGradient)
                        Circle().fill(.black.opacity(0.35)).frame(width: 22, height: 22)
                        Image(systemName: "music.note")
                            .font(.system(size: 20, weight: .bold))
                            .foregroundStyle(.white)
                            .scaleEffect(1 + player.groove * 0.1 + player.beatPulse * 0.05)
                            .offset(y: -(player.groove * 2 + player.beatPulse))
                    }
                }
                .frame(width: 64, height: 64)
                .shadow(color: ThemeManager.shared.accentColor.opacity(0.45), radius: 14, y: 6)
                // 暂停停在当前角度不跳回正位，续播接着转。
                .rotationEffect(.degrees(player.playbackPosition * 18))
                .animation(.linear(duration: 0.3), value: player.playbackPosition)
                VStack(alignment: .leading, spacing: 3) {
                    Text(track?.title ?? "还没播放")
                        .font(.headline).lineLimit(1)
                    Text(track?.artist ?? "点下面任意一首开始")
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer()
            }
            // 彩色频率波形（照哥哥发的视频）：整排细条从左到右走彩虹色，
            // 大多是小点，左边一簇高条上下对称跳，强拍冲得高、弱段落回小点；
            // 高度跟真实电平律动量和鼓点走，每根错开相位，停歌回一排暗小点。
            GeometryReader { geo in
                let count = max(24, Int(geo.size.width / 5.5))
                HStack(alignment: .center, spacing: 3) {
                    ForEach(0..<count, id: \.self) { i in
                        let frac = Double(i) / Double(max(count - 1, 1))
                        // 主峰在左侧约两成处（视频里高条就在那），另两个小峰在中右。
                        let mainPeak = exp(-pow((frac - 0.20) / 0.045, 2))
                        let midPeak = exp(-pow((frac - 0.55) / 0.06, 2)) * 0.35
                        let sidePeak = exp(-pow((frac - 0.82) / 0.05, 2)) * 0.22
                        let envelope = mainPeak + midPeak + sidePeak
                        // 每根自己的相位和伪随机系数，跳起来不整齐划一。
                        let hash = abs(sin(Double(i) * 12.9898) * 43758.5453)
                            .truncatingRemainder(dividingBy: 1)
                        let sway = 0.55 + 0.45 * sin(player.wavePhase * 1.4
                            + Double(i) * 0.85 + hash * 6.28)
                        let drive = player.isPlaying
                            ? 0.15 + player.groove * 0.55 + player.beatPulse * 0.55
                            : 0
                        let wave = min(1, envelope * drive * sway
                            + (player.isPlaying ? hash * player.groove * 0.10 : 0))
                        Capsule()
                            .fill(Color(hue: (frac * 1.55).truncatingRemainder(dividingBy: 1),
                                        saturation: 0.75,
                                        brightness: player.isPlaying ? 1 : 0.45))
                            .frame(width: 2.5, height: max(3, 38 * wave))
                    }
                }
                .frame(width: geo.size.width, height: 38)
            }
            .frame(height: 38)
            .animation(.linear(duration: 0.05), value: player.wavePhase)
            .accessibilityHidden(true)
            VStack(spacing: 4) {
                Slider(
                    value: Binding(
                        get: { min(player.playbackPosition, duration) },
                        set: { player.seek(to: $0) }),
                    in: 0...duration)
                .tint(ThemeManager.shared.accentColor)
                .disabled(track == nil)
                HStack {
                    Text(timeText(player.playbackPosition))
                    Spacer()
                    Text(track?.durationText ?? "–:––")
                }
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(Color.white.opacity(0.06),
                        in: RoundedRectangle(cornerRadius: 16))
            // 静态透镜高光：拖进度时只留玻璃亮斑，不让整块跟着偏折。
            .lensGlass(RoundedRectangle(cornerRadius: 16), interactive: false)
            Divider().opacity(0.35)
            playbackControls
        }
        .padding(14)
        .polishCard(cornerRadius: 20)
    }

    private func timeText(_ seconds: TimeInterval) -> String {
        let total = Int(seconds.rounded())
        return "\(total / 60):\(String(format: "%02d", total % 60))"
    }
}

/// 正在播的声波：三根蓝色小竖条。播着的时候每根轮流上下跳动（错开一点，
/// 像波浪）；不播了就停在中等高度、不动。只在当前那首歌右边出现。
private struct PlayingEqualizer: View {
    let isPlaying: Bool

    var body: some View {
        HStack(alignment: .center, spacing: 2) {
            EqualizerBar(isPlaying: isPlaying, delay: 0)
            EqualizerBar(isPlaying: isPlaying, delay: 0.18)
            EqualizerBar(isPlaying: isPlaying, delay: 0.36)
        }
        .frame(height: 14)
    }
}

/// 声波里的一根竖条：播着时在 0.35 到 1 之间来回缩放（repeatForever），
/// 停了就回到 0.5 定住。delay 让三根错开，看起来像波浪在走。
private struct EqualizerBar: View {
    let isPlaying: Bool
    let delay: Double
    @State private var scale: CGFloat = 0.5

    var body: some View {
        RoundedRectangle(cornerRadius: 1)
            .fill(Color.accentColor)
            .frame(width: 3, height: 14)
            .scaleEffect(y: scale, anchor: .center)
            .onAppear {
                if isPlaying { start() }
            }
            .onChange(of: isPlaying) { _, playing in
                if playing { start() } else { stop() }
            }
    }

    private func start() {
        withAnimation(.easeInOut(duration: 0.45).repeatForever(autoreverses: true).delay(delay)) {
            scale = 1.0
        }
    }

    private func stop() {
        withAnimation(.easeOut(duration: 0.2)) {
            scale = 0.5
        }
    }
}

/// 歌单 sheet 底：半透明磨砂玻璃，透出后边的目录颜色，不全黑。
/// 明确给底，免得系统拉大时自己换成不透明黑；压一层淡淡的黑保字看得清。
private struct SheetGlassBackground: ViewModifier {
    func body(content: Content) -> some View {
        content.presentationBackground {
            ZStack {
                Rectangle().fill(.ultraThinMaterial)
                // 带一层主题色，歌单弹窗也跟主题风格走，仍透出后边目录。
                ThemeManager.shared.accentColor.opacity(0.14)
                Color.black.opacity(0.18)
            }
        }
    }
}

private extension View {
    /// 歌单里的真液态玻璃胶囊：里边清透不填白，折射 + 透镜高光跟指尖。
    /// 播放控制和添加本地歌曲共用，形状和透度保持一致。
    func playlistGlassCapsule(horizontalPadding: CGFloat = 6, interactive: Bool = true) -> some View {
        padding(.horizontal, horizontalPadding)
            .padding(.vertical, 9)
            .modifier(LiquidGlassBar(interactive: interactive))
    }
}
