// ContentView.swift
// 助手：界面照用户提供的两张参考探测（hotg0g）真机截图一比一复刻：
//   初始态「钥匙未连接」+ 成功态「钥匙已链接」。文案逐字照搬截图。
// 底层探测逻辑不动（VoiceShortcuts XPC → FileProvider bookmark →
// Containers / Media / Library 三条探测路拿读写沙盒扩展=令牌）。
// 唯一新增功能：「复制钥匙」按钮——拿到令牌后把令牌合并复制到剪贴板
// （格式与令牌助手一致：container= / media= / library= 每行一条，
// 壁纸匣「导入令牌」按行解析）；没拿到令牌时按钮置灰。

import SwiftUI
import UIKit

/// 日志行：图标 + 文案 + 时间（+ 右侧状态标签）。
struct LogEntry: Identifiable {
    let id = UUID()
    var icon: String
    var iconColor: Color
    var text: String
    var time: String
    var label: String? = nil
    var labelColor: Color = .green
}

struct ContentView: View {
    /// 是否正在跑。
    @State private var running = false
    /// 本轮是否已跑完。
    @State private var finished = false
    /// 三条探测路是否全通。
    @State private var allPass = false
    /// 已记住载体（自签 / 导入都算）。
    @State private var hasCarrier = false
    /// 已记住载体的路径。
    @State private var carrierPath = ""
    /// 载体环节的错误提示。
    @State private var carrierError = ""
    /// 正在恢复授权。
    @State private var restoring = false
    /// 上次结果的时间。
    @State private var lastRun = ""
    /// 拿到的令牌（路线标识 → 原始串，未消费）。
    @State private var tokens: [String: String] = [:]
    /// 页面日志。
    @State private var logs: [LogEntry] = []
    /// 文件夹选择器。
    @State private var showPicker = false
    /// 本次启动是否已自动开跑过。
    @State private var autoStarted = false

    /// 探测路：界面显示的路径 / 垫层拿令牌的目标路径 / 路线标识 / 剪贴板前缀。
    private let probes: [(label: String, target: String, route: String, prefix: String)] = [
        ("/private/var/mobile/Containers", "/private/var/mobile/Containers/Data/Application", "photos", "container"),
        ("/private/var/mobile/Media", "/private/var/mobile/Media", "photos", "media"),
        ("/private/var/mobile/Library", "/private/var/mobile/Library", "fid", "library"),
    ]

    // 界面文案：照截图逐字。
    @State private var copied = false
    private let textTitle = "hotg0g"
    private let textSubtitle = "钥匙检测工具"
    private let textLinked = "钥匙已链接"
    private let textNotLinked = "钥匙未连接"
    private let textLinkedDetail = "三个根都已授权 其他App可用"
    private let textNeverRun = "还没跑过"
    private let textPickCarrier = "选择载体文件夹"
    private let textChangeCarrier = "换一个载体文件夹"
    private let textNoCarrierHint = "还没选过载体 · 选一次以后会记住"
    private let textCopyKey = "复制钥匙"
    private let textRerun = "重新检测"
    private let textLogTitle = "日志"
    private let textShare = "分享"
    private let textClear = "清除"
    private let textAllPass = "链路通"
    private let textPartial = "部分通"
    private let textPartialDetail = "应用容器或相册媒体没点亮："
    private let textNoFpid = "这个文件夹没有 FileProvider id"
    private let textConsumeFail = "consume 返回 -1：路径越界或被拒"
    private let textSystemLibraryNote = "（系统资料库受数据保护，伪造不了，不影响使用）"
    private let textSkipped = "上一步没通，未执行"
    private let textClearDone = "已清除记住的载体、上次结果和日志"
    // 初始态日志四行（照截图逐字）。
    private let idleLogs: [(icon: String, color: Color, text: String)] = [
        ("info.circle.fill", Color(red: 0.45, green: 0.65, blue: 0.95), "等待检测，尚未开始"),
        ("exclamationmark.triangle.fill", .yellow, "未选择载体文件夹"),
        ("exclamationmark.circle.fill", .red, "钥匙未通，无法继续检测"),
        ("clock.arrow.circlepath", .white.opacity(0.55), "选择载体后将自动记住路径"),
    ]

