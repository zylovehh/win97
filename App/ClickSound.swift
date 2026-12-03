import AVFoundation

/// 短促“咯哒”点击声：系统音频合成，不用音频文件。
/// 用 AVAudioEngine 现场合成一段正弦突发（1900Hz、指数衰减约 60ms，
/// 再叠一点高频噪声提亮），卡片滑到中间停稳、点小卡滑到中间、切换模式时响一声。
/// 默认开着。合成失败就静默（不响也不崩），不影响别的。
final class ClickSound {
    static let shared = ClickSound()

    /// 是否开着（默认开）。
    var enabled = true

    private var engine: AVAudioEngine?
    private var player: AVAudioPlayerNode?
    private var buffer: AVAudioPCMBuffer?
    /// 上次响的时间：60ms 内节流（正好一声的长度），猛甩时每过一张卡都响一声，
    /// 不叠成一片，也不把快滑过去的卡漏掉。
    private var lastPlay = Date.distantPast
    private let lock = NSLock()

    private init() {}

    /// 预热：进目录页时先把引擎建好，第一声不迟到。建失败就静默，下次响时再试。
    func prepare() {
        lock.lock()
        defer { lock.unlock() }
        ensureEngineLocked()
    }

    /// 响一声。
    func play() {
        guard enabled else { return }
        let now = Date()
        lock.lock()
        defer { lock.unlock() }
        guard now.timeIntervalSince(lastPlay) > 0.06 else { return }
        lastPlay = now
        ensureEngineLocked()
        guard let player, let buffer else { return }
        // .interrupts：正在响的截断重播，点按手感跟手，不拖泥带水。
        player.scheduleBuffer(buffer, at: nil, options: .interrupts, completionHandler: nil)
        if !player.isPlaying { player.play() }
    }

    private func ensureEngineLocked() {
        if engine != nil { return }
        guard let format = AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 1) else { return }
        // 合成 60ms 的点击：1900Hz 正弦 × 指数衰减 + 一点高频噪声。
        let frameCount = AVAudioFrameCount(44100 * 0.06)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frameCount) else { return }
        buffer.frameLength = frameCount
        guard let data = buffer.floatChannelData else { return }
        let channel = data[0]
        for i in 0..<Int(frameCount) {
            let t = Double(i) / 44100
            let decay = exp(-t * 90)
            let sine = sin(2 * Double.pi * 1900 * t) * decay
            let noise = Double.random(in: -1...1) * 0.3 * exp(-t * 220)
            channel[i] = Float((sine + noise) * 0.5)
        }
        let engine = AVAudioEngine()
        let player = AVAudioPlayerNode()
        engine.attach(player)
        engine.connect(player, to: engine.mainMixerNode, format: format)
        do {
            try engine.start()
        } catch {
            return
        }
        self.buffer = buffer
        self.player = player
        self.engine = engine
    }
}
