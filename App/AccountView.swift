// AccountView.swift
// 管理员登入页：账号密码提前写在 App 里，只有这一个账号能登入，没有注册入口。
// 别人不用登入、直接进目录；登入入口只在目录页右上角人头按钮里。
// 密码不写原文，只写加密后的结果；别人拿不到密码就登不上。
// GitHub token 只存本机钥匙串（改目录仓库时用）。
// 注意：App 里的管理员密码只管本机按钮显不显；真正把改动推到目录仓库，
// 靠的是 GitHub token（只有用户有），别人就算登上了这台手机的界面也推不动。

import SwiftUI
import UIKit
import CryptoKit
import Security
import UniformTypeIdentifiers

/// 登入记住：账号密码存系统钥匙串（不存明文文件），用户和管理分开两条、互不覆盖。
/// 退出登入不清钥匙串，下次打开自动填；验证码/临时密码不存。
enum LoginKeychain {
    static let userService = "win97-user-login"
    static let adminService = "win97-admin-login"
    /// 服务器登录/注册时发的账号钥匙（token）：单独一条，不跟记住的密码混。
    static let catalogKeyService = "win97-catalog-key"
    /// 服务器按账号发的包解密钥匙（BIZHIXIA2）：单独一条，退出登入清掉。
    static let packageKeyService = "win97-package-key"

    static func delete(service: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
        ]
        SecItemDelete(query as CFDictionary)
    }

    static func save(service: String, account: String, password: String) {
        let name = account.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty, !password.isEmpty else { return }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
        ]
        SecItemDelete(query as CFDictionary)
        var attrs = query
        attrs[kSecAttrAccount as String] = name
        attrs[kSecValueData as String] = Data(password.utf8)
        attrs[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        SecItemAdd(attrs as CFDictionary, nil)
    }

    static func load(service: String) -> (account: String, password: String)? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecReturnData as String: true,
            kSecReturnAttributes as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let item = result as? [String: Any],
              let data = item[kSecValueData as String] as? Data,
              let password = String(data: data, encoding: .utf8), !password.isEmpty
        else { return nil }
        let account = item[kSecAttrAccount as String] as? String ?? ""
        return (account, password)
    }
}

/// 目录鉴权（build67）：注册/登录用户和管理登入都能拉目录、下载包，
/// 不分会员等级。旧线关、只留香港线：catalog 和 .tendies 只走
/// hk.zytendies.cc.cd，带服务器签发的令牌（Authorization: Bearer，
/// 同时 X-Win97-Key 带同一把）；令牌只发香港域名，不发第三方镜像。
/// 新包 BIZHIXIA2 加密、包名仍 .tendies：解密钥匙不在 App 里，
/// 服务器按注册账号发（登录响应 packageKey 字段，或带令牌 POST
/// 拿钥匙接口），存钥匙串；解密全在本机，下载时不整包试解。
/// 没登入：目录空、拉不到包、也解不开新包。
/// 过渡别锁死：服务器宽限期旧版无钥匙放行；本机已下载旧包照常解；
/// 香港线连不上时有缓存目录先看缓存，不清目录。
enum CatalogAuth {
    static var isUserLoggedIn: Bool {
        !(UserDefaults.standard.string(forKey: "win97-user-nick") ?? "").isEmpty
    }
    static var isAdminLoggedIn: Bool {
        // 临时/验证码会话不算管理登入，别把管理号算进可拿钥匙集合。
        if AccountStore.hasOwnerSession { return true }
        if AccountStore.sessionIsTemp { return false }
        // App 刚打开、AccountStore 还没恢复会话时，认存盘的主人登入。
        return UserDefaults.standard.string(forKey: "zylove-current-user")
            == AccountStore.ownerUsername
    }
    static var isLoggedIn: Bool { isUserLoggedIn || isAdminLoggedIn }

    /// 请求 UA：Win97/<build>，服务器靠它分新旧版做过渡宽限和统计。
    static var userAgent: String {
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "67"
        return "Win97/\(build)"
    }

    // MARK: 令牌（拉目录/下包用，服务器签发）

    /// 登录/注册返回里服务器签发的令牌：token 为准，几种别名也认。
    static func serverKey(from obj: [String: Any]?) -> String? {
        for field in ["token", "authToken", "accessToken", "sessionToken"] {
            if let value = obj?[field] as? String, !value.isEmpty { return value }
        }
        return nil
    }

    /// 存令牌；这次没发就清掉旧的，免得串到上一个账号。
    static func saveServerKey(_ key: String?, account: String) {
        if let key, !key.isEmpty {
            LoginKeychain.save(service: LoginKeychain.catalogKeyService,
                               account: account, password: key)
        } else {
            LoginKeychain.delete(service: LoginKeychain.catalogKeyService)
        }
    }

