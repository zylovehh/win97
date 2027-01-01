// CatalogMusicPlayer.swift
// 目录页歌单：只留用户自己搜歌添加的在线歌 + 自己加的本地歌曲，不放默认歌。
// 音量默认 10%（用户 2026-12-03 定）：播放器音量初始值就是 0.1，一打开就是 10%，
// 不是满格；歌单里有音量滑块，随时调大调小，只影响这一次进 App；
// 音量不存起来，每次进 App 都回到 10%。
// 播放用 AVAudioPlayer；音量表（isMeteringEnabled）驱动音乐按钮的跳动。
// 断点续播：切后台 / 退出时把当前那首歌 + 播到的位置存下来，进软件接着播。

import AVFoundation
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

/// 音频会话协调：音乐、无声视频、有声视频、配对保活共用一个系统会话，
/// 谁在用谁占位，类别按占用推导，不让各播放点自己乱设。
/// 音乐暂停时点无声视频，灵动岛冒音乐就是没人仲裁闹的：
/// 暂停的歌信息保留在系统里，视频一播激活 .playback 会话就把歌顶上岛。
/// 现在无声视频走 ambient+混音并关音轨，音乐真播才切回 .playback。
@MainActor
enum AudioSessionCoordinator {
    private static var musicPlaying = false
    private static var silentVideoCount = 0
    private static var audibleVideoCount = 0
    private static var keepAlive = false

    static func musicWillPlay() { musicPlaying = true; apply() }
    static func musicDidPause() { musicPlaying = false; apply() }
    static func beginSilentVideo() { silentVideoCount += 1; apply() }
    static func endSilentVideo() {
        silentVideoCount = max(0, silentVideoCount - 1); apply()
    }
    static func beginAudibleVideo() { audibleVideoCount += 1; apply() }
    static func endAudibleVideo() {
        audibleVideoCount = max(0, audibleVideoCount - 1); apply()
    }
    static func beginKeepAlive() { keepAlive = true; apply() }
    static func endKeepAlive() { keepAlive = false; apply() }

    private static func apply() {
        let session = AVAudioSession.sharedInstance()
        if musicPlaying {
            // 纯音乐不混音（照旧顶停别家）；有声视频/保活共存时混音。
            let options: AVAudioSession.CategoryOptions =
                (audibleVideoCount > 0 || keepAlive) ? [.mixWithOthers] : []
            try? session.setCategory(.playback, mode: .default, options: options)
            try? session.setActive(true)
        } else if audibleVideoCount > 0 || keepAlive {
            try? session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
            try? session.setActive(true)
        } else if silentVideoCount > 0 {
            // 无声视频：不抢占、不顶暂停的歌上灵动岛。
            try? session.setCategory(.ambient, mode: .default, options: [.mixWithOthers])
            try? session.setActive(true)
        } else {
            try? session.setActive(false, options: [.notifyOthersOnDeactivation])
        }
    }

    /// 关掉播放项的音轨（不是只静音）：音轨启用着系统就当有音频在播。
    /// 必须等关完才 play。本地/远程地址都适用。
    static func prepareSilentItem(_ item: AVPlayerItem) async {
        if let tracks = try? await item.asset.load(.tracks) {
            for track in tracks where track.mediaType == .audio {
                for itemTrack in item.tracks where itemTrack.assetTrack == track {
                    itemTrack.isEnabled = false
                }
            }
        }
    }
}

