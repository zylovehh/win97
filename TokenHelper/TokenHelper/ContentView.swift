// ContentView.swift
// 令牌助手界面：打开自动拿 + 手动重跑按钮 + 复制按钮 + 详细日志。
// 领权流程照 HotBox 的 grantAllRoots 路数（V1.2 整根直领优先）：
// 打开 App 自动开跑，先直领 /private/var/mobile 整个根——根路径自己的书签
// 直接递给守护进程（垫层 direct 路），拿到就是一条通吃整棵 mobile 子树的
// 令牌，壁纸匣导入这一条就够（容器/照片/索引/Library 全覆盖），不再跑备胎路。
// 整根直领失败才退备胎路（容器/照片两条，都走 photos 穿越路；fid 路
// 真机一直领不到，整条去掉）。每条独立记账，互不连累。
// Siri 权限开着照常通：连接层在 siri=present 时走 CONTROL getVoiceShortcuts
// 的既有路径（真机实证 CONTROL count=0 error=none），不设任何前置条件。
// 复制格式（每行一条，壁纸匣「导入令牌」按行解析）：
//   container=<整根令牌或容器路令牌>
//   media=<照片路令牌>
// （fid=/library= 两行不再产出：fid 路真机一直领不到，已去掉；
//   壁纸匣侧的解析保留，旧粘贴不受影响。）
// 日志分环节记录（连接 → 直领 → 备胎 → 令牌导出），
// 每一步通不通、卡在哪一步、错误码是什么都上屏。
// 日志区默认折叠（点「运行日志」展开/收起），「分享」按钮把落盘日志
// 导出成 令牌助手日志.txt 走系统分享面板。
//
// 载体书签自动落盘（V1.1）：拿令牌的同时，把本进程造好的 FileProvider
// 载体书签原样写到「文件」App 可见的共享位置（Documents/SharedToken，
// via LSSupportsOpeningDocumentsInPlace + UIFileSharingEnabled）。
// 探测工具（HotBox 一类）启动后自动从该位置读载体书签采用，
// 不再弹「手动选取文件夹」。文件名固定 SharedCarrier.bookmark，
// 内容即 hd_export_token 用的同一份载体书签字节。

