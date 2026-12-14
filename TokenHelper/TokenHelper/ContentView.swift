// ContentView.swift
// 令牌助手界面：三条拿令牌的路各一个按钮 + 复制按钮 + 详细日志。
// 每条路独立触发，日志分环节记录（连接 → 书签/载体 → 解析 → 令牌导出），
// 每一步通不通、卡在哪一步、错误码是什么都上屏。
// 拿到的令牌原样导出（不消费、不包装），复制格式与壁纸匣「导入令牌」直接互通。

import SwiftUI
import UIKit

struct ContentView: View {
    /// 页面日志（最近 300 行）。
    @State private var logs: [String] = []
    /// 拿到的令牌（原始串，未消费）。
    @State private var token: String?
    /// 正在跑的路（nil = 空闲）。
    @State private var busyRoute: String?

    /// 三条路：界面名 / 目标路径 / 路线标识。
    private let routes: [(label: String, path: String, route: String)] = [
        ("容器路", "/private/var/mobile/Containers/Data/Application", "direct"),
        ("照片路", "/private/var/mobile/Media", "photos"),
        ("索引路", "/private/var/mobile/Containers/Data/Application", "fid"),
    ]

    var body: some View {
        NavigationStack {
            VStack(spacing: 16) {
                // 三条路各一个按钮，互不影响。
                HStack(spacing: 10) {
                    ForEach(routes, id: \.route) { r in
                        Button {
                            fetchToken(label: r.label, path: r.path, route: r.route)
                        } label: {
                            Text(busyRoute == r.route ? "\(r.label)中…" : r.label)
                                .frame(maxWidth: .infinity)
                        }
                        .disabled(busyRoute != nil)
                        .buttonStyle(HelperButtonStyle())
                    }
                }
                Button {
                    copyToken()
                } label: {
                    Text("复制").frame(maxWidth: .infinity)
                }
                .disabled(token == nil)
                .buttonStyle(HelperButtonStyle())

                if let token {
                    Text("令牌已到手（\(token.utf8.count) 字符），点「复制」去壁纸匣粘贴。")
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
        }
    }

    /// 按路拿令牌：后台跑指定的一条路，日志逐行上屏。
    private func fetchToken(label: String, path: String, route: String) {
        guard busyRoute == nil else { return }
        busyRoute = route
        appendLog("===== \(label)开始（目标 \(path)）=====")
        // 垫层日志（连接、书签/载体、解析、令牌）逐行接进页面。
        hd_set_logger { line in
            DispatchQueue.main.async { appendLog(line ?? "") }
        }
        DispatchQueue.global(qos: .userInitiated).async {
            let conn = hd_connect()
            if (conn?["ok"] as? Bool) != true {
                setMainState { self.token = nil; self.busyRoute = nil }
                appendLog("【连接】失败：\(conn?["error"] as? String ?? "无回音")")
                return
            }
            appendLog("【连接】成功，开始解析书签拿令牌…")
            let r = hd_export_token_route(path, route)
            if (r?["ok"] as? Bool) == true, let tok = r?["token"] as? String, !tok.isEmpty {
                setMainState {
                    self.token = tok
                    self.busyRoute = nil
                }
                appendLog("【令牌】到手（\(r?["route"] as? String ?? route) 路，\(r?["tokenClass"] as? String ?? "?")，\(r?["tokenBytes"] as? Int ?? 0) 字节）。")
                appendLog("点「复制」去壁纸匣「状态 › 导入令牌」粘贴保存。")
            } else {
                setMainState { self.busyRoute = nil }
                appendLog("【结果】\(label)失败：\(r?["error"] as? String ?? "未知原因")")
            }
        }
    }

    /// 复制：令牌原样进剪贴板（跟通道格式一致，壁纸匣直接吃）。
    private func copyToken() {
        guard let token else { return }
        UIPasteboard.general.string = token
        appendLog("令牌已复制到剪贴板（\(token.utf8.count) 字符）。")
    }

    private func appendLog(_ line: String) {
        DispatchQueue.main.async {
            logs.append(line)
            if logs.count > 300 { logs.removeFirst(logs.count - 300) }
        }
    }

    private func setMainState(_ update: @escaping () -> Void) {
        DispatchQueue.main.async(execute: update)
    }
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
