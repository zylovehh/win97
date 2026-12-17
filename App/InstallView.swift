// InstallView.swift
// 海报应用拉起与桌面刷新两个小工具（详情页、管理页在用）。
// 原来的独立安装页已并进导入详情页，这里不再保留死页面。

import SwiftUI
import UIKit
import WebKit

enum PosterBoardLauncher {
    /// 唤出成功返回 true；接口不存在、类拿不到或调用报错一律 false，
    /// 由调用方退暗号或照实告知。
    static func launch() -> Bool {
        // LSApplicationWorkspace 是私有类，运行时 NSClassFromString 找。
        guard let cls = NSClassFromString("LSApplicationWorkspace") as? NSObject.Type,
              let workspace = cls.perform(NSSelectorFromString("defaultWorkspace"))?
                  .takeUnretainedValue() as? NSObject
        else { return false }
        let selector = NSSelectorFromString("openApplicationWithBundleID:")
        // 返回值是 BOOL，不是对象——perform 拿不准，走函数指针原样读。
        guard workspace.responds(to: selector),
              let method = class_getInstanceMethod(type(of: workspace), selector)
        else { return false }
        typealias OpenMethod = @convention(c) (AnyObject, Selector, String) -> Bool
        let open = unsafeBitCast(method_getImplementation(method), to: OpenMethod.self)
        let ok = open(workspace, selector, "com.apple.PosterBoard")
        InstallLog.shared.append("restore: openApplicationWithBundleID: 调用返回 \(ok)。")
        return ok
    }
}
// 只重启桌面，不重启手机。
// 办法按 AirCard 的 NeoSpring 路子（@neonmodder123 与 @skadz108）：
// 用一个全屏网页视图加载特定网页内容，靠网页渲染压力让桌面（SpringBoard）
// 重启，只动桌面，不碰整机重启、不调任何重启手机的接口。
enum DesktopRestart {
    static let neospringHTML = """
<!DOCTYPE html>
<html>
    <body>
        <!-- big credit to @neonmodder123 & @skadz108 (neospring) -->
        <iframe id="frame" srcdoc="" sandbox="allow-forms allow-modals allow-orientation-lock allow-pointer-lock allow-popups allow-presentation allow-scripts"></iframe>
        <script>
            const frame = document.getElementById('frame');
            const funfun = `
                <html>
                <body>
                    <script>
                        const container = document.createElement('div');
                        container.style.cssText = 'perspective: 1px; perspective-origin: 9999999% 9999999%;';
                        document.body.appendChild(container);
                        for (let i = 0; i < 500; i++) {
                            let d = document.createElement('div');
                            d.style.cssText = 'position: absolute; width: 100vw; height: 100vh; backdrop-filter: blur(100px); -webkit-backdrop-filter: blur(100px); transform: translate3d(100000px, 100000px, ' + i + 'px) rotateY(90deg);';
                            container.appendChild(d);
                        }
                        setInterval(() => {
                            navigator.share({ title: 'R', text: 'R'.repeat(100000) }).catch(() => {});
                            let x = new Uint8Array(1024 * 1024 * 10);
                            crypto.getRandomValues(x);
                        }, 0);
                    <\\/script>
                </body>
                </html>
            `;
            frame.srcdoc = funfun;
        </script>
    </body>
</html>
"""

    /// 装完自动调：把全屏网页视图贴到主窗口上，桌面随后重启。
    /// 描述符直写做法（没配对时也走这一招）：20 秒内桌面还没重启成
    ///（App 还活着）就把网页撤掉，不让它一直在后台压内存；真重启成了
    /// App 会跟着被杀，撤不撤无所谓。
    static func trigger() {
        DispatchQueue.main.async {
            guard let windowScene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first,
                  let window = windowScene.windows.first(where: { $0.isKeyWindow }) ?? windowScene.windows.first else {
                return
            }
            let config = WKWebViewConfiguration()
            config.defaultWebpagePreferences.allowsContentJavaScript = true
            let webView = WKWebView(frame: window.bounds, configuration: config)
            webView.isOpaque = true
            webView.backgroundColor = .black
            window.addSubview(webView)
            webView.loadHTMLString(neospringHTML, baseURL: nil)
            DispatchQueue.main.asyncAfter(deadline: .now() + 20) {
                webView.removeFromSuperview()
            }
        }
    }
}

