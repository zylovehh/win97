// CatalogMusicPlayer.swift
// 目录页歌单：只留用户自己搜歌添加的在线歌 + 自己加的本地歌曲，不放默认歌。
// 音量默认 10%（用户 2026-12-03 定）：播放器音量初始值就是 0.1，一打开就是 10%，
// 不是满格；歌单里有音量滑块，随时调大调小，只影响这一次进 App；
// 音量不存起来，每次进 App 都回到 10%。
// 播放用 AVAudioPlayer；音量表（isMeteringEnabled）驱动音乐按钮的跳动。
// 断点续播：切后台 / 退出时把当前那首歌 + 播到的位置存下来，进软件接着播。

import AVFoundation
import CommonCrypto
import CryptoKit
import Foundation
import MediaPlayer
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// 歌单里的一首歌：在线歌（用户搜歌添加）或本地歌（用户从文件里加进来的）。
struct PlaylistTrack: Identifiable, Equatable {
    let id: String
    var title: String
    var artist: String
    /// 秒；0 表示还不知道（本地歌读不到时长时）。
    var duration: TimeInterval
    /// 本地歌：Documents/LocalMusic/ 里的文件名；在线歌为空。
    let fileName: String
    /// 本地歌为 true；在线歌为 false。两者都能左滑删。
    let isLocal: Bool
    /// 本地歌去重用（文件内容的 SHA256）；在线歌为空。
    let sha256: String
    /// 在线歌（搜歌添加）：只存歌名歌手和拿地址的把柄，点播时在线收听，不下载文件。
    var onlineSong: FoundSong? = nil
    var isOnline: Bool { onlineSong != nil }

    /// 时长文案（3:13 这种）；不知道就显示“–:––”。
    var durationText: String {
        guard duration > 0 else { return "–:––" }
        let total = Int(duration.rounded())
        return "\(total / 60):\(String(format: "%02d", total % 60))"
    }
}

/// 播放模式：循环播放（默认）、单曲循环、随机播放。点一下换一种，轮着切。
/// 三种模式对整个歌单都起作用（在线歌 + 本地歌）；每次进 App 都回到默认的循环播放。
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
/// 在线歌索引：只存把柄，播放时重新拿地址在线收听，不存音频文件。
private struct OnlineTrackRecord: Codable {
    var id: String
    var song: FoundSong
}

private struct LocalTrackRecord: Codable {
    var id: String
    var fileName: String
    var title: String
    var artist: String
    var duration: TimeInterval
    var sha256: String
}

/// 目录页的音乐播放器：只播用户自己添加的在线歌和本地歌，播完自动下一首，循环播。
/// 音量默认 0.1（10%），不持久化——每次进 App 都回到 10%。
@MainActor
final class CatalogMusicPlayer: NSObject, ObservableObject, AVAudioPlayerDelegate {
    /// 默认音量 10%（用户 2026-12-03 定）。
    static let defaultVolume: Double = 0.1

    /// 用户加的本地歌（Documents/LocalMusic/ 里）。
    @Published private(set) var localTracks: [PlaylistTrack] = []
    /// 用户搜歌添加的在线歌（在线收听，不下载文件）。
    @Published private(set) var onlineTracks: [PlaylistTrack] = []
    /// 正在播的那首（没播时为 nil）。
    @Published private(set) var currentTrack: PlaylistTrack?
    /// 正在播为 true，暂停/停了为 false。
    @Published private(set) var isPlaying = false
    /// 当前音量（0...1），音乐按钮的跳动幅度就从这里来；改它就同步改播放器的音量。
    @Published var volume: Double = defaultVolume {
        didSet { player?.volume = Float(volume); streamPlayer?.volume = Float(volume) }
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
        if let streamPlayer {
            let target = CMTime(seconds: max(0, seconds), preferredTimescale: 600)
            streamPlayer.seek(to: target)
            playbackPosition = max(0, seconds)
            return
        }
        guard let player else { return }
        let clamped = min(max(seconds, 0), max(player.duration - 0.5, 0))
        player.currentTime = clamped
        playbackPosition = clamped
    }
    /// 播放模式（默认循环播放）：点歌单里的模式按钮换一种，轮着切；
    /// 不存起来，每次进 App 都回到默认的循环播放。
    @Published var playMode: PlayMode = .repeatAll

    private var player: AVAudioPlayer?
    /// 在线收听播放器（搜歌添加的歌走它，边下边播不存文件）。
    private var streamPlayer: AVPlayer?
    private var streamEndObserver: NSObjectProtocol?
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

    /// 全部歌：只留用户自己添加的——本地歌在前，在线歌在后；不放默认歌。
    var allTracks: [PlaylistTrack] { localTracks + onlineTracks }