    var body: some View {
        ZStack {
            HoneycombBackground(vivid: finished && allPass)
                .ignoresSafeArea()
            ScrollView {
                VStack(spacing: 16) {
                    header
                    orb
                    statusTitle
                    if finished { pillsRow }
                    actionArea
                    logCard
                    bottomButtons
                    footer
                }
                .padding(.horizontal, 20)
                .padding(.top, 8)
                .padding(.bottom, 24)
            }
        }
        .onAppear(perform: onFirstAppear)
        .fileImporter(isPresented: $showPicker, allowedContentTypes: [.folder]) { result in
            pickCarrier(result)
        }
    }

    // MARK: - 顶部标题

    private var header: some View {
        ZStack {
            VStack(spacing: 6) {
                HStack(spacing: 10) {
                    Image("KeyIcon")
                        .resizable().scaledToFill()
                        .frame(width: 44, height: 44)
                        .clipShape(RoundedRectangle(cornerRadius: 11))
                    Text(textTitle)
                        .font(.system(size: 40, weight: .bold))
                        .foregroundStyle(.white)
                }
                Text(textSubtitle)
                    .font(.system(size: 17))
                    .foregroundStyle(.white.opacity(0.75))
                    .tracking(finished && allPass ? 6 : 2)
            }
            .frame(maxWidth: .infinity)
        }
        .overlay(alignment: .topTrailing) {
            Menu {
                Button(role: .destructive) {
                    clearAll()
                } label: {
                    Label(textClear, systemImage: "trash")
                }
            } label: {
                Image(systemName: "ellipsis.circle.fill")
                    .font(.title3)
                    .foregroundStyle(.white.opacity(0.65))
            }
        }
    }

    // MARK: - 钥匙圆球

    private var orb: some View {
        let success = finished && allPass
        return ZStack {
            Circle()
                .fill(RadialGradient(colors: [.white.opacity(success ? 0.38 : 0.14), .white.opacity(0.03)], center: .center, startRadius: 8, endRadius: 120))
            Circle()
                .stroke(.white.opacity(success ? 0.55 : 0.30), lineWidth: 1.5)
            Image(systemName: "key.fill")
                .font(.system(size: 86))
                .rotationEffect(.degrees(-35))
                .foregroundStyle(success
                    ? AnyShapeStyle(LinearGradient(colors: [Color(red: 1.00, green: 0.85, blue: 0.35), Color(red: 0.95, green: 0.60, blue: 0.10)], startPoint: .top, endPoint: .bottom))
                    : AnyShapeStyle(Color.white.opacity(0.28)))
                .shadow(color: success ? .orange.opacity(0.9) : .clear, radius: 18)
        }
        .frame(width: 216, height: 216)
        .shadow(color: success ? Color(red: 1.00, green: 0.75, blue: 0.30).opacity(0.55) : .black.opacity(0.35), radius: 34)
        .padding(.vertical, 6)
    }

    // MARK: - 状态标题