    /// 退出一边只清那边的令牌/包钥匙：存的钥匙是哪个账号的就认哪个，
    /// 另一边还登着且钥匙是那边的，不全清（清了那边下载又没钥匙）。
    static func clearServerKey(account: String) {
        let name = account.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return }
        if let saved = LoginKeychain.load(service: LoginKeychain.catalogKeyService),
           saved.account.lowercased() == name.lowercased() {
            LoginKeychain.delete(service: LoginKeychain.catalogKeyService)
        }
        if let saved = LoginKeychain.load(service: LoginKeychain.packageKeyService),
           saved.account.lowercased() == name.lowercased() {
            LoginKeychain.delete(service: LoginKeychain.packageKeyService)
        }
    }

    /// 存盘登入状态但钥匙串里没记住任何一边账号密码时（老版本登的、
    /// 管理密码没存过等），本机没有任何办法向服务器换令牌/包钥匙，
    /// 自动恢复无从下手，只能退出重登一次。记住过密码的走自动恢复，
    /// 不会走到这句。
    static var needsReloginForKey: Bool {
        guard isLoggedIn else { return false }
        if isAdminLoggedIn,
           let admin = LoginKeychain.load(service: LoginKeychain.adminService),
           !admin.account.isEmpty, !admin.password.isEmpty { return false }
        if isUserLoggedIn,
           let user = LoginKeychain.load(service: LoginKeychain.userService),
           !user.account.isEmpty, !user.password.isEmpty { return false }
        return true
    }

    /// 下载/拿钥匙失败时界面说的话：上面那种情况明说退出重登，
    /// 别静默报包钥匙没拿到让人猜。
    static var packageKeyFailureMessage: String {
        needsReloginForKey
            ? "请退出当前登入，重新登一次拿钥匙"
            : "包钥匙没拿到，请重新登录后再下载。"
    }

    /// 现在能用的令牌：用户登入认用户那把，管理登入认管理那把
    /// （管理登入时向服务器换的，见 refreshTokenIfNeeded）。
    /// 登入着的账号集合：用户和管理可能同时登着，令牌/包钥匙
    /// 存的是哪个账号就认哪个，不因优先顺序对不上被误判没钥匙。
    static func loggedInAccounts() -> [String] {
        var accounts: [String] = []
        if isUserLoggedIn {
            if let saved = LoginKeychain.load(service: LoginKeychain.userService),
               !saved.account.isEmpty { accounts.append(saved.account) }
            let stored = UserDefaults.standard.string(forKey: "win97-user-account") ?? ""
            if !stored.isEmpty { accounts.append(stored) }
        }
        if isAdminLoggedIn { accounts.append(AccountStore.ownerUsername) }
        return accounts
    }

    static func currentToken() -> String? {
        guard let saved = LoginKeychain.load(service: LoginKeychain.catalogKeyService),
              !saved.password.isEmpty else { return nil }
        guard loggedInAccounts().contains(where: {
            $0.lowercased() == saved.account.lowercased()
        }) else { return nil }
        return saved.password
    }

    /// 当前登入账号：用户优先，其次管理员，临时登入没有服务器账号。
    static func currentAccount() -> String {
        if isUserLoggedIn {
            if let saved = LoginKeychain.load(service: LoginKeychain.userService),
               !saved.account.isEmpty { return saved.account }
            return UserDefaults.standard.string(forKey: "win97-user-account") ?? ""
        }
        if isAdminLoggedIn {
            return AccountStore.ownerUsername
        }
        return ""
    }

    /// 令牌过期时间（payload 里的 exp，秒）；解不出当已过期要换新。
    private static func tokenExpiry(_ token: String) -> Date? {
        let parts = token.split(separator: ".")
        guard parts.count >= 2 else { return nil }
        var b64 = String(parts[1])
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        while b64.count % 4 != 0 { b64 += "=" }
        guard let data = Data(base64Encoded: b64),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let exp = obj["exp"] as? Double else { return nil }
        return Date(timeIntervalSince1970: exp)
    }

    /// 令牌没了/快过期（3 天内）就用记住的账号密码向服务器换新，
    /// 顺带拿包钥匙。换不到不报错：香港线宽限/缓存目录兜底，
    /// 过渡期不把群友锁死。管理登入同样试（服务器有同名账号才换得到）。
    /// 正在跑的刷新任务：多处同时触发只跑一条链，后来的等同一趟，
    /// 不再各自全量登录互相清/写钥匙串。
    private static var refreshTask: Task<Void, Never>?

    /// includePackageKey=false 只保证令牌（拉目录用，目录不需要包钥匙，
    /// 不让拿钥匙链堵在目录前面）；下载/恢复钥匙走默认带包钥匙。
    static func refreshTokenIfNeeded(includePackageKey: Bool = true) async {
        guard isLoggedIn else { return }
        // 令牌还有效且这次不需要包钥匙：直接放行，不进刷新链。
        if !includePackageKey, let token = currentToken(),
           let expiry = tokenExpiry(token),
           expiry.timeIntervalSinceNow > 3 * 86_400 {
            return
        }
        if let refreshTask {
            await refreshTask.value
            // 等的是不带包钥匙那趟、这次又真缺钥匙，再补拿一次。
            if includePackageKey, currentPackageKey() == nil {
                await refreshPackageKeyIfNeeded(force: true)
            }
            return
        }
        let task = Task { await refreshTokenImpl(includePackageKey: includePackageKey) }
        refreshTask = task
        await task.value
        refreshTask = nil
    }

    private static func refreshTokenImpl(includePackageKey: Bool) async {
        guard isLoggedIn else { return }
        if let token = currentToken(),
           let expiry = tokenExpiry(token),
           expiry.timeIntervalSinceNow > 3 * 86_400 {
            if !includePackageKey { return }
            // 令牌有效但包钥匙没拿到时立刻补拿，不受一小时节流挡
            // （哥哥真机 build68：登入了下载还提示包钥匙没拿到）。
            await refreshPackageKeyIfNeeded(force: currentPackageKey() == nil)
            if currentPackageKey() != nil { return }
            // 补拿不到就往下走重新登入换令牌+钥匙，不直接放弃。
        }
        // 用户和管理可能同时登着：两边记住的账号都试，
        // 一边换不到换另一边，不因优先顺序卡死。
        var attempts: [(credentials: (account: String, password: String), paths: [String])] = []
        if isAdminLoggedIn,
           let admin = LoginKeychain.load(service: LoginKeychain.adminService),
           !admin.account.isEmpty, !admin.password.isEmpty {
            // 管理登入是本机校验，服务器可能还没同名账号：登入拿不到
            // 令牌时用同一账号密码自动注册开通，再拿令牌+包钥匙。
            attempts.append((admin, ["/login", "/register"]))
        }
        if isUserLoggedIn,
           let user = LoginKeychain.load(service: LoginKeychain.userService),
           !user.account.isEmpty, !user.password.isEmpty,
           !attempts.contains(where: { $0.credentials.account.lowercased() == user.account.lowercased() }) {
            attempts.append((user, ["/login"]))
        }
        guard !attempts.isEmpty else {
            if includePackageKey { await refreshPackageKeyIfNeeded(force: true) }
            return
        }
        for attempt in attempts {
          for host in MirrorConfig.api {
            for path in attempt.paths {
              guard let url = URL(string: host + path) else { continue }
              var req = URLRequest(url: url)
              req.httpMethod = "POST"
              req.timeoutInterval = 15
              req.setValue("application/json", forHTTPHeaderField: "Content-Type")
              req.setValue(userAgent, forHTTPHeaderField: "User-Agent")
              req.httpBody = try? JSONSerialization.data(withJSONObject: [
                  "account": attempt.credentials.account,
                  "password": attempt.credentials.password,
                  "device": DeviceIssuance.deviceCode])
              guard let (data, response) = try? await URLSession.shared.data(for: req),
                    (response as? HTTPURLResponse)?.statusCode == 200,
                    let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                    (obj["ok"] as? Int) == 1 else { continue }
              saveServerKey(serverKey(from: obj), account: attempt.credentials.account)
              savePackageKey(packageKeyString(from: obj), account: attempt.credentials.account)
              if includePackageKey { await refreshPackageKeyIfNeeded(force: true) }
              return
            }
          }
        }
    }

    // MARK: 包钥匙（BIZHIXIA2 解密用，服务器按账号发）

    /// 登录响应/钥匙接口里包钥匙的字段名都认。
    static func packageKeyString(from obj: [String: Any]?) -> String? {
        for field in ["packageKey", "catalogKey", "decryptKey", "contentKey", "key"] {
            if let value = obj?[field] as? String, decodePackageKey(value) != nil {
                return value
            }
        }
        return nil
    }

    /// 包钥匙解码：base64/base64url/hex 的 32 字节都认；
    /// 不是 32 字节的当口令，SHA256 后作钥匙（服务器两种发法都接）。
    static func decodePackageKey(_ text: String) -> Data? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        var b64 = trimmed.replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        while b64.count % 4 != 0 { b64 += "=" }
        if let data = Data(base64Encoded: b64), data.count == 32 { return data }
        if trimmed.count == 64, trimmed.allSatisfy({ $0.isHexDigit }) {
            var data = Data()
            var index = trimmed.startIndex
            while index < trimmed.endIndex {
                let next = trimmed.index(index, offsetBy: 2)
                guard let byte = UInt8(trimmed[index..<next], radix: 16) else { return nil }
                data.append(byte)
                index = next
            }
            if data.count == 32 { return data }
        }
        // 令牌长这样（v1.xxx.yyy）不是包钥匙，别误存。
        if trimmed.hasPrefix("v1.") || trimmed.hasPrefix("wk_") { return nil }
        return Data(SHA256.hash(data: Data(trimmed.utf8)))
    }

    static func savePackageKey(_ key: String?, account: String) {
        guard let key, decodePackageKey(key) != nil else { return }
        LoginKeychain.save(service: LoginKeychain.packageKeyService,
                           account: account, password: key)
    }

    /// 本机存的包钥匙（32 字节）：账号对得上才给，退出登入就清掉。
    static func currentPackageKey() -> Data? {
        guard isLoggedIn,
              let saved = LoginKeychain.load(service: LoginKeychain.packageKeyService)
        else { return nil }
        guard loggedInAccounts().contains(where: {
            $0.lowercased() == saved.account.lowercased()
        }) else { return nil }
        return decodePackageKey(saved.password)
    }

    /// 没包钥匙时带令牌 POST 拿钥匙接口去拿（旧 GET 兜底接口
    /// 服务器上不存在，api 线回网页、香港线 404，已删别白试）。
    /// 拿不到不报错（服务器还没发钥匙的过渡期，旧包照常解）。
    static func refreshPackageKeyIfNeeded(force: Bool = false) async {
        guard currentPackageKey() == nil, let token = currentToken() else { return }
        // 节流：服务器还没发包钥匙时别每次拉目录都挨个试接口拖慢；
        // 下载真缺钥匙时 force 立刻拿。
        let lastKey = "win97-package-key-last-try"
        let last = UserDefaults.standard.double(forKey: lastKey)
        if !force, Date().timeIntervalSince1970 - last < 3600 { return }
        // 失败负缓存 60 秒（同一令牌）：接口连不上时别每次下载都
        // 把三条地址×三次重试整链再等一遍；换了新令牌立刻放行。
        let tokenMark = SHA256.hash(data: Data(token.utf8)).map { String(format: "%02x", $0) }.joined()
        if force,
           UserDefaults.standard.string(forKey: "win97-package-key-last-token") == tokenMark,
           Date().timeIntervalSince1970 - last < 60 { return }
        UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: lastKey)
        UserDefaults.standard.set(tokenMark, forKey: "win97-package-key-last-token")
        let account = currentAccount()
        // 服务器接口：POST 拿钥匙接口（地址读配置）带令牌。
        // 连接中途断实测常见：同一地址网络失败/5xx 重试 2 次再换线；
        // 200 没钥匙、401 令牌不对重试没用，直接换线/放弃。
        for endpoint in MirrorConfig.api.map({ $0 + MirrorConfig.keyEndpoint }) {
            guard let url = URL(string: endpoint) else { continue }
            for _ in 0..<3 {
                var req = URLRequest(url: url)
                req.httpMethod = "POST"
                req.timeoutInterval = 15
                req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
                req.setValue(userAgent, forHTTPHeaderField: "User-Agent")
                do {
                    let (data, response) = try await URLSession.shared.data(for: req)
                    let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                    if status >= 500 { continue }
                    if status == 401 {
                        // 旧令牌已被服务器作废（过期时间还没到也一样）：
                        // 清掉它，后面自动恢复靠记住的账号密码重新登入换新，
                        // 不让哥哥手动退出重登。
                        LoginKeychain.delete(service: LoginKeychain.catalogKeyService)
                        break
                    }
                    guard status == 200 else { break }
                    if let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                       let key = packageKeyString(from: obj) {
                        savePackageKey(key, account: account)
                        return
                    }
                    let text = String(decoding: data, as: UTF8.self)
                    if decodePackageKey(text) != nil, !text.contains("<") {
                        savePackageKey(text.trimmingCharacters(in: .whitespacesAndNewlines),
                                       account: account)
                        return
                    }
                    break
                } catch {
                    continue
                }
            }
        }
    }

    /// 下载缺钥匙/钥匙失效时自动恢复，不靠手动重新登入：
    /// 先按现令牌补拿钥匙；补不到（旧令牌被作废）就清掉旧令牌和
    /// 旧钥匙，凭钥匙串记住的账号密码重新登入（管理/用户双试，
    /// 管理没服务器账号会自动注册开通）换新令牌+新钥匙。
    /// forceRelogin=true 是钥匙在但解不开包（旧钥匙失效）时用：
    /// 直接清掉重登换新。记住过密码才自动得起来；没记住的
    /// （needsReloginForKey）返回 false，界面明说退出重登一次。
    static func recoverPackageKeyAutomatically(forceRelogin: Bool = false) async -> Bool {
        if !forceRelogin {
            if currentPackageKey() != nil { return true }
            await refreshTokenIfNeeded()
            await refreshPackageKeyIfNeeded(force: true)
            if currentPackageKey() != nil { return true }
        }
        LoginKeychain.delete(service: LoginKeychain.catalogKeyService)
        LoginKeychain.delete(service: LoginKeychain.packageKeyService)
        await refreshTokenIfNeeded()
        await refreshPackageKeyIfNeeded(force: true)
        return currentPackageKey() != nil
    }

    /// 管理号第二线：只有管理员登入且本机钥匙串存了 GitHub 钥匙
    /// 才有，普通用户只有香港线。钥匙只读本机，配置不下发。
    static func adminGitHubToken() -> String? {
        guard isAdminLoggedIn else { return nil }
        // AccountStore 钥匙串条目：service zylove-catalog-token / owner，
        // 老服务名也认（老键名不动，改了老数据读不到）。
        for service in ["zylove-catalog-token", "wallive-catalog-token"] {
            let query: [String: Any] = [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: service,
                kSecAttrAccount as String: "owner",
                kSecReturnData as String: true,
            ]
            var result: AnyObject?
            if SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
               let data = result as? Data,
               let token = String(data: data, encoding: .utf8), !token.isEmpty {
                return token
            }
        }
        return nil
    }

    /// 给管理第二线请求带 GitHub 钥匙（私有仓库 Contents 接口）。
    static func applyAdmin(to request: inout URLRequest) -> Bool {
        guard let token = adminGitHubToken() else { return false }
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/vnd.github.raw", forHTTPHeaderField: "Accept")
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        return true
    }

    /// 给香港线请求带令牌头。只发香港域名：令牌绝不发第三方镜像。
    /// 没令牌也带 UA/账号/角色，服务器宽限期靠 UA 放行旧版/过渡。
    static func apply(to request: inout URLRequest) {
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        let host = request.url?.host?.lowercased() ?? ""
        let configHosts = Set(MirrorConfig.catalogRoutes.compactMap {
            URL(string: $0)?.host?.lowercased()
        } + [MirrorConfig.hongKongHost])
        guard isLoggedIn, configHosts.contains(host) else { return }
        let account = currentAccount()
        if !account.isEmpty {
            request.setValue(account, forHTTPHeaderField: "X-Win97-Account")
        }
        request.setValue(isUserLoggedIn ? "user" : (account.isEmpty ? "temp" : "admin"),
                         forHTTPHeaderField: "X-Win97-Role")
        request.setValue(DeviceIssuance.deviceCode, forHTTPHeaderField: "X-Win97-Device")
        if let token = currentToken() {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            request.setValue(token, forHTTPHeaderField: "X-Win97-Key")
        }
    }

    /// 给视频播放器用的请求头（AVURLAsset 带头）：跟 apply 同一套
    /// 域名白名单，令牌只发自家域名。封面/预览宽限关了也要能通。
    static func httpHeaders(for url: URL) -> [String: String] {
        var request = URLRequest(url: url)
        apply(to: &request)
        return request.allHTTPHeaderFields ?? [:]
    }
}