import SwiftUI
import UIKit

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

    /// 备胎目标：界面名 / 目标路径 / 备胎路标识 / 剪贴板前缀。
    /// fid 路真机一直领不到（反复重试仍被拒），整条去掉：备胎只留
    /// 容器/照片两条，都走 photos 穿越路（真机实证可通）。
    private let routes: [(label: String, path: String, route: String, prefix: String)] = [
        ("容器路", "/private/var/mobile/Containers/Data/Application", "photos", "container"),
        ("照片路", "/private/var/mobile/Media", "photos", "media"),
    ]

    // 界面文案：V1.1 实证直接写在视图里的字面量会被编译丢掉（二进制里
    // 找不到，真机上按钮空白、日志区缺失），改成常量引用再编译。
    private let titleIdle = "拿令牌"
    private let titleBusy = "拿令牌中…"
    private let titleCopy = "复制"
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
            .sheet(isPresented: $showShareSheet) {
                if let url = shareFileURL {
                    ActivityView(items: [url])
                }
            }
        }
    }

    /// 首次出现：读回上次运行日志，然后照 HotBox 的路数自动开跑一次
    /// （打开 App 就自动执行，不用点按钮；busy 防重复触发）。
    private func onFirstAppear() {
        loadPreviousRun()
        guard !autoStarted else { return }
        autoStarted = true
        fetchAll()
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

    /// 一键拿令牌：先照 HotBox grantAllRoots 直领 /private/var/mobile 整个根，
    /// 一条令牌通吃整棵 mobile 子树（壁纸匣导入这一条就够）；整根直领失败
    /// 才退备胎路——容器/照片两条，每条先直领、失败再退 photos 穿越路，
    /// 逐条独立记账。
    private func fetchAll() {
        guard !busy else { return }
        busy = true
        tokens = [:]
        appendLog("===== 一键拿令牌开始（整根直领优先，失败退备胎路）=====")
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
            appendLog("【连接】成功，先直领 /private/var/mobile 整个根。")

            // 第一步·整根直领（照 HotBox grantAllRoots）：/private/var/mobile
            // 自己的书签直接递给守护进程。拿到就是一条通吃整棵 mobile 子树的
            // 令牌，壁纸匣吃进去容器/照片/索引/Library 全覆盖，不再跑备胎路。
            // Siri 权限开着照常通：连接层在 siri=present 时走 CONTROL
            // getVoiceShortcuts 的既有路径，直领不设任何前置条件。
            // 直领是快路，给 30 秒硬超时。
            let rootBox = RouteResultBox()
            let rootSem = DispatchSemaphore(value: 0)
            DispatchQueue.global(qos: .userInitiated).async {
                rootBox.value = hd_export_token_route("/private/var/mobile", "direct")
                rootSem.signal()
            }
            if rootSem.wait(timeout: .now() + 30) == .timedOut {
                appendLog("【整根直领】超过 30 秒没跑完，退备胎路。")
            } else if (rootBox.value?["ok"] as? Bool) == true,
                      let tok = rootBox.value?["token"] as? String, !tok.isEmpty {
                setMainState {
                    self.tokens["container"] = tok
                    self.busy = false
                    self.appendLog("【整根直领成功】/private/var/mobile 一条到手（\(rootBox.value?["tokenClass"] as? String ?? "?")，\(rootBox.value?["tokenBytes"] as? Int ?? 0) 字节），整棵 mobile 子树通吃，不跑备胎路。")
                    self.appendLog("点「复制」→ 壁纸匣「状态 › 导入令牌」粘贴保存，装包优先吃这一条。")
                    // 载体书签自动共享：拿令牌过程里垫层已造好载体（Mobile Documents
                    // 书签），把它原样写到「文件」App 可见的 SharedToken 目录，
                    // 探测工具启动后自动读取采用，用户不再手动选文件夹。
                    self.sharedCarrierWritten = Self.writeSharedCarrier()
                    self.appendLog(self.sharedCarrierWritten
                        ? "载体书签已共享到「文件 › 令牌助手 › SharedToken/SharedCarrier.bookmark」，探测工具会自动采用。"
                        : "载体书签共享没写成（不影响令牌本身，手动选文件夹仍可用）。")
                }
                return
            } else {
                appendLog("【整根直领失败】\(rootBox.value?["error"] as? String ?? rootBox.value?["detail"] as? String ?? "未知原因")，退备胎路。")
            }

            // 第二步·备胎路：整根直领没拿到才跑。连接复用上面那次，
            // 容器/照片两条，每条先直领、失败再退 photos 穿越路（真机实证可通）。
            // 每条路一个硬超时：垫层万一卡死，界面也能脱身报失败，
            // 绝不无限「拿令牌中」。
            appendLog("----- 备胎路开始 -----")
            for r in routes {
                appendLog("----- \(r.label)开始（目标 \(r.path)）-----")
                // 第一步·直领（照 HotBox grantAllRoots）：目标根路径自己的书签
                // 直接递给守护进程。拿到令牌该条就结束，不跑 photos 穿越。
                let directBox = RouteResultBox()
                let directSem = DispatchSemaphore(value: 0)
                DispatchQueue.global(qos: .userInitiated).async {
                    directBox.value = hd_export_token_route(r.path, "direct")
                    directSem.signal()
                }
                if directSem.wait(timeout: .now() + 30) == .timedOut {
                    appendLog("【直领失败】\(r.label)：超过 30 秒没跑完，退备胎路。")
                } else if (directBox.value?["ok"] as? Bool) == true,
                          let tok = directBox.value?["token"] as? String, !tok.isEmpty {
                    setMainState { self.tokens[r.prefix] = tok }
                    appendLog("【直领成功】\(r.label)到手（\(directBox.value?["tokenClass"] as? String ?? "?")，\(directBox.value?["tokenBytes"] as? Int ?? 0) 字节），本条结束，不再跑备胎路。")
                    continue
                } else {
                    appendLog("【直领失败】\(r.label)：\(directBox.value?["error"] as? String ?? directBox.value?["detail"] as? String ?? "未知原因")，退备胎路。")
                }

                // 第二步·备胎路：直领没拿到才跑，走 photos 穿越路（真机实证
                // 可通）。给 30 秒硬超时：垫层万一卡死，界面也能脱身报失败，
                // 绝不无限「拿令牌中」。
                let box = RouteResultBox()
                let sem = DispatchSemaphore(value: 0)
                DispatchQueue.global(qos: .userInitiated).async {
                    box.value = hd_export_token_route(r.path, r.route)
                    sem.signal()
                }
                let budget: TimeInterval = 30
                if sem.wait(timeout: .now() + budget) == .timedOut {
                    appendLog("【失败】\(r.label)备胎路：超过 \(Int(budget)) 秒没跑完，放弃等待（后台那趟可能还在跑，不影响本条记账）。")
                    continue
                }
                let res = box.value
                if (res?["ok"] as? Bool) == true,
                   let tok = res?["token"] as? String, !tok.isEmpty {
                    setMainState { self.tokens[r.prefix] = tok }
                    appendLog("【令牌】\(r.label)备胎路到手（\(res?["tokenClass"] as? String ?? "?")，\(res?["tokenBytes"] as? Int ?? 0) 字节）。")
                } else {
                    appendLog("【失败】\(r.label)备胎路：\(res?["error"] as? String ?? res?["detail"] as? String ?? "未知原因")")
                }
            }
            // 汇总必须在主线程令牌记账落地之后读，否则计数恒为 0。
            setMainState {
                self.busy = false
                let n = self.tokens.count
                appendLog("===== 结束：备胎路拿到 \(n) 条 =====")
                if n > 0 {
                    appendLog("点「复制」→ 壁纸匣「状态 › 导入令牌」粘贴一次，两条全导入。")
                } else {
                    appendLog("一条都没拿到：看上面各路卡在哪一步，或按提示关掉签名里的 Siri 权限重签再试。")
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