    private var statusTitle: some View {
        VStack(spacing: 8) {
            Text(finished && allPass ? textLinked : textNotLinked)
                .font(.system(size: 34, weight: .bold))
                .foregroundStyle(.white)
            if !subtitleLine.isEmpty {
                Text(subtitleLine)
                    .font(.system(size: 17))
                    .foregroundStyle(.white.opacity(0.85))
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity)
    }

    private var subtitleLine: String {
        if running { return restoring ? restoringText : "正在检测…" }
        if finished { return allPass ? textLinkedDetail : summaryLine }
        return textNeverRun
    }

    private var summaryLine: String {
        if allPass { return textLinkedDetail }
        let lit = probes
            .filter { tokens[$0.prefix] == nil }
            .map { $0.label }
            .joined(separator: "、")
        return tokens.isEmpty ? "" : textPartialDetail + lit
    }

    private var restoringText: String {
        lastRun.isEmpty
            ? "已记住载体，正在恢复授权…"
            : "已记住载体与上次结果（\(lastRun)），正在恢复授权…"
    }

    // MARK: - 状态胶囊（容器 / 媒体 / 资料库）

    private var pillsRow: some View {
        HStack(spacing: 10) {
            statusPill("cube", "容器", ok: tokens["container"] != nil)
            statusPill("photo.on.rectangle", "媒体", ok: tokens["media"] != nil)
            statusPill("cylinder.fill", "资料库", ok: tokens["library"] != nil)
        }
        .frame(maxWidth: .infinity)
    }

    private func statusPill(_ icon: String, _ name: String, ok: Bool) -> some View {
        HStack(spacing: 6) {
            Image(systemName: icon).font(.subheadline)
            Text(name).font(.subheadline.weight(.semibold))
            Image(systemName: ok ? "checkmark.circle.fill" : "xmark.circle.fill")
                .font(.subheadline)
                .foregroundStyle(ok ? .green : .red)
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 12).padding(.vertical, 8)
        .background(Capsule().fill(.white.opacity(0.16)))
        .overlay(Capsule().stroke(.white.opacity(0.25), lineWidth: 0.8))
    }

    // MARK: - 主按钮区

    private var actionArea: some View {
        VStack(spacing: 12) {
            if !finished {
                Button {
                    showPicker = true
                } label: {
                    Label(textPickCarrier, systemImage: "folder")
                        .font(.title3.weight(.bold))
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 14)
                        .background(Capsule().fill(LinearGradient(colors: [Color(red: 0.95, green: 0.50, blue: 0.05), Color(red: 0.80, green: 0.30, blue: 0.02)], startPoint: .top, endPoint: .bottom)))
                }
                .disabled(running)
                .opacity(running ? 0.5 : 1.0)
                if !hasCarrier {
                    Text(textNoCarrierHint)
                        .font(.subheadline)
                        .foregroundStyle(.white.opacity(0.70))
                }
                if !carrierError.isEmpty {
                    Text(carrierError)
                        .font(.caption)
                        .foregroundStyle(.yellow)
                        .multilineTextAlignment(.center)
                }
            }
            if !tokens.isEmpty { copyKeyButton }
        }
    }