    /// 默认歌已去掉：清掉以前缓存下来的默认歌文件，歌单里不再出现；
    /// 用户自己添加的本地歌和在线歌不动。
    private func clearLegacyDefaultSongCache() {
        let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("RemoteMusic", isDirectory: true)
        try? FileManager.default.removeItem(at: dir)
        // 上次播的是默认歌的话，断点也清掉，别下次进来还想接着播它。
        if let id = UserDefaults.standard.string(forKey: "win97-last-track-id"),
           id.hasPrefix("config-") {
            UserDefaults.standard.removeObject(forKey: "win97-last-track-id")
            UserDefaults.standard.removeObject(forKey: "win97-last-position")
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
        clearLegacyDefaultSongCache()
        loadLocalTracks()
        loadOnlineTracks()
        // 记住上次那首和位置（哥哥定：下次进来还是自己听的那首接着听）：
        // 先把歌和进度摆回播放器，没暂停过就自动接着播（autoplayIfNeeded），
        // 手动暂停过就停在那首那位置，点播放接着听不从头。
        if let (track, position) = savedResume() {
            currentTrack = track
            playbackPosition = position
        }
        setupRemoteCommands()
        // 切后台 / 被电话打断时，把当前那首歌 + 播到的位置存下来（断点续播用）。
        NotificationCenter.default.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.saveResumeState() }
        }
        NotificationCenter.default.addObserver(forName: UIApplication.willResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.saveResumeState() }
        }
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
        // 上次手动暂停了就记住：这次进来不自动播，点播放才播。
        guard !UserDefaults.standard.bool(forKey: "win97-music-user-paused") else { return }
        guard !isPlaying else { return }
        if let (track, position) = savedResume(),
           let idx = allTracks.firstIndex(where: { $0.id == track.id }) {
            playTrack(at: idx, startPosition: position)
            return
        }
        if let first = allTracks.first { play(first) }
    }

    /// 点歌单里的一首就播它；点正在播的那首是暂停/续播（不从头重播）。
    func play(_ track: PlaylistTrack) {
        UserDefaults.standard.set(false, forKey: "win97-music-user-paused")
        if currentTrack?.id == track.id {
            togglePlayPause()
            return
        }
        guard let index = allTracks.firstIndex(where: { $0.id == track.id }) else { return }
        playTrack(at: index)
    }

    /// 暂停/续播：没播过任何歌时从第一首开始播；停掉后按的那首就从那首续播。
    func togglePlayPause() {
        if let streamPlayer {
            if isPlaying {
                streamPlayer.pause(); isPlaying = false
                UserDefaults.standard.set(true, forKey: "win97-music-user-paused")
                resetMeter(); stopMetering()
            } else {
                streamPlayer.play(); isPlaying = true
                UserDefaults.standard.set(false, forKey: "win97-music-user-paused")
                startMetering()
            }
            updateNowPlaying()
            return
        }
        if let player, player.isPlaying {
            player.pause()
            isPlaying = false
            UserDefaults.standard.set(true, forKey: "win97-music-user-paused")
            updateNowPlaying()
            resetMeter()
            stopMetering()
        } else if let player {
            player.play()
            isPlaying = true
            UserDefaults.standard.set(false, forKey: "win97-music-user-paused")
            updateNowPlaying()
            startMetering()
        } else if let current = currentTrack,
                  let idx = allTracks.firstIndex(where: { $0.id == current.id }) {
            // 恢复的上次那首：从记住的位置接着播，不从头。
            playTrack(at: idx, startPosition: playbackPosition)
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
        streamPlayer?.pause()
        streamPlayer = nil
        if let streamEndObserver { NotificationCenter.default.removeObserver(streamEndObserver) }
        streamEndObserver = nil
        isPlaying = false
        currentTrack = nil
        currentArtwork = nil
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        resetMeter()
        UserDefaults.standard.removeObject(forKey: "win97-last-track-id")
        UserDefaults.standard.removeObject(forKey: "win97-last-position")
    }

    // MARK: - 系统原生播放控制（锁屏/控制中心）

    /// 播放内核是系统 AVAudioPlayer；锁屏和控制中心用系统原生控件，
    /// 歌名/歌手/进度报给系统，播放暂停上下首走系统远程命令。
    /// 记住暂停等原有行为不变。
    private func setupRemoteCommands() {
        let center = MPRemoteCommandCenter.shared()
        center.playCommand.addTarget { [weak self] _ in
            Task { @MainActor in
                guard let self, !self.isPlaying else { return }
                self.togglePlayPause()
            }
            return .success
        }
        center.pauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in
                guard let self, self.isPlaying else { return }
                self.togglePlayPause()
            }
            return .success
        }
        center.nextTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.playNext() }
            return .success
        }
        center.previousTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.playPrevious() }
            return .success
        }
    }

    private func updateNowPlaying() {
        guard let track = currentTrack else {
            MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
            return
        }
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: track.title,
            MPMediaItemPropertyArtist: track.artist,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? 1.0 : 0.0,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: playbackPosition,
        ]
        if track.duration > 0 {
            info[MPMediaItemPropertyPlaybackDuration] = track.duration
        } else if let duration = player?.duration, duration > 0 {
            info[MPMediaItemPropertyPlaybackDuration] = duration
        }
        if let artwork = currentArtwork {
            info[MPMediaItemPropertyArtwork] = MPMediaItemArtwork(boundsSize: artwork.size) { _ in artwork }
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }

    // MARK: - 断点续播

    /// 把当前那首歌 + 播到的位置（秒）存下来（普通设置里，键名 win97- 开头）。
    /// 播完了的（离结尾不到 3 秒）不存——下次进软件就从第一首播。
    /// 切后台、被电话打断、播的时候每 5 秒都会调一次。
    func saveResumeState() {
        guard let track = currentTrack else { return }
        let position: TimeInterval = playbackPosition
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
            if let song = track.onlineSong {
                startOnlinePlayer(song: song, track: track, startPosition: startPosition)
                return
            }
            if let url = url(for: track), FileManager.default.fileExists(atPath: url.path) {
                startPlayer(with: url, track: track, startPosition: startPosition)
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
        streamPlayer?.pause(); streamPlayer = nil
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
        updateNowPlaying()
        loadArtwork(for: track, fileURL: url)
        startMetering()
    }

    /// 在线收听：每次点播重新拿播放地址（地址会过期），边下边播不存文件。
    private func startOnlinePlayer(song: FoundSong, track: PlaylistTrack, startPosition: TimeInterval = 0) {
        stopMetering(); resetMeter()
        player?.stop(); player = nil
        streamPlayer?.pause(); streamPlayer = nil
        currentTrack = track
        playbackPosition = startPosition
        Task { [weak self] in
            var remote = await OnlineSongFinder.playbackURL(for: song)
            if remote == nil {
                let alt = await OnlineSongFinder.searchAlternate(title: song.title, artist: song.artist, excluding: song.id)
                for candidate in alt {
                    if let url = await OnlineSongFinder.playbackURL(for: candidate) { remote = url; break }
                }
            }
            guard let self, self.currentTrack?.id == track.id else { return }
            guard let remote else {
                if self.allTracks.count > 1 { self.playNext() } else { self.stop() }
                return
            }
            let asset = AVURLAsset(url: remote, options: [
                "AVURLAssetHTTPHeaderFieldsKey": [
                    "User-Agent": "Mozilla/5.0 (iPhone; CPU iPhone OS 16_6 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Mobile/15E148",
                    "Referer": "https://www.kugou.com/",
                ],
            ])
            let item = AVPlayerItem(asset: asset)
            let stream = AVPlayer(playerItem: item)
            stream.volume = Float(self.volume)
            self.streamPlayer = stream
            if let old = self.streamEndObserver { NotificationCenter.default.removeObserver(old) }
            self.streamEndObserver = NotificationCenter.default.addObserver(
                forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.playNext() }
            }
            if startPosition > 0 {
                await stream.seek(to: CMTime(seconds: startPosition, preferredTimescale: 600))
            }
            stream.play()
            self.isPlaying = true
            self.currentArtwork = nil
            self.updateNowPlaying()
            self.startMetering()
        }
    }

    /// 一首歌播完了（系统回调，比轮询 currentTime 靠谱）：播完就按当前模式走下一首，
    /// 单曲循环就再播同一首；没播完就断了（电话打断）的不跳，停住。
    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        guard flag else { return }
        Task { @MainActor in self.playNext() }
    }

    /// 读专辑封面：读音频文件里自带的（本地歌多半有）。
    /// 后台读，不卡播放；读回来时歌已经切走就丢掉，不串封面。
    private func loadArtwork(for track: PlaylistTrack, fileURL: URL) {
        currentArtwork = nil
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
            guard let self, self.currentTrack?.id == track.id else { return }
            self.currentArtwork = image
        }
    }

    /// 本地歌的音频文件地址：Documents/LocalMusic/。
    private func url(for track: PlaylistTrack) -> URL? {
        localMusicDir.appendingPathComponent(track.fileName)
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
        if let streamPlayer {
            guard isPlaying else { resetMeter(); stopMetering(); return }
            let pos = CMTimeGetSeconds(streamPlayer.currentTime())
            if pos.isFinite, abs(pos - playbackPosition) > 0.25 { playbackPosition = pos }
            // 在线流读不到电平：律动轻轻起伏，按钮不装死。
            wavePhase += 0.3
            groove = 0.45 + 0.25 * sin(wavePhase)
            level = groove
            maybeSaveResume()
            return
        }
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

    /// 本地歌记录转歌单条目（三处共用，别再各写一份）。
    private func refreshLocalTracks() {
        localTracks = localRecords.map {
            PlaylistTrack(id: $0.id, title: $0.title, artist: $0.artist, duration: $0.duration,
                          fileName: $0.fileName, isLocal: true, sha256: $0.sha256)
        }
    }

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
        refreshLocalTracks()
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
        refreshLocalTracks()
        return "已加进歌单。"
    }


    // MARK: - 在线歌（搜歌添加，在线收听不下载）

    private var onlineIndexURL: URL { localMusicDir.appendingPathComponent("online-index.json") }
    private var onlineRecords: [OnlineTrackRecord] = []

    private func refreshOnlineTracks() {
        onlineTracks = onlineRecords.map {
            PlaylistTrack(id: $0.id, title: $0.song.title,
                          artist: $0.song.artist.isEmpty ? "在线歌曲" : $0.song.artist,
                          duration: $0.song.duration, fileName: "", isLocal: false,
                          sha256: "", onlineSong: $0.song)
        }
    }

    private func loadOnlineTracks() {
        guard let data = try? Data(contentsOf: onlineIndexURL),
              let records = try? JSONDecoder().decode([OnlineTrackRecord].self, from: data) else {
            onlineRecords = []; onlineTracks = []; return
        }
        onlineRecords = records
        refreshOnlineTracks()
    }

    private func saveOnlineIndex() {
        guard let data = try? JSONEncoder().encode(onlineRecords) else { return }
        try? data.write(to: onlineIndexURL, options: .atomic)
    }

    /// 点添加 = 加进歌单在线收听：先确认拿得到播放地址，存把柄进歌单，
    /// 点播时在线播。不下载音频文件、不放服务器。加好自动播这首。
    func addSearchedSong(_ song: FoundSong) async -> String {
        if onlineTracks.contains(where: { $0.title == song.title && $0.artist == song.artist }) {
            return "这首已经在歌单里了。"
        }
        var remote = await OnlineSongFinder.playbackURL(for: song)
        if remote == nil {
            let alt = await OnlineSongFinder.searchAlternate(title: song.title, artist: song.artist, excluding: song.id)
            for candidate in alt {
                if let url = await OnlineSongFinder.playbackURL(for: candidate) { remote = url; break }
            }
        }
        guard remote != nil else {
            return "这首暂时听不了（可能要会员），换一首试试。"
        }
        let record = OnlineTrackRecord(id: "online-\(song.id)", song: song)
        onlineRecords.append(record)
        saveOnlineIndex()
        refreshOnlineTracks()
        if let track = onlineTracks.first(where: { $0.id == record.id }) {
            play(track)
        }
        return "已加进歌单，在线播放。"
    }

    /// 左滑删一首本地歌：从歌单里拿掉，文件也从 Documents/LocalMusic/ 里删掉；
    /// 正在播的那首被删了就停掉（点别的歌再播）。
    func removeLocalSong(_ track: PlaylistTrack) {
        if track.isOnline {
            if currentTrack?.id == track.id { stop() }
            onlineRecords.removeAll { $0.id == track.id }
            saveOnlineIndex()
            refreshOnlineTracks()
            return
        }
        guard track.isLocal else { return }
        if currentTrack?.id == track.id { stop() }
        if let record = localRecords.first(where: { $0.id == track.id }) {
            try? FileManager.default.removeItem(at: localMusicDir.appendingPathComponent(record.fileName))
        }
        localRecords.removeAll { $0.id == track.id }
        saveLocalIndex()
        refreshLocalTracks()
    }

}