/// 管理员账号仓库：账号密码提前写好，只认这一个账号，没有注册。
/// 临时密码：只存在内存里（不存手机、不用时不留痕），用一次就作废，
/// 退出软件（进程没了）也就没了；只有主人的密码能一直用。
@MainActor
final class AccountStore: ObservableObject {
    /// 提前写好的管理员账号（只有这一个能登入）。
    static let ownerUsername = "z5226858"
    /// 提前写好的管理员密码加密结果（SHA256，原文不在代码里）。
    static let ownerPasswordHash = "b1bed578b99f0e87872cc992ae1c273f757949815fe7f9ada4216edcc3ed27c3"

    @Published private(set) var currentUser: String?
    /// 这次登入是不是临时密码登进来的（临时登入看不到仓库钥匙）。
    @Published private(set) var isTempSession = false
    /// 是不是主人本人登入（验证码/临时密码登进来的是临时身份，不算管理员，
    /// 不能改目录、不能进编辑页；2026-12-16 用户问起后钉死）。
    var isOwner: Bool { currentUser != nil && !isTempSession }
    /// 临时密码：只放内存，不进 UserDefaults、不进钥匙串，退出软件就没了。
    /// 所有 AccountStore 共用同一份（静态），设在哪台手机上就只在哪台手机上能用。
    static var tempPassword: String?
    /// 本次打开 App 的登入状态共用一份：导航栏登入后，扫描/导出等页面
    /// 直接认，不再重复要登入。退出软件就没了（主人登入另有存盘恢复）。
    nonisolated(unsafe) static var sessionUser: String?
    nonisolated(unsafe) static var sessionIsTemp = false
    /// 现在有没有人登着（主人或临时都算）。
    nonisolated static var hasSession: Bool { sessionUser != nil }
    /// 现在是不是主人本人登着（临时/验证码不算）。
    /// 各页面共用这一份判断，不各记各的，免得登了还被当没登。
    nonisolated static var hasOwnerSession: Bool { sessionUser == ownerUsername && !sessionIsTemp }
    /// 临时密码有没有设好（给界面显示用）。
    static var hasTempPassword: Bool { tempPassword != nil && !tempPassword!.isEmpty }