    /// 复制钥匙（唯一新增功能）：拿到令牌才能点。
    private var copyKeyButton: some View {
        let enabled = !tokens.isEmpty
        return Button {
            copyTokens()
        } label: {
            Label(copied ? "已复制，去壁纸匣粘贴" : textCopyKey, systemImage: copied ? "checkmark.circle.fill" : "doc.on.doc")
                .font(.title3.weight(.bold))
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 14)
                .background(Capsule().fill(enabled
                    ? AnyShapeStyle(LinearGradient(colors: [Color(red: 0.30, green: 0.85, blue: 0.40), Color(red: 0.05, green: 0.65, blue: 0.30)], startPoint: .top, endPoint: .bottom))
                    : AnyShapeStyle(Color.white.opacity(0.14))))
        }
        .disabled(!enabled)
    }

    /// 复制：拿到的令牌合并成一份（每行一条带前缀），壁纸匣按行解析、分开存。
    private func copyTokens() {
        guard !tokens.isEmpty else { return }
        var lines: [String] = []
        for p in probes where tokens[p.prefix] != nil {
            lines.append("\(p.prefix)=\(tokens[p.prefix]!)")
        }
        let merged = lines.joined(separator: "\n")
        UIPasteboard.general.string = merged
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        withAnimation { copied = true }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) {
            withAnimation { copied = false }
        }
        appendLog("已复制 \(tokens.count) 条令牌到剪贴板（\(merged.utf8.count) 字符，每行一条带前缀）。",
                  icon: "checkmark.circle.fill", color: .green, label: "成功")
    }

    // MARK: - 日志面板

    private var logCard: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Label(textLogTitle, systemImage: "chart.bar.fill")
                    .font(.headline)
                    .foregroundStyle(.white)
                Spacer()
                Button {
                    shareLogAsTxt()
                } label: {
                    Label(textShare, systemImage: "square.and.arrow.up")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 12).padding(.vertical, 6)
                        .background(Capsule().fill(.white.opacity(0.14)))
                }
            }
            .padding(.bottom, 6)
            // 日志框固定高度约 5 行，框内滑动，不撑长整页；新日志自动滚到底。
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(logs.enumerated()), id: \.element.id) { idx, e in
                            if idx > 0 {
                                Divider().overlay(Color.white.opacity(0.15))
                            }
                            logRow(e).id(e.id)
                        }
                    }
                }
                .frame(height: 220)
                .onChange(of: logs.count) { _ in
                    if let last = logs.last {
                        withAnimation { proxy.scrollTo(last.id, anchor: .bottom) }
                    }
                }
            }
        }
        .padding(16)
        .background(RoundedRectangle(cornerRadius: 20).fill(.white.opacity(0.10)))
        .overlay(RoundedRectangle(cornerRadius: 20).stroke(.white.opacity(0.15), lineWidth: 0.8))
    }

    private func logRow(_ e: LogEntry) -> some View {
        HStack(spacing: 8) {
            Image(systemName: e.icon)
                .font(.subheadline)
                .foregroundStyle(e.iconColor)
            if let label = e.label {
                Text(e.time)
                    .font(.caption.monospaced())
                    .foregroundStyle(.white.opacity(0.85))
                Text(e.text)
                    .font(.subheadline)
                    .foregroundStyle(.white)
                    .multilineTextAlignment(.leading)
                Spacer(minLength: 6)
                Text(label)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(e.labelColor)
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .background(Capsule().fill(e.labelColor.opacity(0.22)))
            } else {
                Text(e.text)
                    .font(.subheadline)
                    .foregroundStyle(.white.opacity(0.92))
                    .multilineTextAlignment(.leading)
                Spacer(minLength: 6)
                Text(e.time)
                    .font(.caption.monospaced())
                    .foregroundStyle(.white.opacity(0.55))
            }
        }
        .padding(.vertical, 9)
    }

    // MARK: - 底部按钮 + 页脚

    private var bottomButtons: some View {
        VStack(spacing: 12) {
            Button {
                if hasCarrier { runProbe() } else { adoptSelfCarrier() }
            } label: {
                Label(textRerun, systemImage: "arrow.clockwise")
                    .font(.title3.weight(.bold))
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 14)
                    .background(Capsule().fill(finished && allPass
                        ? AnyShapeStyle(LinearGradient(colors: [Color(red: 0.95, green: 0.55, blue: 0.10), Color(red: 0.88, green: 0.35, blue: 0.05)], startPoint: .top, endPoint: .bottom))
                        : AnyShapeStyle(Color.white.opacity(0.14))))
            }
            .disabled(running)
            .opacity(running ? 0.5 : 1.0)
            if hasCarrier {
                Button {
                    showPicker = true
                } label: {
                    Label(textChangeCarrier, systemImage: "folder")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                        .background(Capsule().fill(.white.opacity(0.16)))
                }
                .disabled(running)
            }
        }
    }

    private var footer: some View {
        VStack(spacing: 2) {
            Text("hotg0g")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.white.opacity(0.55))
            Text("钥匙检测工具")
                .font(.caption2)
                .foregroundStyle(.white.opacity(0.45))
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: - 流程（逻辑不动）

    /// 首次出现：有记住的载体直接恢复授权开跑；没有就自动自签
    /// （照参考探测：启动即自签，全程零点击），失败才停在引导上。
    private func onFirstAppear() {
        guard !autoStarted else { return }
        autoStarted = true
        if logs.isEmpty {
            let fmt = DateFormatter()
            fmt.dateFormat = "HH:mm:ss"
            let now = fmt.string(from: Date())
            logs = idleLogs.map { LogEntry(icon: $0.icon, iconColor: $0.color, text: $0.text, time: now) }
        }
        loadPreviousRun()
        if Self.hasRememberedCarrier() {
            hasCarrier = true
            carrierPath = Self.rememberedCarrierPath()
            restoring = true
            runProbe()
        } else {
            adoptSelfCarrier()
        }
    }

    /// 是否已有落盘的真载体（自签 / 导入载体都会写到这个文件）。
    static func hasRememberedCarrier() -> Bool {
        guard let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
        else { return false }
        return FileManager.default.fileExists(
            atPath: docs.appendingPathComponent("ImportedCarrier.bookmark").path)
    }

    static func rememberedCarrierPath() -> String {
        guard let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
        else { return "" }
        return docs.appendingPathComponent("ImportedCarrier.bookmark").path
    }

    /// 启动时把上次运行的落盘日志读回日志区（最近 100 行）。
    private func loadPreviousRun() {
        guard logs.count == idleLogs.count else { return }
        let prev = hd_read_log_file(100) ?? []
        guard !prev.isEmpty else { return }
        for line in prev { appendLog(line) }
        let fmt = DateFormatter()
        fmt.dateFormat = "MM-dd HH:mm"
        lastRun = fmt.string(from: Date())
    }

    /// 自签载体：给自己的沙盒主目录造书签（options 0，不经文件选择器），
    /// 书签自带 0x2070 真记录。装好后自动开跑。
    private func adoptSelfCarrier() {
        appendLog("【自签载体】开跑…")
        DispatchQueue.global(qos: .userInitiated).async {
            let res = hd_adopt_self_carrier()
            DispatchQueue.main.async {
                if (res?["ok"] as? Bool) == true {
                    hasCarrier = true
                    carrierPath = Self.rememberedCarrierPath()
                    carrierError = ""
                    appendLog("【自签载体】真载体装好了（blob \(res?["blobChars"] as? Int ?? 0) 字符，domain \(res?["domain"] as? String ?? "?")）。")
                    runProbe()
                } else {
                    carrierError = textNoFpid
                    appendLog("【自签载体】装失败：\(res?["error"] as? String ?? "未知原因")",
                              icon: "exclamationmark.circle.fill", color: .red, label: "失败")
                }
            }
        }
    }

    /// 文件夹选择器回包：把选中的文件夹书签吃进垫层当载体。
    private func pickCarrier(_ result: Result<URL, Error>) {
        switch result {
        case .failure:
            return
        case .success(let url):
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            guard let data = try? url.bookmarkData() else {
                carrierError = textNoFpid
                return
            }
            DispatchQueue.global(qos: .userInitiated).async {
                let res = hd_import_carrier(data)
                DispatchQueue.main.async {
                    if (res?["ok"] as? Bool) == true {
                        hasCarrier = true
                        carrierPath = url.path
                        carrierError = ""
                        appendLog("【载体】已导入：\(url.path)")
                        runProbe()
                    } else {
                        carrierError = res?["error"] as? String ?? textNoFpid
                        appendLog("【载体】导入失败：\(res?["error"] as? String ?? "未知原因")",
                                  icon: "exclamationmark.circle.fill", color: .red, label: "失败")
                    }
                }
            }
        }
    }

    /// 一键探测：连接 → 书签 → 三条路逐条拿读写沙盒扩展（令牌）。
    /// 每条路一个硬超时：垫层万一卡死，界面也能脱身报失败。
    private func runProbe() {
        guard !running else { return }
        running = true
        finished = false
        restoring = false
        tokens = [:]
        DispatchQueue.global(qos: .userInitiated).async {
            hd_set_logger { line in
                DispatchQueue.main.async { appendLog(line ?? "") }
            }
            // 步骤一：VoiceShortcuts XPC。
            let conn = hd_connect()
            if (conn?["ok"] as? Bool) == true {
                appendLog("【连接】resume 成功，daemon 接受本次连接",
                          icon: "checkmark.circle.fill", color: .green, label: "成功")
            } else {
                appendLog("【连接】resume 失败：签名档位不对，或 daemon 拒绝该进程",
                          icon: "xmark.circle.fill", color: .red, label: "失败")
                for p in probes {
                    appendLog("【跳过】\(p.label)：\(textSkipped)",
                              icon: "xmark.circle.fill", color: .red, label: "失败")
                }
                self.finishProbe()
                return
            }
            // 步骤二：FileProvider bookmark（载体已在启动 / 自签时装好）。
            appendLog("【书签】自带 bookmark 已就绪，fpid 重写完成",
                      icon: "checkmark.circle.fill", color: .green, label: "成功")
            // 步骤三到五：三条探测路。
            for p in self.probes {
                appendLog("----- \(p.label)开始（route \(p.route)）-----")
                let box = RouteResultBox()
                let sem = DispatchSemaphore(value: 0)
                DispatchQueue.global(qos: .userInitiated).async {
                    box.value = hd_export_token_route(p.target, p.route)
                    sem.signal()
                }
                // Library 的 fid 路含编号扫描，预算放宽到 120 秒。
                let budget: TimeInterval = p.route == "fid" ? 120 : 30
                if sem.wait(timeout: .now() + budget) == .timedOut {
                    appendLog("【失败】\(p.label)：超过 \(Int(budget)) 秒没跑完，放弃等待。",
                              icon: "xmark.circle.fill", color: .red, label: "失败")
                    continue
                }
                let res = box.value
                if (res?["ok"] as? Bool) == true,
                   let tok = res?["token"] as? String, !tok.isEmpty {
                    self.setMainState {
                        self.tokens[p.prefix] = tok
                    }
                    appendLog("【令牌】\(p.label)到手（\(res?["tokenClass"] as? String ?? "?")，\(res?["tokenBytes"] as? Int ?? 0) 字节）。",
                              icon: "checkmark.circle.fill", color: .green, label: "成功")
                } else {
                    appendLog("【失败】\(p.label)：\(res?["error"] as? String ?? res?["detail"] as? String ?? "未知原因")",
                              icon: "xmark.circle.fill", color: .red, label: "失败")
                }
            }
            // Library 通了补一条系统资料库说明（照参考探测逐字）。
            self.setMainState {
                if self.tokens["library"] != nil {
                    self.appendLog(self.textSystemLibraryNote)
                }
            }
            self.finishProbe()
        }
    }

    private func finishProbe() {
        setMainState {
            running = false
            finished = true
            allPass = tokens.count == probes.count
            let verdict = allPass ? textAllPass : textPartial
            appendLog("===== 结束：\(verdict)，拿到 \(tokens.count) 条令牌 =====",
                      icon: allPass ? "checkmark.seal.fill" : "exclamationmark.triangle.fill",
                      color: allPass ? .green : .yellow,
                      label: allPass ? "就绪" : "失败",
                      labelColor: allPass ? .green : .red)
        }
    }

    /// 清除：删掉记住的载体、上次结果和日志（照参考探测）。
    private func clearAll() {
        if let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first {
            try? FileManager.default.removeItem(at: docs.appendingPathComponent("ImportedCarrier.bookmark"))
            try? FileManager.default.removeItem(at: docs.appendingPathComponent("SharedToken"))
        }
        hasCarrier = false
        carrierPath = ""
        carrierError = ""
        tokens = [:]
        finished = false
        allPass = false
        lastRun = ""
        let fmt = DateFormatter()
        fmt.dateFormat = "HH:mm:ss"
        let now = fmt.string(from: Date())
        logs = idleLogs.map { LogEntry(icon: $0.icon, iconColor: $0.color, text: $0.text, time: now) }
        appendLog(textClearDone)
    }

    /// 分享日志：把落盘日志导出成 txt 走系统分享面板。
    private func shareLogAsTxt() {
        let path = (NSTemporaryDirectory() as NSString).appendingPathComponent("helper-log.txt")
        let body = (try? String(contentsOfFile: path, encoding: .utf8))
            .flatMap { $0.isEmpty ? nil : $0 } ?? logs.map { "\($0.time) \($0.text)" }.joined(separator: "\n")
        guard !body.isEmpty else { return }
        let fmt = DateFormatter()
        fmt.dateFormat = "yyyy-MM-dd HH:mm:ss"
        let header = "助手日志（导出时间：\(fmt.string(from: Date()))）\n\n"
        let file = FileManager.default.temporaryDirectory
            .appendingPathComponent("助手日志.txt")
        do {
            try Data((header + body).utf8).write(to: file, options: .atomic)
        } catch {
            appendLog("日志导出失败：\(error.localizedDescription)")
            return
        }
        presentShareSheet(file)
    }

    /// 直接在顶层视图控制器上弹系统分享面板（真机实证：sheet 里包
    /// UIActivityViewController 只出空白卡片，不走 SwiftUI sheet 包装）。
    private func presentShareSheet(_ file: URL) {
        let scenes = UIApplication.shared.connectedScenes
        guard let window = scenes
            .compactMap({ $0 as? UIWindowScene })
            .flatMap({ $0.windows })
            .first(where: { $0.isKeyWindow }),
              var top = window.rootViewController else {
            appendLog("分享面板弹不出来：找不到窗口")
            return
        }
        while let p = top.presentedViewController { top = p }
        let vc = UIActivityViewController(activityItems: [file], applicationActivities: nil)
        vc.popoverPresentationController?.sourceView = top.view
        top.present(vc, animated: true)
    }

    private func appendLog(_ line: String,
                           icon: String = "info.circle.fill",
                           color: Color = Color(red: 0.45, green: 0.65, blue: 0.95),
                           label: String? = nil,
                           labelColor: Color = .green) {
        DispatchQueue.main.async {
            let fmt = DateFormatter()
            fmt.dateFormat = "HH:mm:ss"
            logs.append(LogEntry(icon: icon, iconColor: color, text: line,
                                 time: fmt.string(from: Date()), label: label, labelColor: labelColor))
            if logs.count > 400 { logs.removeFirst(logs.count - 400) }
        }
    }

    private func setMainState(_ update: @escaping () -> Void) {
        DispatchQueue.main.async(execute: update)
    }
}