// MARK: - 搜歌添加（用户自己搜、在线收听，不下载不经过服务器）

/// 搜到的一首歌：点添加加进歌单在线收听，不下载文件。
struct FoundSong: Identifiable, Equatable, Codable {
    let id: String
    var title: String
    var artist: String
    var duration: TimeInterval
    /// 拿播放地址用的把柄（两条搜歌路各用各的，哪个有值用哪个）。
    var fileHash: String = ""
    var albumID: String = ""
    var mixID: String = ""
    var netID: Int64 = 0
    var durationText: String {
        guard duration > 0 else { return "–:––" }
        let total = Int(duration.rounded())
        return "\(total / 60):\(String(format: "%02d", total % 60))"
    }
}

/// 在线搜歌：两条免登入的搜歌路，一条没结果自动走另一条；
/// 拿播放地址三条通道轮着试。在线收听，不下载文件、不放服务器。
/// 要会员才能听的歌拿不到完整地址，界面会明说换一首，不装成功。
enum OnlineSongFinder {
    private static let androidUA = "Android15-1070-11440-46-0-DiscoveryDRADProtocol-wifi"
    private static let browserUA = "Mozilla/5.0 (iPhone; CPU iPhone OS 16_6 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Mobile/15E148"

    /// 本机设备号：第一次用时生成一个存本地，之后一直用同一个（不是账号凭证）。
    private static var deviceMid: String {
        let key = "win97-music-device-id"
        var seed = UserDefaults.standard.string(forKey: key) ?? ""
        if seed.isEmpty {
            seed = UUID().uuidString
            UserDefaults.standard.set(seed, forKey: key)
        }
        let hex = md5Hex(seed)
        if let value = UInt64(String(hex.prefix(15)), radix: 16) { return "\(value)" }
        return hex
    }