    private let currentKey = "zylove-current-user"
    /// 老键名：第一次读新键名没东西时，从老键名搬过来，搬完清掉老键名。
    private let legacyCurrentKey = "wallive-current-user"

    init() {
        if let session = Self.sessionUser {
            currentUser = session
            isTempSession = Self.sessionIsTemp
            return
        }
        // 只认提前写好的那一个账号，旧版本留下的登入名不算数。
        // 临时登入不存盘，重启 App 后一定是未登入。
        var user = UserDefaults.standard.string(forKey: currentKey)
        if user == nil, let legacy = UserDefaults.standard.string(forKey: legacyCurrentKey) {
            user = legacy
            UserDefaults.standard.set(legacy, forKey: currentKey)
            UserDefaults.standard.removeObject(forKey: legacyCurrentKey)
        }
        if let user, user == Self.ownerUsername {
            currentUser = user
            Self.sessionUser = user
            Self.sessionIsTemp = false
        } else {
            currentUser = nil
            UserDefaults.standard.removeObject(forKey: currentKey)
        }
        isTempSession = false
    }

    private static func hash(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    /// 设临时密码（只有主人能设）：给朋友用一次，登进去那一刻就作废。
    /// 空串等于清除。
    static func setTempPassword(_ password: String) {
        let trimmed = password.trimmingCharacters(in: .whitespaces)
        tempPassword = trimmed.isEmpty ? nil : trimmed
    }

    static func clearTempPassword() { tempPassword = nil }

    // MARK: - 6 位验证码（给朋友在自己手机上登入用，原理是动态口令）

    /// 验证码窗口：5 分钟一个窗口（300 秒）。
    static let codeWindowSeconds: Int = 300

    /// 用过的验证码（只放内存）：记“窗口号-验证码”，用过的再输就报不对。
    /// 窗口一切换就把旧窗口的清掉，只留当前窗口和上一个窗口的。
    static var usedCodes: Set<String> = []
    /// 上次记用过码时是哪个窗口。
    static var usedCodesWindow: Int = 0

    /// 当前是第几个 5 分钟窗口。
    static var currentCodeWindow: Int {
        Int(Date().timeIntervalSince1970) / codeWindowSeconds
    }

    /// 算出某一个窗口的 6 位验证码：钥匙就是主人密码的加密结果（两台手机都一样），
    /// 消息是窗口号；同一窗口算出来是一样的。
    /// 取 HMAC 前 4 个字节拼成一个数，对 1000000 取余，不足 6 位前面补 0。
    static func makeCode(window: Int) -> String {
        let key = SymmetricKey(data: Data(ownerPasswordHash.utf8))
        var windowBE = UInt64(window).bigEndian
        let message = Data(bytes: &windowBE, count: 8)
        let mac = HMAC<SHA256>.authenticationCode(for: message, using: key)
        let bytes = [UInt8](mac)
        var value: UInt32 = 0
        for i in 0..<4 {
            value = (value << 8) | UInt32(bytes[i])
        }
        return String(format: "%06d", Int(value % 1_000_000))
    }

    /// 主人点一下生成的当前验证码（只给界面显示用，不存盘、不写日志）。
    static func currentCode() -> String {
        makeCode(window: currentCodeWindow)
    }

    /// 用验证码登入：当前窗口和上一个窗口的码都认（防两台手机时间差几秒、朋友输得慢），共 10 分钟有效。
    /// 一码一用：用过的再输就报不对。
    /// 验对了就按临时登入处理（能导出壁纸、看不到钥匙、改不了目录、不存盘）。
    func loginWithCode(_ code: String) -> String? {
        let trimmed = code.trimmingCharacters(in: .whitespaces)
        guard trimmed.count == 6, trimmed.allSatisfy({ $0.isNumber }) else {
            return "验证码不对或已过期。"
        }
        let window = Self.currentCodeWindow
        // 窗口换了：把上上个窗口及更早的用过记录清掉，当前窗口和上一个窗口的留着防重用。
        if Self.usedCodesWindow != window {
            Self.usedCodes = Self.usedCodes.filter { entry in
                let parts = entry.split(separator: "-", maxSplits: 1)
                guard parts.count == 2, let w = Int(parts[0]) else { return false }
                return w >= window - 1
            }
            Self.usedCodesWindow = window
        }
        // 当前窗口和上一个窗口的码都认。
        for w in [window, window - 1] {
            let expected = Self.makeCode(window: w)
            if trimmed == expected {
                let usedKey = "\(w)-\(trimmed)"
                // 这个码已经用过了，再输也不放行。
                if Self.usedCodes.contains(usedKey) {
                    return "验证码不对或已过期。"
                }
                Self.usedCodes.insert(usedKey)
                currentUser = "临时"
                isTempSession = true
                Self.sessionUser = "临时"
                Self.sessionIsTemp = true
                UserDefaults.standard.removeObject(forKey: currentKey)
                return nil
            }
        }
        return "验证码不对或已过期。"
    }

    /// 登入：先认主人的账号密码；再认临时密码（用一次就作废，不存盘）。
    /// 不对都只报同一句。
    func login(username: String, password: String) -> String? {
        let name = username.trimmingCharacters(in: .whitespaces)
        if name == Self.ownerUsername, Self.hash(password) == Self.ownerPasswordHash {
            currentUser = name
            isTempSession = false
            Self.sessionUser = name
            Self.sessionIsTemp = false
            UserDefaults.standard.set(name, forKey: currentKey)
            LoginKeychain.save(service: LoginKeychain.adminService, account: name, password: password)
            // 管理登入立刻向服务器换令牌+包钥匙（没同名账号自动开通），
            // 不等拉目录/下载时才发现钥匙没拿到。
            Task { await CatalogAuth.refreshTokenIfNeeded() }
            return nil
        }
        // 临时密码：密码对上就放行，登进去这一刻密码就作废（只用一次）；
        // 临时登入不存盘，退出软件重进就得重新登。
        if let temp = Self.tempPassword, !temp.isEmpty, password == temp {
            Self.tempPassword = nil
            currentUser = "临时"
            isTempSession = true
            Self.sessionUser = "临时"
            Self.sessionIsTemp = true
            UserDefaults.standard.removeObject(forKey: currentKey)
            return nil
        }
        return "账号或密码不对。"
    }

    func logout() {
        // 只清这一边的令牌/包钥匙，另一边还登着别全清。
        CatalogAuth.clearServerKey(account: currentUser ?? "")
        currentUser = nil
        isTempSession = false
        Self.sessionUser = nil
        Self.sessionIsTemp = false
        UserDefaults.standard.removeObject(forKey: currentKey)
    }

    // MARK: - GitHub token（钥匙串）

    private let tokenService = "zylove-catalog-token"
    /// 老服务名：第一次读新服务名没东西时，从老服务名搬过来，搬完清掉老服务名。
    private let legacyTokenService = "wallive-catalog-token"
    private let tokenAccount = "owner"

    /// 读 token（只给改目录仓库的接口用，从不在界面上显示原文）。
    func loadToken() -> String? {
        // 临时身份拿不到仓库钥匙，改不了目录。
        if isTempSession { return nil }
        if let token = readToken(service: tokenService) { return token }
        if let token = readToken(service: legacyTokenService) {
            saveToken(token)
            deleteToken(service: legacyTokenService)
            return token
        }
        return nil
    }

    private func readToken(service: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: tokenAccount,
            kSecReturnData as String: true,
        ]
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data,
              let token = String(data: data, encoding: .utf8),
              !token.isEmpty
        else { return nil }
        return token
    }

