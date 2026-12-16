// ContentView.swift
// 令牌助手界面：打开自动拿 + 手动重跑按钮 + 复制按钮 + 详细日志。
// 领权流程照参考探测实证的走法（V1.3 载体穿越直取）：
// 打开 App 自动开跑，容器/照片走 photos 穿越路、Library 走 LocalStorage
// fid 路——参考探测的
// 3/3 从来不是直领拿到的：它的容器/Media 走照片提供器穿越，Library 走
// LocalStorage fid；根路径书签直领系统不认（真机实证 EPERM），整条去掉。
// 每条独立记账，互不连累。
// Siri 权限开着照常通：连接层在 siri=present 时走 CONTROL getVoiceShortcuts
// 的既有路径（真机实证 CONTROL count=0 error=none），不设任何前置条件。
// 复制格式（每行一条，壁纸匣「导入令牌」按行解析）：
//   container=<容器路令牌>
//   media=<照片路令牌>
//   library=<Library路令牌>（LocalStorage fid 路，真机实证可通；
//   打容器方向的 fid 路一直被拒，不保留。壁纸匣侧解析不变。）
// 日志分环节记录（连接 → 载体穿越 → 令牌导出），
// 每一步通不通、卡在哪一步、错误码是什么都上屏。
// 日志区默认折叠（点「运行日志」展开/收起），「分享」按钮把落盘日志
// 导出成 令牌助手日志.txt 走系统分享面板。
//
// 载体书签自动落盘（V1.1）：拿令牌的同时，把本进程造好的 FileProvider
// 载体书签原样写到「文件」App 可见的共享位置（Documents/SharedToken，
// via LSSupportsOpeningDocumentsInPlace + UIFileSharingEnabled）。
// 探测工具启动后自动从该位置读载体书签采用，
// 不再弹「手动选取文件夹」。文件名固定 SharedCarrier.bookmark，
// 内容即 hd_export_token 用的同一份载体书签字节。

