// ContentView.swift
// 助手：参考探测（HotBox）一比一复刻界面 + 复制令牌。
// 界面结构、步骤、图标、文案逐字照搬参考探测：
//   状态卡（链路通 / 部分通）→ 载体卡（选择载体文件夹 / 换一个载体文件夹 /
//   清除）→ 步骤列表（VoiceShortcuts XPC → FileProvider bookmark →
//   Containers / Media / Library 三条探测路）→ 日志（HotBox probe log）→
//   页脚（hotd0g App / lostfnm   /   AGPL-3.0）。
// 唯一新增功能：「复制令牌」按钮——探测拿到读写令牌后，把令牌合并复制到
// 剪贴板（格式与令牌助手一致：container= / media= / library= 每行一条，
// 壁纸匣「导入令牌」按行解析）；没拿到令牌时按钮置灰。除这个按钮外
// 不加任何自己的东西。
// 探测流程照参考探测实证的走法（垫层原样复用）：
//   连接 VoiceShortcuts XPC → 载体书签就绪（启动即自签，照参考探测
//   adoptSelfCarrier；垫层候选链最前面会扫 App Group 共享位置的
//   HBCarrier.bookmark）→ 容器 / 照片走 photos 穿越路、Library 走
//   LocalStorage fid 路，逐条拿读写沙盒扩展（令牌）。

import SwiftUI
import UIKit

/// 步骤行：图标 + 标题 + 详情。state：0 等待 / 1 通 / 2 断 / 3 提醒。
struct ProbeRow: Identifiable {
    let id = UUID()
    var icon: String = "clock.arrow.circlepath"
    var title: String
    var detail: String = ""
    var state: Int = 0
}

struct ContentView: View {
    /// 步骤行（5 条：连接、书签、三条探测路）。
    @State private var rows: [ProbeRow] = []
    /// 是否正在跑。
    @State private var running = false
    /// 本轮是否已跑完（决定状态卡显示链路通 / 部分通）。
    @State private var finished = false
    /// 三条探测路是否全通。
    @State private var allPass = false
    /// 已记住载体（自签 / 导入都算）。
    @State private var hasCarrier = false
    /// 已记住载体的路径（「载体已记住：」后面显示）。
    @State private var carrierPath = ""
    /// 载体环节的错误提示（如「这个文件夹没有 FileProvider id」）。
    @State private var carrierError = ""
    /// 正在恢复授权（启动时有记住的载体，正在恢复）。
    @State private var restoring = false
    /// 上次结果的时间（「已记住载体与上次结果（…），正在恢复授权…」用）。
    @State private var lastRun = ""
    /// 拿到的令牌（路线标识 → 原始串，未消费）。
    @State private var tokens: [String: String] = [:]
    /// 页面日志（最近 400 行）。
    @State private var logs: [String] = []
    /// 日志区展开 / 收起。
    @State private var logExpanded = true
    /// 文件夹选择器。
    @State private var showPicker = false
    /// 本次启动是否已自动开跑过（onAppear 可能多次回调，只自动跑一次）。
    @State private var autoStarted = false

    /// 探测路：界面显示的路径（照参考探测逐字）/ 垫层拿令牌的目标路径 /
    /// 路线标识 / 剪贴板前缀。容器 / 照片走 photos 穿越路（真机反复实证
    /// 可通）；Library 走 LocalStorage fid 路（真机实证可通）。
    private let probes: [(label: String, target: String, route: String, prefix: String)] = [
        ("/private/var/mobile/Containers", "/private/var/mobile/Containers/Data/Application", "photos", "container"),
        ("/private/var/mobile/Media", "/private/var/mobile/Media", "photos", "media"),
        ("/private/var/mobile/Library", "/private/var/mobile/Library", "fid", "library"),
    ]