    private static func md5Hex(_ text: String) -> String {
        Insecure.MD5.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private static func str(_ value: Any?) -> String {
        if let s = value as? String { return s.trimmingCharacters(in: .whitespacesAndNewlines) }
        if let n = value as? NSNumber { return n.stringValue }
        return ""
    }

    private static func json(_ request: URLRequest) async -> [String: Any]? {
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return obj
    }

    // MARK: 搜歌

    static func search(_ keyword: String) async -> [FoundSong] {
        let kw = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !kw.isEmpty else { return [] }
        let first = await searchRouteA(kw)
        if !first.isEmpty { return first }
        return await searchRouteB(kw)
    }

    /// 换另一条路搜同名歌（第一条路拿不到播放地址时兜底）。
    static func searchAlternate(title: String, artist: String, excluding: String) async -> [FoundSong] {
        let kw = artist.isEmpty ? title : "\(title) \(artist)"
        let a = await searchRouteA(kw); let b = await searchRouteB(kw)
        return (a + b).filter { $0.id != excluding && $0.title == title }
    }

    /// 搜歌路一：公开接口，带签名（盐是协议固定值，改了就搜不到）。
    private static func searchRouteA(_ keyword: String) async -> [FoundSong] {
        let salt = "OIlwieks28dk2k092lksi2UIkp"
        var params: [String: String] = [
            "dfid": "-", "mid": deviceMid, "uuid": "-", "appid": "1005",
            "clientver": "20489", "clienttime": "\(Int(Date().timeIntervalSince1970))",
            "privilegefilter": "0", "area_code": "1", "dopicfull": "1",
            "iscorrection": "1", "keyword": keyword, "nocollect": "0",
            "page": "1", "pagesize": "20", "platform": "AndroidFilter",
        ]
        let body = params.keys.sorted().map { "\($0)=\(params[$0] ?? "")" }.joined()
        params["signature"] = md5Hex("\(salt)\(body)\(salt)")
        var comps = URLComponents(string: "https://gateway.kugou.com/v2/search/song")!
        comps.queryItems = params.map { URLQueryItem(name: $0.key, value: $0.value) }
        guard let url = comps.url else { return [] }
        var request = URLRequest(url: url)
        request.timeoutInterval = 8
        request.setValue(androidUA, forHTTPHeaderField: "User-Agent")
        request.setValue("complexsearch.kugou.com", forHTTPHeaderField: "x-router")
        request.setValue("1", forHTTPHeaderField: "kg-rc")
        request.setValue("5d816a0", forHTTPHeaderField: "kg-thash")
        request.setValue("1", forHTTPHeaderField: "kg-rec")
        request.setValue("B9EDA08A64250DEFFBCADDEE00F8F25F", forHTTPHeaderField: "kg-rf")
        request.setValue("-", forHTTPHeaderField: "dfid")
        request.setValue(deviceMid, forHTTPHeaderField: "mid")
        guard let obj = await json(request),
              let data = obj["data"] as? [String: Any],
              let lists = data["lists"] as? [[String: Any]] else { return [] }
        return lists.compactMap { row in
            let title = str(row["SongName"] ?? row["OriSongName"])
            let hash = str(row["FileHash"])
            guard !title.isEmpty, !hash.isEmpty else { return nil }
            return FoundSong(id: "a-\(hash)", title: title,
                             artist: str(row["SingerName"]),
                             duration: TimeInterval((row["Duration"] as? NSNumber)?.doubleValue ?? 0),
                             fileHash: hash, albumID: str(row["AlbumID"]),
                             mixID: str(row["MixSongID"]))
        }
    }

    /// 搜歌路二：加密接口（AES 固定密钥是协议固定值）。
    private static func searchRouteB(_ keyword: String) async -> [FoundSong] {
        guard let obj = await eapi(path: "/api/cloudsearch/pc",
                                   payload: ["s": keyword, "type": 1, "limit": 20, "offset": 0, "total": true]),
              let result = obj["result"] as? [String: Any],
              let songs = result["songs"] as? [[String: Any]] else { return [] }
        return songs.compactMap { row in
            let title = str(row["name"])
            let id = (row["id"] as? NSNumber)?.int64Value ?? 0
            guard !title.isEmpty, id > 0 else { return nil }
            let artists = ((row["ar"] as? [[String: Any]]) ?? (row["artists"] as? [[String: Any]]) ?? [])
                .compactMap { str($0["name"]).isEmpty ? nil : str($0["name"]) }
                .joined(separator: " / ")
            let ms = (row["dt"] as? NSNumber)?.doubleValue ?? (row["duration"] as? NSNumber)?.doubleValue ?? 0
            return FoundSong(id: "b-\(id)", title: title, artist: artists,
                             duration: ms > 1000 ? ms / 1000 : ms, netID: id)
        }
    }

    /// 加密接口请求：路径去掉 /api 前缀换成 /eapi，参数 AES-128-ECB 加密后表单提交。
    private static func eapi(path: String, payload: [String: Any]) async -> [String: Any]? {
        guard let payloadData = try? JSONSerialization.data(withJSONObject: payload),
              let text = String(data: payloadData, encoding: .utf8) else { return nil }
        let digest = md5Hex("nobody\(path)use\(text)md5forencrypt")
        let plain = "\(path)-36cd479b6b5-\(text)-36cd479b6b5-\(digest)"
        let encrypted = aes128ECB(Data(plain.utf8), key: "e82ckenh8dichen8")
        let hex = encrypted.map { String(format: "%02X", $0) }.joined()
        let urlPath = "/eapi" + String(path.dropFirst(4))
        guard let url = URL(string: "https://music.163.com" + urlPath) else { return nil }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 8
        request.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 Chrome/120 Safari/537.36",
                         forHTTPHeaderField: "User-Agent")
        request.setValue("https://music.163.com/", forHTTPHeaderField: "Referer")
        request.setValue("os=pc; appver=2.9.7; osver=Microsoft-Windows-10; channel=netease",
                         forHTTPHeaderField: "Cookie")
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data("params=\(hex)".utf8)
        return await json(request)
    }