/// 单条路的结果盒子：后台线程写入，超时等待方读取。
private final class RouteResultBox {
    var value: [AnyHashable: Any]?
}

/// 背景：渐变 + 蜂窝六边形（照截图：初始态深蓝→暗红，成功态蓝→青→粉→橙）。
struct HoneycombBackground: View {
    var vivid: Bool

    var body: some View {
        ZStack {
            LinearGradient(colors: vivid
                ? [Color(red: 0.08, green: 0.32, blue: 0.85),
                   Color(red: 0.10, green: 0.72, blue: 0.88),
                   Color(red: 0.94, green: 0.42, blue: 0.55),
                   Color(red: 0.97, green: 0.62, blue: 0.12)]
                : [Color(red: 0.02, green: 0.07, blue: 0.20),
                   Color(red: 0.09, green: 0.05, blue: 0.16),
                   Color(red: 0.28, green: 0.07, blue: 0.04)],
                startPoint: .top, endPoint: .bottom)
            Canvas { ctx, size in
                let s: CGFloat = 24
                let w = sqrt(3) * s
                let cols = Int(size.width / w) + 3
                let rows = Int(size.height / (1.5 * s)) + 3
                for row in 0..<rows {
                    for col in 0..<cols {
                        let cx = w * CGFloat(col) + (row % 2 == 0 ? 0 : w / 2) - w
                        let cy = 1.5 * s * CGFloat(row) - s
                        var path = Path()
                        for i in 0..<6 {
                            let a = Double(i) * .pi / 3 - .pi / 2
                            let pt = CGPoint(x: cx + CGFloat(cos(a)) * s, y: cy + CGFloat(sin(a)) * s)
                            if i == 0 { path.move(to: pt) } else { path.addLine(to: pt) }
                        }
                        path.closeSubpath()
                        let seed = (row * 73 + col * 151) % 10
                        let op = 0.025 + Double(seed) * 0.005
                        ctx.fill(path, with: .color(.white.opacity(op)))
                        ctx.stroke(path, with: .color(.white.opacity(op * 1.8)), lineWidth: 1)
                    }
                }
            }
        }
    }
}