    // 界面文案：照参考探测逐字（字面量编译会丢，统一常量引用）。
    private let textAllPass = "链路通"
    private let textPartial = "部分通"
    private let textAllPassDetail = "本机这套签名下全通：应用容器与相册媒体都能读写，其他 hotd0g App 可用"
    private let textPartialDetail = "应用容器或相册媒体没点亮："
    private let textBrokenDetail = "本机这套签名下，链路断在下面某一步"
    private let textNoCarrier = "还没选过载体，选一次以后会记住"
    private let textCarrierRemembered = "载体已记住："
    private let textPickCarrier = "选择载体文件夹"
    private let textChangeCarrier = "换一个载体文件夹"
    private let textPickHint = "先点「选择载体」，挑一个「我的 iPhone」下的文件夹"
    private let textNoFpid = "这个文件夹没有 FileProvider id"
    private let textResumeFail = "resume 失败：签名档位不对，或 daemon 拒绝该进程"
    private let textResumePass = "resume 成功，daemon 接受本次连接"
    private let textBookmarkForge = "伪造 FileProvider bookmark"
    private let textBookmarkFail = "bookmark 生成失败"
    private let textBookmarkPass = "自带 bookmark 已就绪，fpid 重写完成"
    private let textSkipped = "上一步没通，未执行"
    private let textConsumeFail = "consume 返回 -1：路径越界或被拒"
    private let textSystemLibraryNote = "（系统资料库受数据保护，伪造不了，不影响使用）"
    private let textRunning = "正在连接 VoiceShortcuts、伪造 bookmark、领取沙盒扩展"
    private let textWaitingProbe = "已记住载体，等待检测"
    private let textClearDone = "已清除记住的载体、上次结果和日志"
    private let textStepXPC = "VoiceShortcuts XPC"
    private let textStepBookmark = "FileProvider bookmark"
    private let textLogTitle = "HotBox probe log"
    private let textCopyToken = "复制令牌"
    private let textClear = "清除"
    private let textShare = "分享"
    private let footerApp = "hotd0g App"
    private let footerLicense = "lostfnm   /   AGPL-3.0"
    private let iconPass = "checkmark.circle.fill"
    private let iconFail = "xmark.circle.fill"
    private let iconWarn = "exclamationmark.triangle.fill"
    private let iconPending = "clock.arrow.circlepath"
    private let iconSeal = "checkmark.seal.fill"
    private let iconPickFolder = "folder.badge.plus"
    private let iconPickedFolder = "folder.fill.badge.checkmark"
    private let iconShare = "square.and.arrow.up"

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 14) {
                    statusCard
                    carrierCard
                    tokenCard
                    ForEach(rows) { row in
                        stepCard(row)
                    }
                    logCard
                    footer
                }
                .padding()
            }
            .navigationTitle("助手")
            .onAppear(perform: onFirstAppear)
            .fileImporter(isPresented: $showPicker, allowedContentTypes: [.folder]) { result in
                pickCarrier(result)
            }
        }
    }

    // MARK: - 状态卡

    private var statusCard: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                if finished {
                    Image(systemName: allPass ? iconSeal : iconWarn)
                        .foregroundStyle(allPass ? .green : .orange)
                    Text(allPass ? textAllPass : textPartial)
                        .font(.title3.weight(.bold))
                        .foregroundStyle(allPass ? .green : .orange)
                } else {
                    ProgressView()
                    Text(running ? textRunning : textWaitingProbe)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity)

            if finished {
                Text(summaryLine)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if restoring {
                Text(restoringText)
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding()
        .background(Cards.background)
    }

    private var summaryLine: String {
        if allPass { return textAllPassDetail }
        let lit = probes
            .filter { tokens[$0.prefix] == nil }
            .map { $0.label }
            .joined(separator: "、")
        return tokens.isEmpty ? textBrokenDetail : textPartialDetail + lit
    }

    private var restoringText: String {
        lastRun.isEmpty
            ? "已记住载体，正在恢复授权…"
            : "已记住载体与上次结果（\(lastRun)），正在恢复授权…"
    }

    // MARK: - 载体卡

    private var carrierCard: some View {
        VStack(spacing: 8) {
            if hasCarrier {
                HStack(spacing: 6) {
                    Image(systemName: iconPickedFolder).foregroundStyle(.green)
                    Text(textCarrierRemembered).font(.subheadline)
                }
                Text(carrierPath)
                    .font(.caption2.monospaced())
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                Button {
                    showPicker = true
                } label: {
                    Label(textChangeCarrier, systemImage: iconPickedFolder)
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(AssistButtonStyle())
            } else {
                Text(textNoCarrier)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Button {
                    showPicker = true
                } label: {
                    Label(textPickCarrier, systemImage: iconPickFolder)
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(AssistButtonStyle())
                Text(textPickHint)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !carrierError.isEmpty {
                Text(carrierError)
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Button(role: .destructive) {
                clearAll()
            } label: {
                Text(textClear)
                    .font(.caption.weight(.semibold))
            }
            .buttonStyle(.plain)
            .foregroundStyle(.red)
        }
        .padding()
        .frame(maxWidth: .infinity)
        .background(Cards.background)
    }

    // MARK: - 复制令牌（唯一新增功能）

    private var tokenCard: some View {
        Button {
            copyTokens()
        } label: {
            Text(textCopyToken).frame(maxWidth: .infinity)
        }
        .disabled(tokens.isEmpty)
        .buttonStyle(AssistButtonStyle())
        .opacity(tokens.isEmpty ? 0.4 : 1.0)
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
        appendLog("已复制 \(tokens.count) 条令牌到剪贴板（\(merged.utf8.count) 字符，每行一条带前缀）。")
    }

    // MARK: - 步骤卡

    private func stepCard(_ row: ProbeRow) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Image(systemName: row.icon)
                    .foregroundStyle(row.state == 1 ? .green : (row.state == 2 ? .red : (row.state == 3 ? .orange : .secondary)))
                Text(row.title)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(2)
            }
            if !row.detail.isEmpty {
                Text(row.detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding()
        .background(Cards.background)
    }

    // MARK: - 日志卡 + 页脚

    private var logCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Button {
                    withAnimation { logExpanded.toggle() }
                } label: {
                    Text(textLogTitle)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                Spacer()
                Button {
                    shareLogAsTxt()
                } label: {
                    Label(textShare, systemImage: iconShare)
                        .font(.caption.weight(.semibold))
                }
                .buttonStyle(.plain)
                .disabled(logs.isEmpty)
            }
            if logExpanded {
                Text(logs.joined(separator: "\n"))
                    .font(.system(.caption2, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding()
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Cards.background)
    }

    private var footer: some View {
        VStack(spacing: 2) {
            Text(footerApp)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            Text(footerLicense)
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: - 流程

    /// 首次出现：有记住的载体直接恢复授权开跑；没有就自动自签
    /// （照参考探测：启动即自签，全程零点击），失败才停在引导上。
    private func onFirstAppear() {
        guard !autoStarted else { return }
        autoStarted = true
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
        guard logs.isEmpty else { return }
        let prev = hd_read_log_file(100) ?? []
        guard !prev.isEmpty else { return }
        logs.append("----- 上次运行（落盘日志，最近 100 行）-----")
        for line in prev { logs.append(line) }
        logs.append("----- 上次运行结束，本次运行日志从下面继续 -----")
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
                    appendLog("【自签载体】装失败：\(res?["error"] as? String ?? "未知原因")")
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
                        carrierError = textNoFpid
                        appendLog("【载体】导入失败：\(res?["error"] as? String ?? "未知原因")")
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
        rows = [ProbeRow(title: textStepXPC)] +
            [ProbeRow(title: textStepBookmark)] +
            probes.map { ProbeRow(title: $0.label) }
        DispatchQueue.global(qos: .userInitiated).async {
            hd_set_logger { line in
                DispatchQueue.main.async { appendLog(line ?? "") }
            }
            // 步骤一：VoiceShortcuts XPC。
            let conn = hd_connect()
            if (conn?["ok"] as? Bool) == true {
                self.setMainState {
                    self.rows[0] = ProbeRow(icon: self.iconPass, title: self.textStepXPC,
                                            detail: self.textResumePass, state: 1)
                }
                appendLog("【连接】\(self.textResumePass)")
            } else {
                self.setMainState {
                    self.rows[0] = ProbeRow(icon: self.iconFail, title: self.textStepXPC,
                                            detail: self.textResumeFail, state: 2)
                    for i in 1..<self.rows.count {
                        self.rows[i] = ProbeRow(icon: self.iconFail, title: self.rows[i].title,
                                                detail: self.textSkipped, state: 2)
                    }
                }
                self.finishProbe()
                return
            }
            // 步骤二：FileProvider bookmark（载体已在启动 / 自签时装好）。
            self.setMainState {
                self.rows[1] = ProbeRow(icon: self.iconPass, title: self.textStepBookmark,
                                        detail: self.textBookmarkPass, state: 1)
            }
            appendLog("【书签】\(self.textBookmarkPass)")
            // 步骤三到五：三条探测路。
            for (idx, p) in self.probes.enumerated() {
                let rowIdx = idx + 2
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
                    self.setMainState {
                        self.rows[rowIdx] = ProbeRow(icon: self.iconFail, title: p.label,
                                                     detail: self.textConsumeFail, state: 2)
                    }
                    appendLog("【失败】\(p.label)：超过 \(Int(budget)) 秒没跑完，放弃等待。")
                    continue
                }
                let res = box.value
                if (res?["ok"] as? Bool) == true,
                   let tok = res?["token"] as? String, !tok.isEmpty {
                    self.setMainState {
                        self.tokens[p.prefix] = tok
                        self.rows[rowIdx] = ProbeRow(icon: self.iconPass, title: p.label,
                                                     detail: "拿到读写的沙盒扩展，共 \(res?["tokenBytes"] as? Int ?? 0) 字节", state: 1)
                    }
                    appendLog("【令牌】\(p.label)到手（\(res?["tokenClass"] as? String ?? "?")，\(res?["tokenBytes"] as? Int ?? 0) 字节）。")
                } else {
                    self.setMainState {
                        self.rows[rowIdx] = ProbeRow(icon: self.iconFail, title: p.label,
                                                     detail: self.textConsumeFail, state: 2)
                    }
                    appendLog("【失败】\(p.label)：\(res?["error"] as? String ?? res?["detail"] as? String ?? "未知原因")")
                }
            }
            // Library 行补一条系统资料库说明（照参考探测逐字）。
            self.setMainState {
                if self.rows[4].state == 1 {
                    self.rows[4].detail += "\n" + self.textSystemLibraryNote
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
            appendLog("===== 结束：\(verdict)，拿到 \(tokens.count) 条令牌 =====")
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
        rows = []
        finished = false
        allPass = false
        lastRun = ""
        logs = [textClearDone]
    }

    /// 分享日志：把落盘日志导出成 txt 走系统分享面板。
    private func shareLogAsTxt() {
        let path = (NSTemporaryDirectory() as NSString).appendingPathComponent("helper-log.txt")
        let body = (try? String(contentsOfFile: path, encoding: .utf8))
            .flatMap { $0.isEmpty ? nil : $0 } ?? logs.joined(separator: "\n")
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

    private func appendLog(_ line: String) {
        DispatchQueue.main.async {
            logs.append(line)
            if logs.count > 400 { logs.removeFirst(logs.count - 400) }
        }
    }

    private func setMainState(_ update: @escaping () -> Void) {
        DispatchQueue.main.async(execute: update)
    }
}

/// 卡片背景：半透明白圆角。
private enum Cards {
    static var background: some View {
        RoundedRectangle(cornerRadius: 14)
            .fill(Color(.secondarySystemBackground).opacity(0.6))
    }
}

/// 单条路的结果盒子：后台线程写入，超时等待方读取。
private final class RouteResultBox {
    var value: [AnyHashable: Any]?
}

/// 按钮样式：玻璃胶囊（iOS 26+），低版本回退半透明白胶囊。
struct AssistButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 20).padding(.vertical, 10)
            .background {
                if #available(iOS 26.0, *) {
                    Capsule().glassEffect(.clear)
                } else {
                    Capsule().fill(.white.opacity(0.06))
                }
            }
            .scaleEffect(configuration.isPressed ? 0.94 : 1.0)
            .animation(.spring(response: 0.35, dampingFraction: 0.55), value: configuration.isPressed)
            .opacity(configuration.isPressed ? 0.7 : 1.0)
    }
}
