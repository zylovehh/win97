// ContentView.swift
// 令牌助手界面：只有「拿令牌」和「复制」两个按钮 + 详细日志。
// 拿令牌：连 VoiceShortcuts 服务，解析容器目录书签拿令牌（不消费，原样导出）。
// 复制：把令牌原样放剪贴板，去壁纸匣「状态 › 导入令牌」粘贴保存。

import SwiftUI
import UIKit

struct ContentView: View {
    /// 页面日志（最近 200 行）。
    @State private var logs: [String] = []
    /// 拿到的令牌（原始串，未消费）。
    @State private var token: String?
    @State private var busy = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 16) {
                HStack(spacing: 12) {
                    Button {
                        fetchToken()
                    } label: {
                        Text(busy ? "拿令牌中…" : "拿令牌")
                            .frame(maxWidth: .infinity)
                    }
                    .disabled(busy)
                    Button {
                        copyToken()
                    } label: {
                        Text("复制").frame(maxWidth: .infinity)
                    }
                    .disabled(token == nil)
                }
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

    /// 拿令牌：后台跑通道（连接 → 解析书签 → 导出令牌），日志逐行上屏。
    private func fetchToken() {
        guard !busy else { return }
        busy = true
        appendLog("===== 拿令牌开始 =====")
        // 通道日志（dlopen、连接、书签、令牌）逐行接进页面。
        hd_set_logger { line in
            DispatchQueue.main.async { appendLog(line ?? "") }
        }
        DispatchQueue.global(qos: .userInitiated).async {
            let path = "/private/var/mobile/Containers/Data/Application"
            let conn = hd_connect()
            if (conn?["ok"] as? Bool) != true {
                setMainState { self.token = nil }
                appendLog("连接失败：\(conn?["error"] as? String ?? "无回音")")
                setMainState { self.busy = false }
                return
            }
            appendLog("连接成功，开始解析书签拿令牌…")
            let r = hd_export_token(path)
            if (r?["ok"] as? Bool) == true, let tok = r?["token"] as? String, !tok.isEmpty {
                setMainState {
                    self.token = tok
                    self.busy = false
                }
                appendLog("令牌到手（\(r?["route"] as? String ?? "?") 路，\(r?["tokenClass"] as? String ?? "?")，\(r?["tokenBytes"] as? Int ?? 0) 字节）。")
                appendLog("点「复制」去壁纸匣「状态 › 导入令牌」粘贴保存。")
            } else {
                setMainState { self.busy = false }
                appendLog("拿令牌失败：\(r?["error"] as? String ?? "未知原因")")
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
            if logs.count > 200 { logs.removeFirst(logs.count - 200) }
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