    private static func aes128ECB(_ data: Data, key: String) -> Data {
        let keyData = Data(key.utf8)
        var out = Data(count: data.count + kCCBlockSizeAES128)
        var written = 0
        let status = out.withUnsafeMutableBytes { outPtr in
            data.withUnsafeBytes { dataPtr in
                keyData.withUnsafeBytes { keyPtr in
                    CCCrypt(CCOperation(kCCEncrypt), CCAlgorithm(kCCAlgorithmAES),
                            CCOptions(kCCOptionPKCS7Padding | kCCOptionECBMode),
                            keyPtr.baseAddress, keyData.count, nil,
                            dataPtr.baseAddress, data.count,
                            outPtr.baseAddress, outPtr.count, &written)
                }
            }
        }
        guard status == kCCSuccess else { return Data() }
        return out.prefix(written)
    }

    // MARK: 拿播放地址

    /// 拿一首歌的完整播放地址；拿不到（要会员/试听/被拦）返回 nil，界面明说。
    static func playbackURL(for song: FoundSong) async -> URL? {
        if !song.fileHash.isEmpty {
            if let url = await urlChannelV5(song) { return url }
            if let url = await urlChannelWeb(song) { return url }
            if let url = await urlChannelTracker(song) { return url }
        }
        if song.netID > 0 {
            return await urlChannelEapi(song)
        }
        return nil
    }