/// 目录页的音乐播放器：只播用户自己添加的在线歌和本地歌，播完自动下一首，循环播。
/// 音量默认 0.1（10%），不持久化——每次进 App 都回到 10%。
@MainActor
final class CatalogMusicPlayer: NSObject, ObservableObject, AVAudioPlayerDelegate {
    /// 全 App 共用一个播放器：不能挂在目录页里。iPad 自定义容器只渲染
    /// 当前页，切到导入/管理页目录页就被拆掉，播放器跟着销毁、音乐就停
    /// （哥哥真机 iPad 点导入/管理页音乐停）；手机 TabView 一般留着目录页，
    /// 但页面被系统回收重建时同样会换新播放器、自动播放标记清零，
    /// 点目录按钮回页就自己开播。共用一个，生命周期跟 App 一样长。
    static let shared = CatalogMusicPlayer()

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
    /// 只在内部算律动、没人读，不发布，免得每 tick 多发一次整页失效。
    private(set) var level: Double = 0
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
            updateNowPlaying()
            return
        }
        guard let player else { return }
        let clamped = min(max(seconds, 0), max(player.duration - 0.5, 0))
        player.currentTime = clamped
        playbackPosition = clamped
        updateNowPlaying()
    }
    /// 播放模式（默认循环播放）：点歌单里的模式按钮换一种，轮着切；
    /// 不存起来，每次进 App 都回到默认的循环播放。
    @Published var playMode: PlayMode = .repeatAll

    private var player: AVAudioPlayer?
    /// 在线收听播放器（搜歌添加的歌走它，边下边播不存文件）。
    private var streamPlayer: AVPlayer?
    private var streamEndObserver: NSObjectProtocol?
    private var streamFailedObserver: NSObjectProtocol?
    private var streamStatusObservation: NSKeyValueObservation?
    /// 在线歌连着失败的次数：全歌单都失败就停，别无限轮着重试。
    private var consecutiveOnlineFailures = 0
    /// 在线取流代次：加载中重复点播只认最后一趟，先到的流作废不双播。
    private var onlineGeneration = 0
    /// 播放失败的三秒提示（歌单页显示），别无声假装在播。
    @Published private(set) var playbackNotice = ""
    private var playbackNoticeTask: Task<Void, Never>?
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
        // 不在 init 设音频类别：没播歌也把全 App 改成 .playback，
        // 之后任何视频播放都继承它顶停别家/冒灵动岛。类别由
        // AudioSessionCoordinator 按谁在用推导，开播时才切。
        observeAudioInterruptions()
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

    /// 激活播放音频会话（类别 .playback + setActive）。
    /// 只设类别不激活时会话是睡着的，切页/预览视频都可能把音乐顶停。
    private func activateAudioSession() {
        AudioSessionCoordinator.musicWillPlay()
    }

    /// 音乐暂停/停下后释放会话占用：暂停的歌和断点保留，
    /// 系统正在播放信息保留（速率 0），只是不再占着 .playback。
    private func releaseAudioSessionAfterPause() {
        saveResumeState()
        updateNowPlaying()
        AudioSessionCoordinator.musicDidPause()
    }

    /// 被打断前是不是正在播：打断结束系统说能续时，只续这种，
    /// 用户自己暂停过的不擅自开播。
    private var wasPlayingBeforeInterruption = false

    /// 电话/别的 App 抢音频打断：记下当时在不在播，结束能续就接着播。
    /// 以前没接这个通知，打断后音乐就停在那儿不回来了。
    private func observeAudioInterruptions() {
        NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification, object: nil, queue: .main
        ) { [weak self] note in
            Task { @MainActor in
                guard let self,
                      let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                      let type = AVAudioSession.InterruptionType(rawValue: raw) else { return }
                switch type {
                case .began:
                    self.wasPlayingBeforeInterruption = self.isPlaying
                        && !UserDefaults.standard.bool(forKey: "win97-music-user-paused")
                    if self.isPlaying {
                        self.player?.pause()
                        self.streamPlayer?.pause()
                        self.isPlaying = false
                        self.releaseAudioSessionAfterPause()
                    }
                case .ended:
                    let optionsRaw = note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
                    let shouldResume = AVAudioSession.InterruptionOptions(rawValue: optionsRaw)
                        .contains(.shouldResume)
                    guard shouldResume, self.wasPlayingBeforeInterruption,
                          !UserDefaults.standard.bool(forKey: "win97-music-user-paused") else { return }
                    self.wasPlayingBeforeInterruption = false
                    self.activateAudioSession()
                    if let streamPlayer = self.streamPlayer {
                        streamPlayer.play()
                    } else {
                        self.player?.play()
                    }
                    self.isPlaying = true
                    self.startMetering()
                    self.updateNowPlaying()
                @unknown default:
                    break
                }
            }
        }
    }

    // MARK: - 播放控制

    /// 进软件就自己放：只在本次启动里放一次，由主界面进场时调，
    /// 不挂在目录页 onAppear 上——切页/点目录按钮回页不许触发自动播
    /// （哥哥真机手机点目录按钮就自己播放音乐）。已在播的切页只是不断，
    /// 暂停过的切页也不开播。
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
        tutorialResumePending = false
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
        tutorialResumePending = false
        if let streamPlayer {
            if isPlaying {
                streamPlayer.pause(); isPlaying = false
                UserDefaults.standard.set(true, forKey: "win97-music-user-paused")
                resetMeter(); stopMetering()
                releaseAudioSessionAfterPause()
                return
            } else {
                activateAudioSession()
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
            resetMeter()
            stopMetering()
            releaseAudioSessionAfterPause()
        } else if let player {
            activateAudioSession()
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

    /// 看教学视频先停音乐、看完接着播（哥哥定）：打开教学页时正播就暂停并记住，
    /// 关教学页自动续播；本来暂停/没播的不擅自开播。教学期间用户手动改了
    /// 播放状态（点播放/暂停/换歌/停掉）就以手动为准，不再自动续。
    private var tutorialResumePending = false

    func pauseForTutorial() {
        guard !tutorialResumePending, isPlaying else { return }
        tutorialResumePending = true
        player?.pause()
        streamPlayer?.pause()
        isPlaying = false
        resetMeter(); stopMetering()
        releaseAudioSessionAfterPause()
    }

    func resumeAfterTutorial() {
        guard tutorialResumePending else { return }
        tutorialResumePending = false
        guard !isPlaying,
              !UserDefaults.standard.bool(forKey: "win97-music-user-paused") else { return }
        if let streamPlayer {
            activateAudioSession()
            streamPlayer.play()
            isPlaying = true
            startMetering()
            updateNowPlaying()
        } else if let player {
            activateAudioSession()
            player.play()
            isPlaying = true
            startMetering()
            updateNowPlaying()
        } else if let current = currentTrack,
                  let idx = allTracks.firstIndex(where: { $0.id == current.id }) {
            playTrack(at: idx, startPosition: playbackPosition)
        }
    }

    /// 点一下换一种播放模式：循环播放 → 单曲循环 → 随机播放 → 循环播放……
    func cyclePlayMode() {
        playMode = playMode.next
    }

    /// 下一首（播完自动下一首也走这里，按当前模式走）：
    /// 循环播放播到最后回到第一首；单曲循环再播同一首；随机播放随机挑一首。
    func playNext() {
        tutorialResumePending = false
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
        tutorialResumePending = false
        guard !allTracks.isEmpty else { return }
        let current = currentTrack.flatMap { track in allTracks.firstIndex(where: { $0.id == track.id }) } ?? 0
        playTrack(at: (current - 1 + allTracks.count) % allTracks.count)
    }

    /// 彻底停掉（不保留当前歌，下次播从第一首开始；断点续播的存盘也清掉）。
    func stop() {
        tutorialResumePending = false
        stopMetering()
        player?.stop()
        player = nil
        streamPlayer?.pause()
        streamPlayer = nil
        clearStreamObservers()
        isPlaying = false
        currentTrack = nil
        currentArtwork = nil
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        MPNowPlayingInfoCenter.default().playbackState = .stopped
        AudioSessionCoordinator.musicDidPause()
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
        MPNowPlayingInfoCenter.default().playbackState = isPlaying ? .playing : .paused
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
        clearStreamObservers()
        player?.stop()
        guard let newPlayer = try? AVAudioPlayer(contentsOf: url) else {
            stop()
            return
        }
        newPlayer.isMeteringEnabled = true
        newPlayer.volume = Float(volume)
        newPlayer.delegate = self
        activateAudioSession()
        newPlayer.prepareToPlay()
        if startPosition > 0 {
            newPlayer.currentTime = startPosition
        }
        newPlayer.play()
        player = newPlayer
        currentTrack = track
        consecutiveOnlineFailures = 0
        isPlaying = true
        updateNowPlaying()
        loadArtwork(for: track, fileURL: url)
        startMetering()
    }

    /// 播放失败提示：显示三秒自动消失，连着失败就重新计时。
    private func showPlaybackNotice(_ message: String) {
        playbackNoticeTask?.cancel()
        playbackNotice = message
        playbackNoticeTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            guard !Task.isCancelled else { return }
            self?.playbackNotice = ""
        }
    }

    /// 清掉在线流的结束/失败监听（换歌、停歌、失败时都走这里）。
    private func clearStreamObservers() {
        if let streamEndObserver { NotificationCenter.default.removeObserver(streamEndObserver) }
        streamEndObserver = nil
        if let streamFailedObserver { NotificationCenter.default.removeObserver(streamFailedObserver) }
        streamFailedObserver = nil
        streamStatusObservation?.invalidate()
        streamStatusObservation = nil
    }

    /// 在线流播放失败：停下 isPlaying 并明说，别无声假装在播。
    /// 当前歌保留，点播放会重新拿地址再试。
    private func handleStreamFailure(trackID: String) {
        guard currentTrack?.id == trackID, streamPlayer != nil else { return }
        streamPlayer?.pause()
        streamPlayer = nil
        clearStreamObservers()
        isPlaying = false
        resetMeter(); stopMetering()
        showPlaybackNotice("这首暂时放不了，换一首试试")
        releaseAudioSessionAfterPause()
    }

    /// 在线收听：每次点播重新拿播放地址（地址会过期），边下边播不存文件。
    private func startOnlinePlayer(song: FoundSong, track: PlaylistTrack, startPosition: TimeInterval = 0) {
        stopMetering(); resetMeter()
        player?.stop(); player = nil
        streamPlayer?.pause(); streamPlayer = nil
        clearStreamObservers()
        currentTrack = track
        playbackPosition = startPosition
        onlineGeneration += 1
        let generation = onlineGeneration
        Task { [weak self] in
            // 只播这一首：拿不到地址就提示并下一首，绝不换同名别的版顶替
            // （build68 哥哥真机：搜出来和唱的不一样，就是换歌顶替闹的）。
            let (remote, likelyMember) = await OnlineSongFinder.playbackURL(for: song)
            guard let self, self.currentTrack?.id == track.id,
                  self.onlineGeneration == generation else { return }
            guard let remote else {
                self.isPlaying = false
                self.showPlaybackNotice(likelyMember
                    ? "这首要会员，暂时放不了，换一首试试"
                    : "这首暂时放不了，换一首试试")
                self.consecutiveOnlineFailures += 1
                if self.allTracks.count > 1,
                   self.consecutiveOnlineFailures < self.allTracks.count {
                    self.playNext()
                } else {
                    self.updateNowPlaying()
                }
                return
            }
            let asset = AVURLAsset(url: remote, options: [
                "AVURLAssetHTTPHeaderFieldsKey": OnlineSongFinder.streamHeaders(for: remote),
            ])
            let item = AVPlayerItem(asset: asset)
            let stream = AVPlayer(playerItem: item)
            stream.volume = Float(self.volume)
            self.streamPlayer = stream
            self.clearStreamObservers()
            self.streamEndObserver = NotificationCenter.default.addObserver(
                forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.playNext() }
            }
            // 播放失败要停下并明说：item 状态变 failed、或播到一半断了，
            // 都别让 isPlaying 假装还在播。
            self.streamFailedObserver = NotificationCenter.default.addObserver(
                forName: .AVPlayerItemFailedToPlayToEndTime, object: item, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.handleStreamFailure(trackID: track.id) }
            }
            self.streamStatusObservation = item.observe(\.status, options: [.new]) { [weak self] item, _ in
                guard item.status == .failed else { return }
                Task { @MainActor in self?.handleStreamFailure(trackID: track.id) }
            }
            if startPosition > 0 {
                await stream.seek(to: CMTime(seconds: startPosition, preferredTimescale: 600))
            }
            guard self.currentTrack?.id == track.id, self.streamPlayer === stream,
                  self.onlineGeneration == generation else { return }
            self.activateAudioSession()
            stream.play()
            self.consecutiveOnlineFailures = 0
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
            self.updateNowPlaying()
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
        // 只确认这一首能播才加：确属会员才报会员，其余报暂时放不了，
        // 不换别的版顶替。
        let (remote, likelyMember) = await OnlineSongFinder.playbackURL(for: song)
        guard remote != nil else {
            return likelyMember
                ? "这首要会员，添加不了，换一首试试"
                : "这首暂时放不了，换一首试试。"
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
    /// 平台代码：kg 酷狗 / wy 网易 / tx QQ / kw 酷我 / mg 咪咕。
    var source: String = ""
    /// 平台歌曲把柄：tx/kw/mg 的 songmid（kw 是 rid，mg 是 copyrightId）。
    var songmid: String = ""
    var mediaMid: String = ""
    var songId: Int64 = 0
    var copyrightId: String = ""
    var albumName: String = ""
    var img: String = ""
    /// 自定义音源脚本按这个平台代码拿地址；老歌单没存平台时按把柄推。
    var sourceCode: String {
        if !source.isEmpty { return source }
        if !fileHash.isEmpty { return "kg" }
        if netID > 0 { return "wy" }
        return ""
    }
    var durationText: String {
        guard duration > 0 else { return "–:––" }
        let total = Int(duration.rounded())
        return "\(total / 60):\(String(format: "%02d", total % 60))"
    }

    enum CodingKeys: String, CodingKey {
        case id, title, artist, duration, fileHash, albumID, mixID, netID
        case source, songmid, mediaMid, songId, copyrightId, albumName, img
    }

    init(id: String, title: String, artist: String, duration: TimeInterval,
         fileHash: String = "", albumID: String = "", mixID: String = "", netID: Int64 = 0,
         source: String = "", songmid: String = "", mediaMid: String = "",
         songId: Int64 = 0, copyrightId: String = "", albumName: String = "", img: String = "") {
        self.id = id; self.title = title; self.artist = artist; self.duration = duration
        self.fileHash = fileHash; self.albumID = albumID; self.mixID = mixID; self.netID = netID
        self.source = source; self.songmid = songmid; self.mediaMid = mediaMid
        self.songId = songId; self.copyrightId = copyrightId
        self.albumName = albumName; self.img = img
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        title = try c.decode(String.self, forKey: .title)
        artist = try c.decode(String.self, forKey: .artist)
        duration = try c.decodeIfPresent(TimeInterval.self, forKey: .duration) ?? 0
        fileHash = try c.decodeIfPresent(String.self, forKey: .fileHash) ?? ""
        albumID = try c.decodeIfPresent(String.self, forKey: .albumID) ?? ""
        mixID = try c.decodeIfPresent(String.self, forKey: .mixID) ?? ""
        netID = try c.decodeIfPresent(Int64.self, forKey: .netID) ?? 0
        source = try c.decodeIfPresent(String.self, forKey: .source) ?? ""
        songmid = try c.decodeIfPresent(String.self, forKey: .songmid) ?? ""
        mediaMid = try c.decodeIfPresent(String.self, forKey: .mediaMid) ?? ""
        songId = try c.decodeIfPresent(Int64.self, forKey: .songId) ?? 0
        copyrightId = try c.decodeIfPresent(String.self, forKey: .copyrightId) ?? ""
        albumName = try c.decodeIfPresent(String.self, forKey: .albumName) ?? ""
        img = try c.decodeIfPresent(String.self, forKey: .img) ?? ""
    }
}

/// 在线搜歌：五平台只搜歌曲信息（歌名/歌手/时长/平台把柄），
/// 拿播放地址只走落雪音源脚本这一条路，官方取流通道已删
/// （哥哥真机：基本放不了、搜出来和唱的不一样）。
/// 在线收听，不下载文件、不放服务器；拿不到地址界面明说换一首，
/// 绝不换同名别的版顶替。
enum OnlineSongFinder {
    private static let browserUA = "Mozilla/5.0 (iPhone; CPU iPhone OS 16_6 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Mobile/15E148"
    private static let pcUA = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36"

    private static func str(_ value: Any?) -> String {
        if let s = value as? String { return s.trimmingCharacters(in: .whitespacesAndNewlines) }
        if let n = value as? NSNumber { return n.stringValue }
        return ""
    }

    private static func json(_ request: URLRequest) async -> Any? {
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return try? JSONSerialization.jsonObject(with: data)
    }

    private static func request(_ urlText: String, params: [String: String],
                                headers: [String: String] = [:]) -> URLRequest? {
        guard var comps = URLComponents(string: urlText) else { return nil }
        comps.queryItems = params.map { URLQueryItem(name: $0.key, value: $0.value) }
        guard let url = comps.url else { return nil }
        var request = URLRequest(url: url)
        request.timeoutInterval = 8
        request.setValue(pcUA, forHTTPHeaderField: "User-Agent")
        for (field, value) in headers { request.setValue(value, forHTTPHeaderField: field) }
        return request
    }

    // MARK: 搜歌（五平台并行，只拿歌曲信息）

    static func search(_ keyword: String) async -> [FoundSong] {
        let kw = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !kw.isEmpty else { return [] }
        async let wy = searchWy(kw)
        async let tx = searchTx(kw)
        async let kwSongs = searchKw(kw)
        async let kg = searchKg(kw)
        async let mg = searchMg(kw)
        let groups = await [wy, tx, kwSongs, kg, mg]
        // 按平台轮着排：每平台第一条都在前面，哥哥点哪条播哪条对版。
        var out: [FoundSong] = []
        var seen = Set<String>()
        for index in 0..<10 {
            for group in groups where index < group.count {
                let song = group[index]
                if seen.insert(song.id).inserted { out.append(song) }
            }
        }
        return out
    }

    private static func searchWy(_ keyword: String) async -> [FoundSong] {
        guard let request = request("https://music.163.com/api/cloudsearch/pc",
                params: ["s": keyword, "type": "1", "offset": "0", "limit": "10"],
                headers: ["Referer": "https://music.163.com/"]),
              let obj = await json(request) as? [String: Any],
              let songs = (obj["result"] as? [String: Any])?["songs"] as? [[String: Any]]
        else { return [] }
        return songs.compactMap { row in
            let title = str(row["name"])
            let id = (row["id"] as? NSNumber)?.int64Value ?? 0
            guard !title.isEmpty, id > 0 else { return nil }
            let artists = ((row["ar"] as? [[String: Any]]) ?? (row["artists"] as? [[String: Any]]) ?? [])
                .compactMap { str($0["name"]).isEmpty ? nil : str($0["name"]) }
                .joined(separator: " / ")
            let ms = (row["dt"] as? NSNumber)?.doubleValue ?? (row["duration"] as? NSNumber)?.doubleValue ?? 0
            return FoundSong(id: "wy-\(id)", title: title, artist: artists,
                             duration: ms > 1000 ? ms / 1000 : ms, netID: id, source: "wy",
                             songmid: "\(id)",
                             albumName: str((row["al"] as? [String: Any])?["name"]))
        }
    }

    private static func searchTx(_ keyword: String) async -> [FoundSong] {
        guard let request = request("https://c.y.qq.com/soso/fcgi-bin/client_search_cp",
                params: ["aggr": "1", "cr": "1", "flag_qc": "0", "p": "1", "n": "10",
                         "w": keyword, "format": "json"],
                headers: ["Referer": "https://y.qq.com/"]),
              let obj = await json(request) as? [String: Any],
              let list = ((obj["data"] as? [String: Any])?["song"] as? [String: Any])?["list"] as? [[String: Any]]
        else { return [] }
        return list.compactMap { row in
            let title = str(row["songname"])
            let mid = str(row["songmid"])
            guard !title.isEmpty, !mid.isEmpty else { return nil }
            let artists = ((row["singer"] as? [[String: Any]]) ?? [])
                .compactMap { str($0["name"]).isEmpty ? nil : str($0["name"]) }
                .joined(separator: " / ")
            return FoundSong(id: "tx-\(mid)", title: title, artist: artists,
                             duration: (row["interval"] as? NSNumber)?.doubleValue ?? 0,
                             source: "tx", songmid: mid,
                             mediaMid: str(row["media_mid"] ?? row["strMediaMid"]),
                             songId: (row["songid"] as? NSNumber)?.int64Value ?? 0,
                             albumName: str(row["albumname"]))
        }
    }

    private static func searchKw(_ keyword: String) async -> [FoundSong] {
        guard let request = request("https://search.kuwo.cn/r.s",
                params: ["client": "kt", "all": keyword, "pn": "0", "rn": "10",
                         "uid": "794762570", "ver": "kwplayer_ar_9.2.2.1", "vipver": "1",
                         "show_copyright_off": "1", "newver": "1", "ft": "music",
                         "cluster": "0", "strategy": "2012", "encoding": "utf8",
                         "rformat": "json", "vermerge": "1", "mobi": "1", "issubtitle": "1"],
                headers: ["User-Agent": "okhttp/3.10.0"]),
              let obj = await json(request) as? [String: Any],
              let list = obj["abslist"] as? [[String: Any]]
        else { return [] }
        return list.compactMap { row in
            let title = str(row["SONGNAME"])
            let rid = str(row["MUSICRID"]).replacingOccurrences(of: "MUSIC_", with: "")
            guard !title.isEmpty, !rid.isEmpty else { return nil }
            return FoundSong(id: "kw-\(rid)", title: title, artist: str(row["ARTIST"]),
                             duration: Double(str(row["DURATION"])) ?? 0,
                             source: "kw", songmid: rid, albumName: str(row["ALBUM"]))
        }
    }

    private static func searchKg(_ keyword: String) async -> [FoundSong] {
        guard let request = request("https://mobilecdn.kugou.com/api/v3/search/song",
                params: ["format": "json", "keyword": keyword, "page": "1",
                         "pagesize": "10", "showtype": "1"]),
              let obj = await json(request) as? [String: Any],
              let list = (obj["data"] as? [String: Any])?["info"] as? [[String: Any]]
        else { return [] }
        return list.compactMap { row in
            let title = str(row["songname"])
            let hash = str(row["hash"])
            guard !title.isEmpty, !hash.isEmpty else { return nil }
            return FoundSong(id: "kg-\(hash)", title: title, artist: str(row["singername"]),
                             duration: (row["duration"] as? NSNumber)?.doubleValue ?? 0,
                             fileHash: hash, mixID: str(row["album_audio_id"]),
                             source: "kg", albumName: str(row["album_name"]))
        }
    }

    private static func searchMg(_ keyword: String) async -> [FoundSong] {
        guard let request = request("https://app.u.nf.migu.cn/pc/resource/song/item/search/v1.0",
                params: ["text": keyword, "pageNo": "1", "pageSize": "10"],
                headers: ["appid": "h5", "channel": "014X031", "subchannel": "014X031",
                          "platform": "H5", "ua": "Android_migu", "version": "6.8.8",
                          "Referer": "https://music.migu.cn/"]),
              let list = await json(request) as? [[String: Any]]
        else { return [] }
        return list.compactMap { row in
            let title = str(row["songName"])
            let copyrightId = str(row["copyrightId"])
            guard !title.isEmpty, !copyrightId.isEmpty else { return nil }
            let artists = ((row["singerList"] as? [[String: Any]]) ?? [])
                .compactMap { str($0["name"]).isEmpty ? nil : str($0["name"]) }
                .joined(separator: " / ")
            return FoundSong(id: "mg-\(copyrightId)", title: title, artist: artists,
                             duration: (row["duration"] as? NSNumber)?.doubleValue ?? 0,
                             source: "mg", songmid: copyrightId,
                             songId: Int64(str(row["songId"])) ?? 0,
                             copyrightId: copyrightId, albumName: str(row["album"]))
        }
    }

    // MARK: 拿播放地址（只走落雪音源）

    /// 拿一首歌的完整播放地址；拿不到返回 nil 并分清是不是会员问题，
    /// 界面照这个明说（会员才报会员，其余报暂时放不了）。
    static func playbackURL(for song: FoundSong) async -> (url: URL?, likelyMember: Bool) {
        let outcome = await CustomSongSource.shared.playbackURL(for: song) { candidate in
            await verifyStream(candidate, expectedDuration: song.duration)
        }
        return (outcome.url, outcome.failure == .member)
    }

    /// 在线流请求头：Referer 只给网易域名带，其他平台不带
    /// （全平台都带网易 Referer 个别 CDN 会拒）。
    static func streamHeaders(for url: URL) -> [String: String] {
        var headers = ["User-Agent": browserUA]
        let host = url.host?.lowercased() ?? ""
        if host.hasSuffix("music.126.net") || host.hasSuffix("music.163.com") {
            headers["Referer"] = "https://music.163.com/"
        }
        return headers
    }

    /// 验播放地址真能出声且是对版整首：只看响应头就取消下载，
    /// 不把整首下完。查三样：状态/Content-Type、总大小下限、
    /// 能拿到时长就与搜出时长比对（差 8 秒以上是不对版，换下一档）。
    /// 总大小下限按时长×6000 字节（约 48kbps）：128k 整首约每秒
    /// 16000 字节、64k 低码率约 8000，试听片段/残缺文件远低于下限，
    /// 不误杀低码率整首。拿不到总大小/时长就不靠这两项拦。
    private static func verifyStream(_ url: URL, expectedDuration: TimeInterval) async -> Bool {
        var request = URLRequest(url: url)
        request.timeoutInterval = 8
        request.setValue("bytes=0-2047", forHTTPHeaderField: "Range")
        for (field, value) in streamHeaders(for: url) {
            request.setValue(value, forHTTPHeaderField: field)
        }
        guard let http = await StreamHeadProbe.head(request),
              [200, 206].contains(http.statusCode) else { return false }
        let type = (http.value(forHTTPHeaderField: "Content-Type") ?? "").lowercased()
        if type.contains("text/html") || type.contains("application/json") { return false }
        if expectedDuration > 0, let total = totalSize(of: http),
           Double(total) < expectedDuration * 6000 {
            return false
        }
        if expectedDuration > 0,
           let actual = await streamDuration(url),
           abs(actual - expectedDuration) > 8 {
            return false
        }
        return true
    }

    /// 响应头里的文件总大小：206 看 Content-Range 的总数，
    /// 200 看 Content-Length；都拿不到返回 nil。
    private static func totalSize(of http: HTTPURLResponse) -> Int64? {
        if let range = http.value(forHTTPHeaderField: "Content-Range"),
           let totalText = range.split(separator: "/").last,
           let total = Int64(totalText.trimmingCharacters(in: .whitespaces)), total > 0 {
            return total
        }
        if http.statusCode == 200, http.expectedContentLength > 0 {
            return http.expectedContentLength
        }
        return nil
    }

    /// 读流的真实时长（最多等 4 秒）：读不到/超时返回 nil，
    /// 调用方不靠时长拦，只靠总大小下限。
    private static func streamDuration(_ url: URL) async -> TimeInterval? {
        let asset = AVURLAsset(url: url, options: [
            "AVURLAssetHTTPHeaderFieldsKey": streamHeaders(for: url),
        ])
        return await withTaskGroup(of: TimeInterval?.self) { group in
            group.addTask {
                guard let duration = try? await asset.load(.duration) else { return nil }
                let seconds = CMTimeGetSeconds(duration)
                return seconds.isFinite && seconds > 0 ? seconds : nil
            }
            group.addTask {
                try? await Task.sleep(nanoseconds: 4_000_000_000)
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
    }
}

/// 只拿响应头的探针：头一到就取消任务，不下载音频本体
/// （服务器忽略 Range 时也不会把整首下完）。
private final class StreamHeadProbe: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private var continuation: CheckedContinuation<HTTPURLResponse?, Never>?
    private let lock = NSLock()
    private var finished = false

    static func head(_ request: URLRequest) async -> HTTPURLResponse? {
        let probe = StreamHeadProbe()
        let session = URLSession(configuration: .ephemeral, delegate: probe, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        return await withCheckedContinuation { continuation in
            probe.continuation = continuation
            session.dataTask(with: request).resume()
        }
    }

    private func finish(_ response: HTTPURLResponse?) {
        lock.lock()
        guard !finished else { lock.unlock(); return }
        finished = true
        let continuation = self.continuation
        self.continuation = nil
        lock.unlock()
        continuation?.resume(returning: response)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask,
                    didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        finish(response as? HTTPURLResponse)
        completionHandler(.cancel)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    didCompleteWithError error: Error?) {
        finish(nil)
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
    @State private var sourceLink = ""
    @State private var sourceMessage = ""
    @State private var sourceMeta: CustomSongSource.Meta?
    @State private var showingSourcePicker = false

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
                // 音源：默认落雪整合脚本运行时拉取；用户也能自己导入脚本
                // （链接或文件）顶掉默认的，存本机，在线听不放服务器。
                Section {
                    if let meta = sourceMeta {
                        HStack(spacing: 10) {
                            Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(meta.name).font(.subheadline).lineLimit(1)
                                Text("已导入 · 支持 \(meta.platforms.joined(separator: "/"))")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("移除") {
                                Task {
                                    sourceMessage = await CustomSongSource.shared.remove()
                                    sourceMeta = nil
                                }
                            }
                            .font(.subheadline)
                            .buttonStyle(.borderless)
                        }
                        .padding(.vertical, 2)
                    } else {
                        Text("默认用落雪音源在线听。也可以导入自己的音源脚本顶掉默认的。")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    HStack(spacing: 10) {
                        TextField("粘贴音源脚本链接", text: $sourceLink)
                            .textFieldStyle(.plain)
                            .autocorrectionDisabled()
                            .textInputAutocapitalization(.never)
                        Button("导入") {
                            let link = sourceLink
                            sourceMessage = "正在导入音源…"
                            Task {
                                sourceMessage = await CustomSongSource.shared.importFromLink(link)
                                sourceMeta = CustomSongSource.shared.currentMeta()
                                if sourceMeta != nil { sourceLink = "" }
                            }
                        }
                        .font(.subheadline.weight(.medium))
                        .buttonStyle(.borderless)
                        .disabled(sourceLink.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                    .padding(.vertical, 4)
                    Button {
                        showingSourcePicker = true
                    } label: {
                        Label("从文件导入音源脚本", systemImage: "doc.badge.plus")
                            .font(.subheadline.weight(.medium))
                    }
                    .buttonStyle(.borderless)
                    if !sourceMessage.isEmpty {
                        Text(sourceMessage).font(.caption).foregroundStyle(.secondary)
                    }
                } header: {
                    Text("音源")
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
                if !toastMessage.isEmpty || !player.playbackNotice.isEmpty {
                    Text(toastMessage.isEmpty ? player.playbackNotice : toastMessage)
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
            .animation(.easeInOut(duration: 0.25), value: player.playbackNotice)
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
            }
            .sheet(isPresented: $showingSourcePicker) {
                DocumentPicker(contentTypes: [.data, .text]) { url in
                    sourceMessage = "正在导入音源…"
                    Task {
                        sourceMessage = await CustomSongSource.shared.importFromFile(url)
                        sourceMeta = CustomSongSource.shared.currentMeta()
                    }
                }
            }
            .onAppear { sourceMeta = CustomSongSource.shared.currentMeta() }        }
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
