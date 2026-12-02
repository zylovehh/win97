# win97 · 壁纸匣

壁纸匣是一款开源的交互壁纸安装器，把 .tendies 动态交互壁纸装进 iPhone / iPad 的锁屏。

## 能做什么

- **逛目录**：内置壁纸目录，在线浏览、下载壁纸包。
- **导入**：从文件导入 .tendies 包，自动检查、去重。
- **安装**：装进锁屏，支持深景（人物压时钟）和陀螺仪视差。
- **导出**：把已装的壁纸导出来，再分享给别人。
- **管理**：批量导入、改名、换封面、换预览视频；管理员可以上传到目录。

没有广告，没有会员，不用注册账号。

## 怎么装上去的

App 在手机上开一个回环 VPN（流量不出手机），按 App 里的指引配对后，经系统服务把壁纸描述符写进 PosterBoard，再刷新，壁纸就出现在锁屏图库里。

- 直写：iOS 26.2–27.2 beta 2
- 备份还原：iOS 27
- 内核直刷（V2.9.5 新增）：iOS 17.0–17.7.x、18.0–18.7.1。跑 DarkSword 内核链拿整机读写后直接写壁纸库，不配对、不要 VPN、不要 App Group；写盘前自动备份壁纸库（沙盒 kernel-backups/，留最近 3 份）。

## 致谢

内核直刷通道的漏洞实现取自 [3105](https://github.com/YangJiii/3105)（GPL-3.0，YangJiii）的 kexploit 目录，上游是 DarkSword 内核漏洞（原始泄露 htimesnine/DarkSword-RCE，Objective-C 重实现 gumdr0pz/darksword-kexploit），偏移解析思路来自 opa334 的 XPF。本仓按 GPL-3.0 相应条款开源。

## 下载安装

最新版：壁纸匣 V2.9.5（2026-12-02）

下载页：https://zylovehh.github.io/win97/

IPA 未签名，下载后用 AltStore、SideStore、全能签或爱思助手等工具自行签名安装，需 iOS 17+。

## 同系列

- **壁纸查看器**：看壁纸、播动画、录预览视频。https://github.com/zylovehh/tendies-viewer
- **壁纸坊**：交互壁纸编辑器，做深景、调视差、导包。https://github.com/zylovehh/tendies-editor-ipad

三个 App 都在下载页上。