    /// 存 token（有旧的就覆盖）。
    func saveToken(_ token: String) {
        let trimmed = token.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return }
        let data = Data(trimmed.utf8)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: tokenService,
            kSecAttrAccount as String: tokenAccount,
        ]
        if SecItemCopyMatching(query as CFDictionary, nil) == errSecSuccess {
            SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        } else {
            var attrs = query
            attrs[kSecValueData as String] = data
            SecItemAdd(attrs as CFDictionary, nil)
        }
    }

    func clearToken() {
        deleteToken(service: tokenService)
        deleteToken(service: legacyTokenService)
    }

    private func deleteToken(service: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: tokenAccount,
        ]
        SecItemDelete(query as CFDictionary)
    }

    var hasToken: Bool { loadToken() != nil }
}

/// 管理员页：没登入 → 登入表单（没有注册入口）；已登入 → 管理员页（含 token）。
/// store 不传就自己新建一个（管理页账号入口用共用的那一个）。
struct AccountView: View {
    @StateObject private var store: AccountStore

    init(store: AccountStore? = nil) {
        _store = StateObject(wrappedValue: store ?? AccountStore())
    }

    var body: some View {
        NavigationStack {
            if let user = store.currentUser {
                AdminPage(store: store, user: user)
            } else {
                LoginPage(store: store)
            }
        }
    }
}

// MARK: - 登录注册共用件（浮动标签 + 错误抖动）

/// 输入框抖动：trigger 每加一，左右摆两下回到原位（输错时用）。
/// 开了「减弱动态效果」就不摆，只剩红框和提示。
private struct ShakeEffect: GeometryEffect {
    var animatableData: CGFloat
    let enabled: Bool

    init(trigger: Int, enabled: Bool) {
        animatableData = CGFloat(trigger)
        self.enabled = enabled
    }

    func effectValue(size: CGSize) -> ProjectionTransform {
        guard enabled else { return ProjectionTransform(.identity) }
        let x = 7 * sin(animatableData * .pi * 4)
        return ProjectionTransform(CGAffineTransform(translationX: x, y: 0))
    }
}

/// 输错时的震动：跟系统输错密码一个手感。
private func authErrorHaptic() {
    UINotificationFeedbackGenerator().notificationOccurred(.error)
}

/// 浮动标签输入框：没填时标签就是占位字居中放着，
/// 点进去或填了字，标签上浮缩小到左上角，输入字落到下半截。
/// 输错时红框 + 抖动（shakeTrigger 加一就抖一次）。
private struct FloatingLabelField: View {
    let title: String
    let systemImage: String
    @Binding var text: String
    var secure = false
    var keyboardType: UIKeyboardType = .default
    var contentType: UITextContentType? = nil
    var autocapitalization: TextInputAutocapitalization = .never
    var autocorrectionDisabled = false
    var isError = false
    var shakeTrigger = 0
    /// 父页想把焦点送进来时把这个数加一（回车跳下一格用）。
    var focusTrigger = 0
    /// 父页想收键盘时把这个数加一。
    var blurTrigger = 0
    var submitLabel: SubmitLabel = .done
    var onSubmit: () -> Void = {}

    @FocusState private var focused: Bool
    @State private var showPassword = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var floated: Bool { focused || !text.isEmpty }

    /// 输入框统一样式：焦点、字体、键盘、回车都套在这里。
    private func styled<Field: View>(_ field: Field) -> some View {
        field
            .focused($focused)
            .font(.system(size: 16, weight: .medium))
            .foregroundStyle(.white)
            .tint(ThemeManager.shared.accentColor)
            .keyboardType(keyboardType)
            .textContentType(contentType)
            .textInputAutocapitalization(autocapitalization)
            .autocorrectionDisabled(autocorrectionDisabled)
            .submitLabel(submitLabel)
            .onSubmit(onSubmit)
    }

    private var borderStyle: AnyShapeStyle {
        if isError { return AnyShapeStyle(Color.red.opacity(0.9)) }
        if focused {
            return AnyShapeStyle(ThemeManager.shared.accentGradient)
        }
        return AnyShapeStyle(Color.white.opacity(0.14))
    }

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: systemImage)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(isError ? .red : (floated ? ThemeManager.shared.accentColor : .white.opacity(0.45)))
                .frame(width: 22)
            ZStack(alignment: .leading) {
                Text(title)
                    .font(.system(size: floated ? 11 : 16,
                                  weight: floated ? .semibold : .regular))
                    .foregroundStyle(isError ? .red
                                     : (focused ? ThemeManager.shared.accentColor : .white.opacity(0.45)))
                    .lineLimit(1)
                    .offset(y: floated ? -15 : 0)
                    .allowsHitTesting(false)
                Group {
                    if secure && !showPassword {
                        styled(SecureField("", text: $text))
                    } else {
                        styled(TextField("", text: $text))
                    }
                }
                .offset(y: floated ? 9 : 0)
                .accessibilityLabel(title)
            }
            if secure {
                Button {
                    showPassword.toggle()
                } label: {
                    Image(systemName: showPassword ? "eye.slash.fill" : "eye.fill")
                        .font(.system(size: 15))
                        .foregroundStyle(.white.opacity(0.5))
                        .frame(width: 32, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(showPassword ? "隐藏密码" : "显示密码")
            } else if focused && !text.isEmpty {
                Button {
                    text = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 15))
                        .foregroundStyle(.white.opacity(0.4))
                        .frame(width: 32, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("清空")
            }
        }
        .padding(.horizontal, 14)
        .frame(height: 60)
        .background {
            ZStack {
                RoundedRectangle(cornerRadius: 16)
                    .fill(Color.white.opacity(focused ? 0.10 : 0.07))
                if isError {
                    RoundedRectangle(cornerRadius: 16)
                        .fill(Color.red.opacity(0.08))
                }
            }
        }
        .overlay {
            RoundedRectangle(cornerRadius: 16)
                .stroke(borderStyle, lineWidth: isError || focused ? 1.6 : 1)
        }
        .shadow(color: isError ? .red.opacity(0.35)
               : (focused ? ThemeManager.shared.accentColor.opacity(0.25) : .clear),
                radius: 10, y: 4)
        .contentShape(RoundedRectangle(cornerRadius: 16))
        .onTapGesture { focused = true }
        .modifier(ShakeEffect(trigger: shakeTrigger, enabled: !reduceMotion))
        .animation(.spring(response: 0.38, dampingFraction: 0.78), value: floated)
        .animation(.easeInOut(duration: 0.2), value: focused)
        .animation(.easeInOut(duration: 0.2), value: isError)
        .onChange(of: focusTrigger) { _, _ in focused = true }
        .onChange(of: blurTrigger) { _, _ in focused = false }
    }
}

/// 错误/成功提示条：从上边滑出来，不再只是一行红字。
private struct AuthMessageHint: View {
    let text: String
    var isError = true

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: isError ? "exclamationmark.circle.fill"
                                      : "checkmark.circle.fill")
                .font(.system(size: 14, weight: .semibold))
            Text(text)
                .font(.caption.weight(.medium))
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .foregroundStyle(isError ? .red : .green)
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background((isError ? Color.red : Color.green).opacity(0.12),
                    in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12)
            .stroke((isError ? Color.red : Color.green).opacity(0.35), lineWidth: 1))
    }
}

/// 登录注册页头：渐变图标圆 + 标题 + 一句说明。
private struct AuthHeader: View {
    let systemImage: String
    let title: String
    let subtitle: String

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: systemImage)
                .font(.system(size: 26, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 64, height: 64)
                .background(ThemeManager.shared.accentGradient, in: Circle())
                .overlay(Circle().stroke(.white.opacity(0.25), lineWidth: 1))
                .shadow(color: ThemeManager.shared.accentColor.opacity(0.35), radius: 14, y: 6)
            Text(title).font(.title3).bold()
            Text(subtitle)
                .font(.subheadline).foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity)
    }
}