    private static func extractURL(_ obj: [String: Any]) -> URL? {
        let file = obj["data"] as? [String: Any] ?? obj
        for key in ["play_url", "url", "src", "play_backup_url", "backup_url"] {
            let values = (file[key] as? [String]) ?? [str(file[key])]
            for value in values {
                var v = value
                if v.hasPrefix("//") { v = "https:" + v }
                if v.hasPrefix("http://") { v = "https://" + String(v.dropFirst(7)) }
                if let url = URL(string: v), url.host != nil { return url }
            }
        }
        return nil
    }

    private static func urlChannelV5(_ song: FoundSong) async -> URL? {
        let salt = "OIlwieks28dk2k092lksi2UIkp"
        let hash = song.fileHash.lowercased()
        var params: [String: String] = [
            "mid": deviceMid, "dfid": "-", "uuid": "-",
            "clienttime": "\(Int(Date().timeIntervalSince1970))",
            "appid": "1005", "album_id": song.albumID.isEmpty ? "0" : song.albumID,
            "area_code": "1", "hash": hash, "ssa_flag": "is_fromtrack",
            "version": "11430", "quality": "128", "IsFreePart": "0",
            "behavior": "play", "pid": "2", "pidversion": "3001", "cmd": "26",
            "page_id": "151369488", "ppage_id": "463467626,350369493,788954147",
            "cdnBackup": "1", "module": "", "clientver": "11430",
            "album_audio_id": song.mixID.isEmpty ? "0" : song.mixID,
        ]
        params["key"] = md5Hex("\(hash)57ae12eb6890223e355ccfcb74edf70d1005\(deviceMid)0")
        let body = params.keys.sorted().map { "\($0)=\(params[$0] ?? "")" }.joined()
        params["signature"] = md5Hex("\(salt)\(body)\(salt)")
        var comps = URLComponents(string: "https://gateway.kugou.com/v5/url")!
        comps.queryItems = params.map { URLQueryItem(name: $0.key, value: $0.value) }
        guard let url = comps.url else { return nil }
        var request = URLRequest(url: url)
        request.timeoutInterval = 8
        request.setValue("trackercdn.kugou.com", forHTTPHeaderField: "x-router")
        request.setValue(androidUA, forHTTPHeaderField: "User-Agent")
        request.setValue(deviceMid, forHTTPHeaderField: "mid")
        request.setValue("-", forHTTPHeaderField: "dfid")
        request.setValue(params["clienttime"], forHTTPHeaderField: "clienttime")
        request.setValue("1", forHTTPHeaderField: "kg-rc")
        request.setValue("5d816a0", forHTTPHeaderField: "kg-thash")
        guard let obj = await json(request) else { return nil }
        return extractURL(obj)
    }

    private static func urlChannelWeb(_ song: FoundSong) async -> URL? {
        var params: [String: String] = [
            "r": "play/getdata", "hash": song.fileHash.uppercased(),
            "appid": "1014", "platid": "4", "mid": deviceMid, "dfid": "-",
            "userid": "0", "token": "",
        ]
        if !song.albumID.isEmpty { params["album_id"] = song.albumID }
        if !song.mixID.isEmpty { params["album_audio_id"] = song.mixID }
        var comps = URLComponents(string: "https://wwwapi.kugou.com/yy/index.php")!
        comps.queryItems = params.map { URLQueryItem(name: $0.key, value: $0.value) }
        guard let url = comps.url else { return nil }
        var request = URLRequest(url: url)
        request.timeoutInterval = 8
        request.setValue(browserUA, forHTTPHeaderField: "User-Agent")
        request.setValue("https://www.kugou.com/", forHTTPHeaderField: "Referer")
        guard let obj = await json(request) else { return nil }
        return extractURL(obj)
    }

    private static func urlChannelTracker(_ song: FoundSong) async -> URL? {
        let hash = song.fileHash.uppercased()
        var params: [String: String] = [
            "cmd": "26", "hash": hash, "behavior": "play", "appid": "3116",
            "pid": "2", "mid": deviceMid, "userid": "0", "version": "11440",
            "vipType": "0", "token": "0",
            "key": md5Hex("\(hash)kgcloudv23116\(deviceMid)0"),
        ]
        if !song.mixID.isEmpty { params["album_audio_id"] = song.mixID }
        if !song.albumID.isEmpty { params["album_id"] = song.albumID }
        var comps = URLComponents(string: "https://trackercdn.kugou.com/i/v2/")!
        comps.queryItems = params.map { URLQueryItem(name: $0.key, value: $0.value) }
        guard let url = comps.url else { return nil }
        var request = URLRequest(url: url)
        request.timeoutInterval = 8
        request.setValue(androidUA, forHTTPHeaderField: "User-Agent")
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        var text = String(data: data, encoding: .utf8) ?? ""
        text = text.replacingOccurrences(of: "<!--KG_TAG_RES_START-->", with: "")
            .replacingOccurrences(of: "<!--KG_TAG_RES_END-->", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard let obj = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any] else { return nil }
        return extractURL(obj)
    }