import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct ContentView: View {
    /// 页面日志（最近 400 行）。
    @State private var logs: [String] = []
    /// 拿到的令牌（路线标识 → 原始串，未消费）。
    @State private var tokens: [String: String] = [:]
    /// 是否正在跑。
    @State private var busy = false
    /// 本次启动是否已自动开跑过（onAppear 可能多次回调，只自动跑一次；
    /// 手动「拿令牌」按钮随时可重跑）。
    @State private var autoStarted = false
    /// 载体书签是否已写到共享目录（探测工具自动采用用）。
    @State private var sharedCarrierWritten = false
    /// 日志区默认折叠，点标题展开/收起。
    @State private var logExpanded = false
    /// 分享日志的 txt 文件（sheet 弹出系统分享面板用）。
    @State private var shareFileURL: URL?
    @State private var showShareSheet = false
    /// 导入真载体的文件选择器与导入状态。
    @State private var showCarrierPicker = false
    @State private var carrierImported = false
    /// 照参考探测的手动选目录：选个文件夹，系统选择器发的书签当真载体。
    @State private var showFolderPicker = false
    /// 启动时还没有真载体：先引导选目录，不自动开跑。
    @State private var carrierMissing = false

    /// 领权目标：界面名 / 目标路径 / 路线标识 / 剪贴板前缀。
    /// 容器/照片走 photos 穿越路（真机反复实证可通）；Library 走
    /// LocalStorage fid 路（真机实证可通，205 字节可写令牌）。
    /// 打容器方向的 fid 路真机一直被拒，不保留。
    private let routes: [(label: String, path: String, route: String, prefix: String)] = [
        ("容器路", "/private/var/mobile/Containers/Data/Application", "photos", "container"),
        ("照片路", "/private/var/mobile/Media", "photos", "media"),
        ("Library路", "/private/var/mobile/Library", "fid", "library"),
    ]

    // 界面文案：V1.1 实证直接写在视图里的字面量会被编译丢掉（二进制里
    // 找不到，真机上按钮空白、日志区缺失），改成常量引用再编译。
    private let titleIdle = "拿令牌"
    private let titleBusy = "拿令牌中…"
    private let titleCopy = "复制"
    private let titleImportCarrier = "导入载体（有真载体文件时先点这个）"
    private let titlePickFolder = "选目录当载体（照参考探测：先手动选个文件夹）"
    private let titleShare = "分享"
    private let iconShare = "square.and.arrow.up"
    private let iconExpanded = "chevron.down"
    private let iconFolded = "chevron.right"
    /// 日志区标题（带行数，展开/收起状态行）。
    private var logSectionTitle: String { "运行日志（\(logs.count) 行）" }

    var body: some View {
        NavigationStack {
            VStack(spacing: 16) {
                Button {
                    showFolderPicker = true
                } label: {
                    Text(titlePickFolder).frame(maxWidth: .infinity)
                }
                .buttonStyle(HelperButtonStyle())

                Button {
                    fetchAll()
                } label: {
                    Text(busy ? titleBusy : titleIdle)
                        .frame(maxWidth: .infinity)
                }
                .disabled(busy)
                .buttonStyle(HelperButtonStyle())

                Button {
                    copyTokens()
                } label: {
                    Text(titleCopy).frame(maxWidth: .infinity)
                }
                .disabled(tokens.isEmpty)
                .buttonStyle(HelperButtonStyle())

                Button {
                    showCarrierPicker = true
                } label: {
                    Text(titleImportCarrier).frame(maxWidth: .infinity)
                }
                .buttonStyle(HelperButtonStyle())

                if carrierMissing {
                    Text("第一步：先点「选目录当载体」挑个文件夹，装好真证再拿令牌。")
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if carrierImported {
                    Text("真载体已装入（重启也生效），拿令牌会优先用它。")
                        .font(.caption)
                        .foregroundStyle(.green)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if !tokens.isEmpty {
                    Text(tokens.count == 2
                         ? "拿到 2/2 条令牌，点「复制」去壁纸匣粘贴一次全导入。"
                         : "拿到 \(tokens.count) 条令牌，点「复制」去壁纸匣粘贴导入。")
                        .font(.caption)
                        .foregroundStyle(.green)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if sharedCarrierWritten {
                    Text("载体书签已自动共享（文件 › 令牌助手 › SharedToken），探测工具会自动采用，无需手动选文件夹。")
                        .font(.caption)
                        .foregroundStyle(.green)
                        .fixedSize(horizontal: false, vertical: true)
                }

                // 日志区：默认折叠成一行标题，点「运行日志」展开/收起；
                // 右侧分享按钮把日志导出成 txt 走系统分享面板。
                HStack {
                    Button {
                        withAnimation { logExpanded.toggle() }
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: logExpanded ? iconExpanded : iconFolded)
                            Text(logSectionTitle)
                        }
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    Spacer()
                    Button {
                        shareLogAsTxt()
                    } label: {
                        Label(titleShare, systemImage: iconShare)
                            .font(.caption.weight(.semibold))
                    }
                    .buttonStyle(.plain)
                    .disabled(logs.isEmpty)
                }
                if logExpanded {
                    ScrollView {
                        Text(logs.joined(separator: "\n"))
                            .font(.system(.caption2, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
            .padding()
            .navigationTitle("令牌助手")
            .onAppear(perform: onFirstAppear)
            .fileImporter(isPresented: $showFolderPicker, allowedContentTypes: [.folder]) { result in
                switch result {
                case .success(let url):
                    adoptPickedFolder(url)
                case .failure(let err):
                    appendLog("【选目录】没选成：\(err.localizedDescription)")
                }
            }
            .fileImporter(isPresented: $showCarrierPicker, allowedContentTypes: [.data]) { result in
                switch result {
                case .success(let url):
                    importCarrier(from: url)
                case .failure(let err):
                    appendLog("【导入载体】没选成文件：\(err.localizedDescription)")
                }
            }
            .sheet(isPresented: $showShareSheet) {
                if let url = shareFileURL {
                    ActivityView(items: [url])
                }
            }
        }
    }

    /// 首次出现：读回上次运行日志。有真载体（选过目录/导入过）才自动开跑；
    /// 没有就先停在「选目录」这一步引导用户，顺序别颠倒——先拿真证再跑路。
    private func onFirstAppear() {
        loadPreviousRun()
        guard !autoStarted else { return }
        autoStarted = true
        if Self.hasImportedCarrier() {
            carrierImported = true
            fetchAll()
        } else {
            carrierMissing = true
            appendLog("第一步：点「选目录当载体」挑个文件夹（系统亲手发的真证，27.3 只认这个），装好自动开跑。")
        }
    }

    /// 是否已有落盘的真载体（选目录/导入载体都会写到这个文件）。
    static func hasImportedCarrier() -> Bool {
        guard let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
        else { return false }
        return FileManager.default.fileExists(
            atPath: docs.appendingPathComponent("ImportedCarrier.bookmark").path)
    }

    /// 启动时把上次运行的落盘日志读回日志区（最近 100 行）。
    /// 闪退后重开 App，从这里能看到上次卡在哪条路哪一步。
    private func loadPreviousRun() {
        guard logs.isEmpty else { return }
        let prev = hd_read_log_file(100) ?? []
        guard !prev.isEmpty else { return }
        logs.append("----- 上次运行（落盘日志，最近 100 行）-----")
        for line in prev { logs.append(line) }
        logs.append("----- 上次运行结束，本次运行日志从下面继续 -----")
    }

    /// 一键拿令牌：照参考探测实证的走法，直接跑载体穿越路（photos 路）。
    /// 参考探测的 3/3 从来不是直领拿到的——它的容器/Media 走照片提供器穿越，
    /// Library 走 LocalStorage fid；整根直领是系统不认的路，已去掉。
    /// 三条各自独立记账：容器/照片 30 秒硬超时，Library 的 fid 路
    /// 含编号扫描，放宽到 120 秒。
    private func fetchAll() {
        guard !busy else { return }
        busy = true
        tokens = [:]
        appendLog("===== 一键拿令牌开始（载体穿越直取）=====")
        // 垫层日志（连接、书签/载体、解析、令牌）逐行接进页面。
        hd_set_logger { line in
            DispatchQueue.main.async { appendLog(line ?? "") }
        }
        DispatchQueue.global(qos: .userInitiated).async {
            let conn = hd_connect()
            if (conn?["ok"] as? Bool) != true {
                appendLog("【连接】失败：\(conn?["error"] as? String ?? "无回音")")
                setMainState { self.busy = false }
                return
            }
            appendLog("【连接】成功，载体穿越开跑。")

            // 三条依次跑：容器/照片走 photos 穿越路，Library 走 LocalStorage
            // fid 路（参考探测实证的走法，
            // 真机反复验证可通）。每条路一个硬超时：垫层万一卡死，界面也能
            // 脱身报失败，绝不无限「拿令牌中」。
            appendLog("----- 载体穿越路开始 -----")
            for r in routes {
                appendLog("----- \(r.label)开始（目标 \(r.path)）-----")
                let box = RouteResultBox()
                let sem = DispatchSemaphore(value: 0)
                DispatchQueue.global(qos: .userInitiated).async {
                    box.value = hd_export_token_route(r.path, r.route)
                    sem.signal()
                }
                // Library 的 fid 路含编号扫描，预算放宽到 120 秒。
                let budget: TimeInterval = r.route == "fid" ? 120 : 30
                if sem.wait(timeout: .now() + budget) == .timedOut {
                    appendLog("【失败】\(r.label)：超过 \(Int(budget)) 秒没跑完，放弃等待（后台那趟可能还在跑，不影响本条记账）。")
                    continue
                }
                let res = box.value
                if (res?["ok"] as? Bool) == true,
                   let tok = res?["token"] as? String, !tok.isEmpty {
                    setMainState { self.tokens[r.prefix] = tok }
                    appendLog("【令牌】\(r.label)到手（\(res?["tokenClass"] as? String ?? "?")，\(res?["tokenBytes"] as? Int ?? 0) 字节）。")
                } else {
                    appendLog("【失败】\(r.label)：\(res?["error"] as? String ?? res?["detail"] as? String ?? "未知原因")")
                }
            }
            // 汇总必须在主线程令牌记账落地之后读，否则计数恒为 0。
            setMainState {
                self.busy = false
                let n = self.tokens.count
                appendLog("===== 结束：拿到 \(n) 条令牌 =====")
                if n > 0 {
                    appendLog("点「复制」→ 壁纸匣「状态 › 导入令牌」粘贴一次，\(n) 条全导入。")
                } else {
                    appendLog("一条都没拿到：看上面各路卡在哪一步；有真载体文件就先「导入载体」再跑一遍。")
                }
                // 载体书签自动共享：拿令牌过程里垫层已造好载体（Mobile Documents
                // 书签），把它原样写到「文件」App 可见的 SharedToken 目录，
                // 探测工具启动后自动读取采用，用户不再手动选文件夹。
                self.sharedCarrierWritten = Self.writeSharedCarrier()
                if self.sharedCarrierWritten {
                    appendLog("载体书签已共享到「文件 › 令牌助手 › SharedToken/SharedCarrier.bookmark」，探测工具会自动采用。")
                } else {
                    appendLog("载体书签共享没写成（不影响令牌本身，手动选文件夹仍可用）。")
                }
            }
        }
    }

    /// 把垫层造好的载体书签写到共享目录。返回是否写成功。
    /// 共享目录：Documents/SharedToken/SharedCarrier.bookmark（Info.plist 开了
    /// UIFileSharingEnabled + LSSupportsOpeningDocumentsInPlace，「文件」App 可见）。
    /// 书签字节来自 hd_export_carrier（垫层新增的纯导出口，不消费、不解析）。
    static func writeSharedCarrier() -> Bool {
        // 垫层返回 malloc 的 C 串，Swift 侧转 String 后立刻释放。
        guard let c = hd_export_carrier_b64() else { return false }
        let b64 = String(cString: c)
        free(UnsafeMutablePointer(mutating: c))
        guard let data = Data(base64Encoded: b64), !data.isEmpty else { return false }
        guard let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
        else { return false }
        let dir = docs.appendingPathComponent("SharedToken", isDirectory: true)
        let file = dir.appendingPathComponent("SharedCarrier.bookmark")
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try data.write(to: file, options: .atomic)
        } catch {
            return false
        }
        return true
    }

    /// 照参考探测的手动选目录：系统文件选择器挑个文件夹，选择器发的书签是
    /// 系统亲手写的真载体（27.3 只认这种，自造的被拒），装为最高优先载体后
    /// 自动重跑拿令牌。选哪个文件夹都行，参考探测也是这么拿真载体的。
    private func adoptPickedFolder(_ url: URL) {
        let secured = url.startAccessingSecurityScopedResource()
        defer { if secured { url.stopAccessingSecurityScopedResource() } }
        do {
            let bm = try url.bookmarkData()
            let res = hd_import_carrier(bm)
            if (res?["ok"] as? Bool) == true {
                setMainState {
                    self.carrierImported = true
                    self.carrierMissing = false
                    appendLog("【选目录】真载体装好了（来自 \(url.lastPathComponent)，blob \(res?["blobChars"] as? Int ?? 0) 字符），自动重跑拿令牌。")
                }
                fetchAll()
            } else {
                appendLog("【选目录】装失败：\(res?["error"] as? String ?? "未知原因")")
            }
        } catch {
            appendLog("【选目录】书签造不出来：\(error.localizedDescription)")
        }
    }

    /// 导入真载体：读用户选的载体文件，字节原样交给垫层校验装入（解析 0x2070、
    /// 落盘 ImportedCarrier.bookmark），成功后自动重跑拿令牌——真载体优先于
    /// 本地自造，27.3 上这是唯一能过的起点（参考探测正是吃现成真载体）。
    private func importCarrier(from url: URL) {
        let secured = url.startAccessingSecurityScopedResource()
        defer { if secured { url.stopAccessingSecurityScopedResource() } }
        guard let data = try? Data(contentsOf: url) else {
            appendLog("【导入载体】文件读不动：\(url.lastPathComponent)")
            return
        }
        let res = hd_import_carrier(data)
        if (res?["ok"] as? Bool) == true {
            setMainState {
                self.carrierImported = true
                self.carrierMissing = false
                appendLog("【导入载体】真载体装好了（blob \(res?["blobChars"] as? Int ?? 0) 字符，domain \(res?["domain"] as? String ?? "?")），自动重跑拿令牌。")
            }
            fetchAll()
        } else {
            appendLog("【导入载体】装失败：\(res?["error"] as? String ?? "未知原因")")
        }
    }

    /// 复制：拿到的令牌合并成一份（每行一条带前缀），壁纸匣按行解析、分开存。
    private func copyTokens() {
        guard !tokens.isEmpty else { return }
        var lines: [String] = []
        for r in routes where tokens[r.prefix] != nil {
            lines.append("\(r.prefix)=\(tokens[r.prefix]!)")
        }
        let merged = lines.joined(separator: "\n")
        UIPasteboard.general.string = merged
        appendLog("已复制 \(tokens.count) 条令牌到剪贴板（\(merged.utf8.count) 字符，每行一条带前缀）。")
    }

    /// 分享日志：把落盘日志（垫层全程记录，跨运行累计，每行带时间戳）导出成 txt，
    /// 落盘文件读不到时退回页面日志。走系统分享面板，可存文件/发消息。
    private func shareLogAsTxt() {
        // 优先取落盘日志全文（helper-log.txt，垫层逐行同步写入、每行带时间戳），
        // 比页面上的 400 行窗口完整；读不到再退回页面日志。
        let path = (NSTemporaryDirectory() as NSString).appendingPathComponent("helper-log.txt")
        let body = (try? String(contentsOfFile: path, encoding: .utf8))
            .flatMap { $0.isEmpty ? nil : $0 } ?? logs.joined(separator: "\n")
        guard !body.isEmpty else { return }
        // 开头写明导出时间，txt 里能对上日子。
        let fmt = DateFormatter()
        fmt.dateFormat = "yyyy-MM-dd HH:mm:ss"
        let header = "令牌助手日志（导出时间：\(fmt.string(from: Date()))）\n\n"
        let file = FileManager.default.temporaryDirectory
            .appendingPathComponent("令牌助手日志.txt")
        do {
            try Data((header + body).utf8).write(to: file, options: .atomic)
        } catch {
            appendLog("日志导出失败：\(error.localizedDescription)")
            return
        }
        shareFileURL = file
        showShareSheet = true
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

/// 单条路的结果盒子：后台线程写入，超时等待方读取。
private final class RouteResultBox {
    var value: [AnyHashable: Any]?
}

/// 系统分享面板的 SwiftUI 包装：分享 txt 文件用。
/// iPad 上默认走 popover，给个空 sourceView 防止缺锚点崩溃。
private struct ActivityView: UIViewControllerRepresentable {
    let items: [Any]
    func makeUIViewController(context: Context) -> UIActivityViewController {
        let vc = UIActivityViewController(activityItems: items, applicationActivities: nil)
        vc.popoverPresentationController?.sourceView = UIView()
        return vc
    }
    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}

/// 按钮样式：玻璃胶囊（iOS 26+），低版本回退半透明白胶囊。
struct HelperButtonStyle: ButtonStyle {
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