/// 登入表单：只认提前写好的那一个账号，没有注册、找回入口。
private struct LoginPage: View {
    @ObservedObject var store: AccountStore
    @State private var username = ""
    @State private var password = ""
    @State private var error = ""
    @State private var usernameError = false
    @State private var passwordError = false
    @State private var shake = 0
    @State private var passwordFocus = 0
    @State private var code = ""
    @State private var codeError = ""
    @State private var codeFieldError = false
    @State private var codeShake = 0
    @AppStorage("win97-user-nick") private var userNick = ""

    var body: some View {
        ScrollView {
            VStack(spacing: 18) {
                AuthHeader(systemImage: "photo.stack.fill",
                           title: "换一张壁纸，换一个心情",
                           subtitle: "你好我好大家好")
                    .staggerAppear(index: 0)
                    .onAppear {
                        if username.isEmpty, password.isEmpty,
                           let saved = LoginKeychain.load(service: LoginKeychain.adminService) {
                            username = saved.account
                            password = saved.password
                        }
                    }

                VStack(spacing: 14) {
                    FloatingLabelField(title: "账号", systemImage: "person.fill",
                                       text: $username,
                                       contentType: .username,
                                       autocorrectionDisabled: true,
                                       isError: usernameError,
                                       shakeTrigger: shake,
                                       submitLabel: .next,
                                       onSubmit: { passwordFocus += 1 })
                    FloatingLabelField(title: "密码", systemImage: "lock.fill",
                                       text: $password, secure: true,
                                       contentType: .password,
                                       autocorrectionDisabled: true,
                                       isError: passwordError,
                                       shakeTrigger: shake,
                                       focusTrigger: passwordFocus,
                                       submitLabel: .go,
                                       onSubmit: submitLogin)
                    if !error.isEmpty {
                        AuthMessageHint(text: error)
                            .transition(.move(edge: .top).combined(with: .opacity))
                    }
                    Button(action: submitLogin) {
                        HStack(spacing: 8) {
                            Text("登入").font(.headline)
                            Image(systemName: "arrow.right.circle.fill")
                        }
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 15)
                        .background(ThemeManager.shared.accentGradient, in: Capsule())
                        .shadow(color: ThemeManager.shared.accentColor.opacity(0.3), radius: 10, y: 5)
                    }
                    .buttonStyle(PolishPressStyle())
                }
                .padding(18)
                .polishCard(cornerRadius: 20)
                .staggerAppear(index: 1)

                // 用验证码登入：十分钟有效，用一次作废；登进来是临时身份，看不到钥匙、改不了目录。
                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 8) {
                        PolishIconBadge(systemName: "number")
                        VStack(alignment: .leading, spacing: 2) {
                            Text("用验证码登入").font(.subheadline).bold()
                            Text("十分钟有效，用一次作废。")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 0)
                    }
                    FloatingLabelField(title: "6 位验证码", systemImage: "number",
                                       text: $code,
                                       keyboardType: .numberPad,
                                       contentType: .oneTimeCode,
                                       autocorrectionDisabled: true,
                                       isError: codeFieldError,
                                       shakeTrigger: codeShake,
                                       submitLabel: .go,
                                       onSubmit: submitCode)
                    if !codeError.isEmpty {
                        AuthMessageHint(text: codeError)
                            .transition(.move(edge: .top).combined(with: .opacity))
                    }
                    Button(action: submitCode) {
                        Text("用验证码登入")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 13)
                            .background(.white.opacity(0.08), in: Capsule())
                            .overlay(Capsule().stroke(.white.opacity(0.16), lineWidth: 1))
                    }
                    .buttonStyle(PolishPressStyle())
                }
                .padding(18)
                .polishCard(cornerRadius: 20)
                .staggerAppear(index: 2)
            }
            .frame(maxWidth: 460)
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 20)
            .padding(.vertical, 24)
        }
        .background(AppBackgroundView())
        .navigationTitle("登入")
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: username) { _, _ in clearLoginError() }
        .onChange(of: password) { _, _ in clearLoginError() }
        .onChange(of: code) { _, _ in
            guard codeFieldError || !codeError.isEmpty else { return }
            withAnimation(.easeOut(duration: 0.2)) {
                codeFieldError = false
                codeError = ""
            }
        }
    }

    private func clearLoginError() {
        guard usernameError || passwordError || !error.isEmpty else { return }
        withAnimation(.easeOut(duration: 0.2)) {
            usernameError = false
            passwordError = false
            error = ""
        }
    }

    private func submitLogin() {
        usernameError = username.trimmingCharacters(in: .whitespaces).isEmpty
        passwordError = password.isEmpty
        if usernameError || passwordError {
            showLoginError("先把账号和密码填好。")
            return
        }
        if let message = store.login(username: username, password: password) {
            usernameError = true
            passwordError = true
            showLoginError(message)
        }
    }

    private func showLoginError(_ text: String) {
        authErrorHaptic()
        withAnimation(.spring(response: 0.42, dampingFraction: 0.8)) {
            error = text
            shake += 1
        }
    }

    private func submitCode() {
        if code.trimmingCharacters(in: .whitespaces).count != 6 {
            codeFieldError = true
            showCodeError("验证码要填 6 位。")
            return
        }
        if let message = store.loginWithCode(code) {
            codeFieldError = true
            showCodeError(message)
        }
    }

    private func showCodeError(_ text: String) {
        authErrorHaptic()
        withAnimation(.spring(response: 0.42, dampingFraction: 0.8)) {
            codeError = text
            codeShake += 1
        }
    }
}