    private static func urlChannelEapi(_ song: FoundSong) async -> URL? {
        for level in ["standard", "exhigh"] {
            guard let obj = await eapi(path: "/api/song/enhance/player/url/v1",
                                       payload: ["ids": "[\(song.netID)]", "level": level, "encodeType": "mp3"]),
                  let rows = obj["data"] as? [[String: Any]],
                  let row = rows.first else { continue }
            // 只给试听片段的不算拿到完整歌，不往歌单里加半首。
            if row["freeTrialInfo"] is [String: Any] { continue }
            let value = str(row["url"])
            if let url = URL(string: value), url.host != nil { return url }
        }
        return nil
    }
}

// MARK: - 歌单（点音乐按钮弹出来的 sheet）

/// 歌单：第一个正在播放卡里带播放控制（循环播放 / 上一曲 / 暂停 / 下一曲），下面是歌单
/// （只留用户自己添加的在线歌和本地歌，都能左滑删）、
/// 添加本地歌曲、音量滑块（默认 10%，每次进 App 都回到 10%）。
struct CatalogPlaylistView: View {
    @ObservedObject var player: CatalogMusicPlayer
    @Environment(\.dismiss) private var dismiss
    @State private var showingAudioPicker = false
    @State private var addMessage = ""
    @State private var searchText = ""
    @State private var foundSongs: [FoundSong] = []
    @State private var searching = false
    @State private var addingID = ""
    @State private var searchMessage = ""
    /// 会员歌添加不了的三秒提示（哥哥定：提示三秒自动消失，不占地方）。
    @State private var toastMessage = ""
    @State private var toastTask: Task<Void, Never>?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    nowPlayingCard
                        .listRowBackground(Color.clear)
                        .listRowInsets(EdgeInsets(top: 6, leading: 4, bottom: 6, trailing: 4))
                }
                // 歌单只留用户自己添加的：本地歌和搜歌添加的在线歌，合在一组里；
                // 默认歌不再放。左滑都能删，本地歌文件也一起删。
                Section("歌单") {
                    if player.allTracks.isEmpty {
                        Text("还没有歌，搜一首添加，或添加本地歌曲。")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .padding(.vertical, 4)
                    }
                    ForEach(player.allTracks) { track in
                        trackRow(track)
                            .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                                Button(role: .destructive) {
                                    player.removeLocalSong(track)
                                } label: {
                                    Label("删除", systemImage: "trash")
                                }
                            }
                    }
                }

                // 搜歌添加：用户自己搜歌，点添加进歌单在线播放，不下载不上传服务器。
                Section {
                    HStack(spacing: 10) {
                        TextField("搜歌名或歌手", text: $searchText)
                            .textFieldStyle(.plain)
                            .submitLabel(.search)
                            .onSubmit { runSearch() }
                        if searching {
                            ProgressView().controlSize(.small)
                        } else {
                            Button("搜索") { runSearch() }
                                .font(.subheadline.weight(.medium))
                                .disabled(searchText.trimmingCharacters(in: .whitespaces).isEmpty)
                        }
                    }
                    .padding(.vertical, 4)
                    if !foundSongs.isEmpty {
                        Button {
                            foundSongs = []; searchText = ""; searchMessage = ""
                        } label: {
                            Label("关闭搜索结果", systemImage: "xmark.circle.fill")
                                .font(.subheadline.weight(.medium))
                        }
                        .buttonStyle(.borderless)
                    }
                    ForEach(foundSongs) { song in
                        HStack(spacing: 10) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(song.title).font(.subheadline).lineLimit(1)
                                Text(song.artist).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            }
                            Spacer()
                            Text(song.durationText).font(.caption).foregroundStyle(.secondary)
                            if addingID == song.id {
                                ProgressView().controlSize(.small)
                            } else {
                                Button {
                                    addingID = song.id
                                    searchMessage = "正在添加《\(song.title)》，在线收听…"
                                    Task {
                                        let result = await player.addSearchedSong(song)
                                        addingID = ""
                                        if result.contains("会员") {
                                            searchMessage = ""
                                            showToast("这首要会员，添加不了，换一首试试")
                                        } else {
                                            searchMessage = result
                                        }
                                    }
                                } label: {
                                    Label("添加", systemImage: "plus.circle.fill")
                                        .font(.subheadline.weight(.medium))
                                }
                                .buttonStyle(.borderless)
                                .disabled(!addingID.isEmpty)
                            }
                        }
                        .padding(.vertical, 2)
                    }
                    if !searchMessage.isEmpty {
                        Text(searchMessage)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                } header: {
                    Text("搜歌添加")
                }
                Section {
                    Button {
                        showingAudioPicker = true
                    } label: {
                        Label("添加本地歌曲", systemImage: "plus.circle.fill")
                            .font(.subheadline.weight(.medium))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.vertical, 6)
                    }
                    .buttonStyle(PolishPressStyle())
                    .listRowBackground(Color.clear)
                    if !addMessage.isEmpty {
                        Text(addMessage)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .listRowBackground(Color.clear)
                    }
                }
            }
            // 液态玻璃：列表底色去掉，整张 sheet 透出后边的目录。
            .scrollContentBackground(.hidden)
            .overlay(alignment: .bottom) {
                if !toastMessage.isEmpty {
                    Text(toastMessage)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 18)
                        .padding(.vertical, 12)
                        .background(.black.opacity(0.72), in: Capsule())
                        .padding(.bottom, 28)
                        .transition(.opacity.combined(with: .move(edge: .bottom)))
                }
            }
            .animation(.easeInOut(duration: 0.25), value: toastMessage)
            .toolbarBackground(.hidden, for: .navigationBar)
            .navigationTitle("歌单")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    // 工具栏按钮走系统原生写法（跟别处“取消”一样）：系统自己给玻璃药丸。
                    // 自己再套一层玻璃加内边距，系统圆钮会把“完成”两字切掉一半
                    // （2026-12-18 真机截图左上按钮图标切一半就是这个）。
                    Button("完成") { dismiss() }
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


    /// 三秒提示：显示后三秒自动消失；连点就重新计时。
    private func showToast(_ message: String) {
        toastTask?.cancel()
        toastMessage = message
        toastTask = Task {
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            guard !Task.isCancelled else { return }
            toastMessage = ""
        }
    }

    private func runSearch() {
        let kw = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !kw.isEmpty, !searching else { return }
        searching = true
        searchMessage = ""
        Task {
            let results = await OnlineSongFinder.search(kw)
            foundSongs = results
            searching = false
            if results.isEmpty {
                searchMessage = "没搜到，换个歌名或歌手试试。"
            }
        }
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
                    Text(track.isOnline ? "\(track.artist) · 在线" : track.artist)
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
            // 整行都能点：空白处、时长、歌手那片都算，不只点歌名。
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(PolishPressStyle())
        .listRowBackground(player.currentTrack?.id == track.id
                           ? Color.primary.opacity(0.08) : Color.clear)
        .accessibilityLabel("\(track.title)，\(track.artist)\(player.currentTrack?.id == track.id ? "，正在播放" : "")")
    }

    /// 播放控制：四个按钮并排——播放模式（只留图标：循环/单曲循环/随机，
    /// 点一下换一种，图标会变）、上一曲、暂停/续播、下一曲；
    /// 对整个歌单都起作用（在线歌 + 本地歌），放在正在播放卡里。
    /// 上一曲箭头朝左、字在右；下一曲字在左、箭头朝右，别画反。
    /// 暂停键夹在上一曲和下一曲中间：播着显示暂停、停了显示播放。
    private var playbackControls: some View {
        HStack(spacing: 0) {
            Button {
                player.cyclePlayMode()
            } label: {
                Image(systemName: player.playMode.icon)
                    .font(.system(size: 17, weight: .medium))
                    .foregroundStyle(Color.primary.opacity(0.7))
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(PolishPressStyle())
            .accessibilityLabel("播放模式：\(player.playMode.label)")
            Spacer()
            Button {
                player.playPrevious()
            } label: {
                Image(systemName: "backward.end.fill")
                    .font(.system(size: 24, weight: .medium))
                    .foregroundStyle(Color.primary)
                    .frame(width: 52, height: 52)
                    .contentShape(Rectangle())
            }
            .buttonStyle(PolishPressStyle())
            .accessibilityLabel("上一曲")
            Button {
                player.togglePlayPause()
            } label: {
                Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 34, weight: .medium))
                    .foregroundStyle(Color.primary)
                    .frame(width: 58, height: 58)
                    .contentShape(Rectangle())
            }
            .buttonStyle(PolishPressStyle())
            .accessibilityLabel(player.isPlaying ? "暂停" : "播放")
            Button {
                player.playNext()
            } label: {
                Image(systemName: "forward.end.fill")
                    .font(.system(size: 24, weight: .medium))
                    .foregroundStyle(Color.primary)
                    .frame(width: 52, height: 52)
                    .contentShape(Rectangle())
            }
            .buttonStyle(PolishPressStyle())
            .accessibilityLabel("下一曲")
            Spacer()
            // 右边留同宽空位，中间三键才真正居中。
            Color.clear.frame(width: 44, height: 44)
        }
        .padding(.top, 2)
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
                            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    } else {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(.ultraThinMaterial)
                        Image(systemName: "music.note")
                            .font(.system(size: 22, weight: .medium))
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(width: 64, height: 64)
                
                VStack(alignment: .leading, spacing: 3) {
                    Text(track?.title ?? "还没播放")
                        .font(.headline).lineLimit(1)
                    Text(track?.artist ?? "点下面任意一首开始")
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer()
            }
            VStack(spacing: 4) {
                Slider(
                    value: Binding(
                        get: { min(player.playbackPosition, duration) },
                        set: { player.seek(to: $0) }),
                    in: 0...duration)
                .tint(Color.primary.opacity(0.75))
                .controlSize(.small)
                .disabled(track == nil)
                HStack {
                    Text(timeText(player.playbackPosition))
                    Spacer()
                    Text(track?.durationText ?? "–:––")
                }
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.secondary)
            }
            Divider().opacity(0.25)
            playbackControls
            // 音量放播放器卡里（哥哥定：不在歌单最下边），播放键下边一行。
            HStack(spacing: 10) {
                Image(systemName: "speaker.fill")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Slider(value: $player.volume, in: 0...1)
                    .tint(Color.primary.opacity(0.75))
                    .controlSize(.small)
                Image(systemName: "speaker.wave.3.fill")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text("\(Int(player.volume * 100))%")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .frame(width: 36, alignment: .trailing)
            }
            .accessibilityLabel("音量 \(Int(player.volume * 100))%，每次进 App 默认回到 10%")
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
            .fill(Color.primary.opacity(0.7))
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
