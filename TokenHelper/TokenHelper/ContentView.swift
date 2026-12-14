// ContentView.swift
// 令牌助手界面：一个按钮三条路一起拿 + 复制按钮 + 详细日志。
// 点一次依次跑容器路、照片路、索引路，各自独立成败：
// 哪条拿不到就少一条，绝不因某条失败整份失败。
// 复制格式（每行一条，壁纸匣「导入令牌」按行解析）：
//   container=<容器路令牌>
//   media=<照片路令牌>
//   fid=<索引路令牌>
// 日志分环节记录（连接 → 书签/载体 → 解析 → 令牌导出），
// 每一步通不通、卡在哪一步、错误码是什么都上屏。

import SwiftUI
import UIKit

struct ContentView: View {
    /// 页面日志（最近 400 行）。
    @State private var logs: [String] = []
    /// 拿到的令牌（路线标识 → 原始串，未消费）。
    @State private var tokens: [String: String] = [:]
    /// 是否正在跑。
    @State private var busy = false

    /// 三条路：界面名 / 目标路径 / 路线标识 / 剪贴板前缀。
    private let routes: [(label: String, path: String, route: String, prefix: String)] = [
        ("容器路", "/private/var/mobile/Containers/Data/Application", "photos", "container"),
        ("照片路", "/private/var/mobile/Media", "photos", "media"),
        ("索引路", "/private/var/mobile/Containers/Data/Application", "fid", "fid"),
    ]

    var body: some View {
        NavigationStack {
            VStack(spacing: 16) {
                Button {
                    fetchAll()
                } label: {
                    Text(busy ? "拿令牌中…" : "拿令牌")
                        .frame(maxWidth: .infinity)
                }
                .disabled(busy)
                .buttonStyle(HelperButtonStyle())

                Button {
                    copyTokens()
                } label: {
                    Text("复制").frame(maxWidth: .infinity)
                }
                .disabled(tokens.isEmpty)
                .buttonStyle(HelperButtonStyle())

                if !tokens.isEmpty {
                    Text("拿到 \(tokens.count)/3 条令牌，点「复制」去壁纸匣粘贴一次全导入。")
                        .font(.caption)
                        .foregroundStyle(.green)
                        .fixedSize(horizontal: false, vertical: true)
                }

                ScrollView {
                    Text(logs.joined(separator: "\n"))
                        .font(.system(.caption2, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding()
            .navigationTitle("令牌助手")
            .onAppear(perform: loadPreviousRun)
        }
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

    /// 一键三条路：连接一次，三条路依次各拿一遍，逐条独立记账。
    private func fetchAll() {
        guard !busy else { return }
        busy = true
        tokens = [:]
        appendLog("===== 一键拿令牌开始（三条路依次跑）=====")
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
            appendLog("【连接】成功，三条路依次开跑。")

            for r in routes {
                appendLog("----- \(r.label)开始（目标 \(r.path)）-----")
                // 每条路一个硬超时：垫层万一卡死，界面也能脱身报失败，
                // 绝不无限「拿令牌中」。索引路含扫描，预算放宽到 120 秒。
                let box = RouteResultBox()
                let sem = DispatchSemaphore(value: 0)
                DispatchQueue.global(qos: .userInitiated).async {
                    box.value = hd_export_token_route(r.path, r.route)
                    sem.signal()
                }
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
                appendLog("===== 结束：三条中拿到 \(n) 条 =====")
                if n > 0 {
                    appendLog("点「复制」→ 壁纸匣「状态 › 导入令牌」粘贴一次，三条全导入。")
                } else {
                    appendLog("一条都没拿到：看上面各路卡在哪一步，或按提示关掉签名里的 Siri 权限重签再试。")
                }
            }
        }
    }

    /// 复制：三条令牌合并成一份（每行一条带前缀），壁纸匣按行解析、分开存。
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