/// 管理员页：登入后显示，含 GitHub token（改目录仓库时用，只存本机钥匙串）。
/// 临时登入不显示 token：只能用导出壁纸，看不到、也改不了仓库钥匙。
private struct AdminPage: View {
    static func readIssuance(url: URL) -> String {
        guard let data = try? Data(contentsOf: url) else { return "没读到文件。" }
        let text = String(decoding: data, as: UTF8.self)
        let pattern = "(Win97Issuance|WalliveIssuance).{0,8}?1\\.([0-9a-f]{32})"
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.dotMatchesLineSeparators]) else { return "读取失败。" }
        var found: [String] = []
        for m in regex.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            if let r = Range(m.range(at: 2), in: text) {
                let id = String(text[r])
                if !found.contains(id) { found.append(id) }
            }
        }
        return found.isEmpty ? "没读到发行标记。" : "发行编号：" + found.joined(separator: "、")
    }

    @ObservedObject var store: AccountStore
    let user: String
    @State private var token = ""
    @State private var tokenSaved = false
    @State private var tokenNote = ""
    @State private var tempPasswordInput = ""
    @State private var tempNote = ""
    @State private var generatedCode = ""
    @State private var showBatchImport = false
    @State private var codeCopied = false
    @State private var showIssuancePicker = false
    @State private var issuanceResult = ""

    var body: some View {
        ScrollView {
        VStack(alignment: .leading, spacing: 10) {
            Text("你好，\(user)").font(.headline).bold()
            if store.isTempSession {
                Text("临时登入").font(.subheadline)
                    .padding(.horizontal, 10).padding(.vertical, 4)
                    .background(.orange).foregroundStyle(.white)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                Text("只能导出壁纸。")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text("管理员").font(.subheadline)
                    .padding(.horizontal, 10).padding(.vertical, 4)
                    .background(.red).foregroundStyle(.white)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                Text("目录编辑只有你能改。")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Divider()
            if store.isTempSession {
                // 临时登入：不显示仓库钥匙。
            } else {
                Divider()
                // 给朋友生成验证码（只有主人能看到）：点一下算出当前窗口的 6 位数，
                // 告诉朋友，他在他手机上输进去就能登入导出壁纸；5 分钟内有效，用一次就作废。
                // 钥匙本身不显示、不写盘、不写日志。
                VStack(alignment: .leading, spacing: 5) {
                    Text("给朋友生成验证码").font(.subheadline).bold()
                    Text("给朋友登入导出用，5 分钟有效。")
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Button("生成验证码") {
                        generatedCode = AccountStore.currentCode()
                        codeCopied = false
                    }
                    .buttonStyle(.borderedProminent).controlSize(.small)
                    if !generatedCode.isEmpty {
                        HStack(spacing: 12) {
                            Text(generatedCode)
                                .font(.system(size: 28, weight: .bold, design: .monospaced))
                            Button(codeCopied ? "已复制" : "一键复制") {
                                UIPasteboard.general.string = generatedCode
                                codeCopied = true
                            }
                            .buttonStyle(.bordered).controlSize(.small)
                        }
                        Text("5 分钟内有效，用一次就作废。")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                Divider()
                // 导入壁纸包（批量）：挪到管理员页里，只有主人能进（2026-12-16 用户定）。
                VStack(alignment: .leading, spacing: 5) {
                    Text("导入壁纸包").font(.subheadline).bold()
                    Text("ZIP 批量进目录。")
                        .font(.caption).foregroundStyle(.secondary)
                    Button("导入壁纸包") { showBatchImport = true }
                        .buttonStyle(.borderedProminent).controlSize(.small)
                }
                Divider()
                // 读发行标记：选个壁纸包，读图片里藏的发行编号。
                VStack(alignment: .leading, spacing: 5) {
                    Text("读发行标记").font(.subheadline).bold()
                    Text("读包里藏的发行编号。")
                        .font(.caption).foregroundStyle(.secondary)
                    Button("选壁纸包读编号") { showIssuancePicker = true }
                        .buttonStyle(.bordered).controlSize(.small)
                    if !issuanceResult.isEmpty {
                        Text(issuanceResult).font(.caption).textSelection(.enabled)
                    }
                }
                Divider()
                VStack(alignment: .leading, spacing: 5) {
                    Text("GitHub 钥匙（改目录仓库时用）").font(.subheadline).bold()
                    Text("改目录时用，填一次就行。")
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    SecureField("贴入钥匙", text: $token)
                        .textFieldStyle(.roundedBorder)
                        .textInputAutocapitalization(.never)
                        .textContentType(.none)
                    HStack {
                        Button("保存钥匙") {
                            store.saveToken(token)
                            token = ""
                            tokenSaved = true
                            tokenNote = "钥匙已保存。"
                        }
                        .buttonStyle(.borderedProminent).controlSize(.small)
                        .disabled(token.isEmpty)
                        if tokenSaved {
                            Button("清除钥匙", role: .destructive) {
                                store.clearToken()
                                tokenSaved = false
                                tokenNote = "钥匙已清除。"
                            }
                            .buttonStyle(.bordered).controlSize(.small)
                        }
                    }
                    if !tokenNote.isEmpty { Text(tokenNote).font(.caption).foregroundStyle(.secondary) }
                    Text(tokenSaved ? "钥匙状态：已保存" : "钥匙状态：未保存")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Button("退出登入", role: .destructive) { store.logout() }
                .buttonStyle(.bordered).controlSize(.small)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding()
        }
        .background(AppBackgroundView())
        .navigationTitle("我的账号")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { tokenSaved = store.hasToken }
        .sheet(isPresented: $showBatchImport) {
            BatchImportView()
                .environmentObject(store)
        }
        .sheet(isPresented: $showIssuancePicker) {
            DocumentPicker(contentTypes: [.item]) { url in
                issuanceResult = Self.readIssuance(url: url)
            }
        }
    }
}

// MARK: - 设备编号与下载标记
/// 每台设备一个唯一编号（8 位，管理页显示可复制）。
/// 目录下载壁纸时把编号哈希塞进包内图片标记，导出后能对回哪台下的。
enum DeviceIssuance {
    static var deviceCode: String {
        let key = "win97-device-code"
        if let saved = UserDefaults.standard.string(forKey: key) { return saved }
        let chars = Array("ABCDEFGHJKLMNPQRSTUVWXYZ23456789")
        let code = String((0..<8).map { _ in chars.randomElement()! })
        UserDefaults.standard.set(code, forKey: key)
        return code
    }
    static var issuanceID: String {
        let account = UserDefaults.standard.string(forKey: "win97-user-account") ?? ""
        return SHA256.hash(data: Data((deviceCode + "|" + account).utf8)).map { String(format: "%02x", $0) }.joined()
    }
    /// 给下载的包打设备标记：加密包先解、打完再加密；失败原样返回不耽误安装。
    /// BIZHIXIA2 新包打完仍封回 BIZHIXIA2（服务器钥匙），不降级成旧加密；
    /// 解密全在本机，下载本身不等这一步。
    static func markDownloaded(_ package: Data) -> Data {
        let serverEncrypted = ZyLoveCrypto.isServerEncrypted(package)
        let encrypted = ZyLoveCrypto.isZyLove(package)
        guard let plain = encrypted ? try? ZyLoveCrypto.decrypt(package) : package else { return package }
        let zip = ZipFoundationAdapter()
        guard let paths = try? zip.listEntries(in: plain) else { return package }
        var entries: [(path: String, data: Data)] = []
        var marked = 0
        for path in paths {
            guard let data = try? zip.readEntry(path, in: plain) else { return package }
            if path.lowercased().hasSuffix(".png"), let out = injectPNG(data) {
                entries.append((path, out)); marked += 1
            } else {
                entries.append((path, data))
            }
        }
        guard marked > 0, let rebuilt = try? zip.rebuild(entries: entries) else { return package }
        if serverEncrypted {
            return (try? ZyLoveCrypto.encryptServer(rebuilt)) ?? package
        }
        return encrypted ? ((try? ZyLoveCrypto.encrypt(rebuilt)) ?? package) : rebuilt
    }
    private static func injectPNG(_ data: Data) -> Data? {
        // PNG 尾巴 IEND 前插入 tEXt 文字块：Win97Issuance = 1.<设备哈希>.<图片哈希>
        let iend: [UInt8] = [0,0,0,0, 0x49,0x45,0x4E,0x44, 0xAE,0x42,0x60,0x82]
        guard data.count > 12, Array(data.suffix(12)) == iend else { return nil }
        let check = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        let text = "Win97Issuance\0" + "1.\(issuanceID).\(check)"
        var chunk = Data()
        let len = UInt32(text.utf8.count)
        chunk.append(contentsOf: [UInt8(len >> 24), UInt8(len >> 16 & 0xff), UInt8(len >> 8 & 0xff), UInt8(len & 0xff)])
        let typeAndText = Data("tEXt".utf8) + Data(text.utf8)
        chunk.append(typeAndText)
        let crc = crc32(typeAndText)
        chunk.append(contentsOf: [UInt8(crc >> 24), UInt8(crc >> 16 & 0xff), UInt8(crc >> 8 & 0xff), UInt8(crc & 0xff)])
        return data.dropLast(12) + chunk + Data(iend)
    }
    private static func crc32(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xFFFF_FFFF
        for byte in data {
            crc ^= UInt32(byte)
            for _ in 0..<8 { crc = (crc >> 1) ^ (0xEDB8_8320 & (0 &- (crc & 1))) }
        }
        return crc ^ 0xFFFF_FFFF
    }
}


/// 用户登入二级页：管理页点开，能登录能注册，绑设备编号。
struct UserLoginView: View {
    @State private var nick = ""
    @State private var account = ""
    @State private var password = ""
    @State private var message = ""
    @State private var messageIsError = false
    @State private var accountError = false
    @State private var passwordError = false
    @State private var shake = 0
    @State private var accountFocus = 0
    @State private var passwordFocus = 0
    @State private var passwordBlur = 0
    @AppStorage("win97-user-nick") private var userNick = ""
    @State private var busy = false

    var body: some View {
        ScrollView {
            VStack(spacing: 18) {
                AuthHeader(systemImage: "person.crop.circle.fill",
                           title: userNick.isEmpty ? "欢迎回来" : "你好，\(userNick)",
                           subtitle: userNick.isEmpty
                               ? "注册或登录后就能下载壁纸，登录状态存在本机。"
                               : "已经登录，可以去目录下载壁纸了。")
                    .staggerAppear(index: 0)
                    .onAppear {
                        if account.isEmpty, password.isEmpty {
                            if let saved = LoginKeychain.load(service: LoginKeychain.userService) {
                                account = saved.account
                                password = saved.password
                            } else if let old = UserDefaults.standard.string(forKey: "win97-user-account") {
                                account = old
                            }
                        }
                    }

                if userNick.isEmpty {
                    VStack(spacing: 14) {
                        FloatingLabelField(title: "昵称（注册时填）",
                                           systemImage: "person.fill",
                                           text: $nick,
                                           contentType: .nickname,
                                           autocapitalization: .words,
                                           submitLabel: .next,
                                           onSubmit: { accountFocus += 1 })
                        FloatingLabelField(title: "账号（手机号或邮箱）",
                                           systemImage: "at",
                                           text: $account,
                                           contentType: .username,
                                           autocorrectionDisabled: true,
                                           isError: accountError,
                                           shakeTrigger: shake,
                                           focusTrigger: accountFocus,
                                           submitLabel: .next,
                                           onSubmit: { passwordFocus += 1 })
                        FloatingLabelField(title: "密码",
                                           systemImage: "lock.fill",
                                           text: $password, secure: true,
                                           contentType: .password,
                                           autocorrectionDisabled: true,
                                           isError: passwordError,
                                           shakeTrigger: shake,
                                           focusTrigger: passwordFocus,
                                           blurTrigger: passwordBlur,
                                           submitLabel: .done,
                                           onSubmit: { passwordBlur += 1 })
                        passwordHint
                        HStack(spacing: 10) {
                            Button {
                                Task { await auth(register: true) }
                            } label: {
                                HStack(spacing: 6) {
                                    if busy { ProgressView().tint(.white).controlSize(.small) }
                                    Text(busy ? "正在处理…" : "注册")
                                }
                                .font(.headline).foregroundStyle(.white)
                                .frame(maxWidth: .infinity).padding(.vertical, 15)
                                .background(ThemeManager.shared.accentGradient, in: Capsule())
                                .shadow(color: ThemeManager.shared.accentColor.opacity(0.3), radius: 10, y: 5)
                                .opacity(busy ? 0.6 : 1)
                            }
                            .buttonStyle(PolishPressStyle())
                            .disabled(busy)
                            Button {
                                Task { await auth(register: false) }
                            } label: {
                                Text("登录")
                                    .font(.headline).foregroundStyle(.white)
                                    .frame(maxWidth: .infinity).padding(.vertical, 15)
                                    .background(.white.opacity(0.08), in: Capsule())
                                    .overlay(Capsule().stroke(.white.opacity(0.16), lineWidth: 1))
                                    .opacity(busy ? 0.6 : 1)
                            }
                            .buttonStyle(PolishPressStyle())
                            .disabled(busy)
                        }
                        Text("昵称注册时填，登录不用填。")
                            .font(.caption).foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .padding(18)
                    .polishCard(cornerRadius: 20)
                    .staggerAppear(index: 1)
                } else {
                    VStack(spacing: 14) {
                        HStack(spacing: 10) {
                            Image(systemName: "checkmark.circle.fill")
                                .font(.system(size: 22))
                                .foregroundStyle(.green)
                            Text("已登录：\(userNick)").font(.headline)
                            Spacer(minLength: 0)
                        }
                        Button(role: .destructive) {
                            // 只清用户这边的令牌/包钥匙，管理还登着别全清。
                            CatalogAuth.clearServerKey(
                                account: LoginKeychain.load(service: LoginKeychain.userService)?.account
                                    ?? UserDefaults.standard.string(forKey: "win97-user-account") ?? "")
                            withAnimation(.spring(response: 0.42, dampingFraction: 0.8)) {
                                userNick = ""
                                message = ""
                            }
                        } label: {
                            Text("退出登录")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.red)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 13)
                                .background(Color.red.opacity(0.10), in: Capsule())
                                .overlay(Capsule().stroke(Color.red.opacity(0.35), lineWidth: 1))
                        }
                        .buttonStyle(PolishPressStyle())
                    }
                    .padding(18)
                    .polishCard(cornerRadius: 20)
                    .staggerAppear(index: 1)
                }

                if !message.isEmpty {
                    AuthMessageHint(text: message, isError: messageIsError)
                        .transition(.move(edge: .top).combined(with: .opacity))
                }
            }
            .frame(maxWidth: 460)
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 20)
            .padding(.vertical, 24)
        }
        .background(AppBackgroundView())
        .navigationTitle("用户登入")
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: account) { _, _ in clearMessage() }
        .onChange(of: password) { _, _ in clearMessage() }
        .onChange(of: nick) { _, _ in clearMessage() }
    }

    /// 密码格下边的小提示：没填说要几位，填了实时数还差几位，够了打勾。
    private var passwordHint: some View {
        HStack(spacing: 6) {
            if password.count >= 6 {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                Text("密码长度够了。").foregroundStyle(.green)
            } else if password.isEmpty {
                Image(systemName: "info.circle")
                    .foregroundStyle(.secondary)
                Text("密码至少 6 位。").foregroundStyle(.secondary)
            } else {
                Image(systemName: "exclamationmark.circle.fill")
                    .foregroundStyle(.orange)
                Text("还差 \(6 - password.count) 位。").foregroundStyle(.orange)
            }
            Spacer(minLength: 0)
        }
        .font(.caption.weight(.medium))
        .animation(.easeInOut(duration: 0.2), value: password.count)
    }

    private func clearMessage() {
        // 成功提示不随改字消失（登录成功后清密码也会触发这里）。
        guard accountError || passwordError || messageIsError else { return }
        withAnimation(.easeOut(duration: 0.2)) {
            accountError = false
            passwordError = false
            message = ""
        }
    }

    private func showMessage(_ text: String, shakeFields: Bool) {
        authErrorHaptic()
        withAnimation(.spring(response: 0.42, dampingFraction: 0.8)) {
            message = text
            messageIsError = true
            if shakeFields { shake += 1 }
        }
    }

    private func auth(register: Bool) async {
        accountError = account.trimmingCharacters(in: .whitespaces).isEmpty
        passwordError = password.count < 6
        if accountError || passwordError {
            showMessage(accountError ? "先填账号。" : "密码至少 6 位。", shakeFields: true)
            return
        }
        busy = true
        defer { busy = false }
        let hosts = MirrorConfig.api
        var lastError: Error?
        for host in hosts {
            let url = URL(string: host + "/" + (register ? "register" : "login"))!
            var req = URLRequest(url: url)
            req.httpMethod = "POST"
            req.timeoutInterval = 20
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try? JSONSerialization.data(withJSONObject: [
                "account": account, "password": password,
                "nick": nick, "device": DeviceIssuance.deviceCode])
            do {
                let (data, _) = try await URLSession.shared.data(for: req)
                let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any]
                if (obj?["ok"] as? Int) == 1 {
                    userNick = obj?["nick"] as? String ?? account
                    UserDefaults.standard.set(account, forKey: "win97-user-account")
                    LoginKeychain.save(service: LoginKeychain.userService, account: account, password: password)
                    CatalogAuth.saveServerKey(CatalogAuth.serverKey(from: obj), account: account)
                    CatalogAuth.savePackageKey(CatalogAuth.packageKeyString(from: obj), account: account)
                    Task { await CatalogAuth.refreshPackageKeyIfNeeded() }
                    accountError = false
                    passwordError = false
                    withAnimation(.spring(response: 0.42, dampingFraction: 0.8)) {
                        message = register ? "注册成功。" : "登录成功。"
                        messageIsError = false
                    }
                    PolishHaptic.success()
                    password = ""
                } else {
                    accountError = true
                    passwordError = true
                    showMessage(obj?["msg"] as? String ?? "没成功，再试一次。", shakeFields: true)
                }
                return
            } catch {
                lastError = error
            }
        }
        _ = lastError
        showMessage("连不上服务器，检查网络再试。", shakeFields: false)
    }
}
