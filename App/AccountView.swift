// AccountView.swift
// 管理员登入页：账号密码提前写在 App 里，只有这一个账号能登入，没有注册入口。
// 别人不用登入、直接进目录；登入入口只在目录页右上角人头按钮里。
// 密码不写原文，只写加密后的结果；别人拿不到密码就登不上。
// GitHub token 只存本机钥匙串（改目录仓库时用）。
// 注意：App 里的管理员密码只管本机按钮显不显；真正把改动推到目录仓库，
// 靠的是 GitHub token（只有用户有），别人就算登上了这台手机的界面也推不动。

import SwiftUI
import CryptoKit
import Security
import UniformTypeIdentifiers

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
    /// 临时密码有没有设好（给界面显示用）。
    static var hasTempPassword: Bool { tempPassword != nil && !tempPassword!.isEmpty }

    private let currentKey = "zylove-current-user"
    /// 老键名：第一次读新键名没东西时，从老键名搬过来，搬完清掉老键名。
    private let legacyCurrentKey = "wallive-current-user"

    init() {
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
            UserDefaults.standard.set(name, forKey: currentKey)
            return nil
        }
        // 临时密码：密码对上就放行，登进去这一刻密码就作废（只用一次）；
        // 临时登入不存盘，退出软件重进就得重新登。
        if let temp = Self.tempPassword, !temp.isEmpty, password == temp {
            Self.tempPassword = nil
            currentUser = "临时"
            isTempSession = true
            UserDefaults.standard.removeObject(forKey: currentKey)
            return nil
        }
        return "账号或密码不对。"
    }

    func logout() {
        currentUser = nil
        isTempSession = false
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

/// 登入表单：只认提前写好的那一个账号，没有注册、找回入口。
private struct LoginPage: View {
    @ObservedObject var store: AccountStore
    @State private var username = ""
    @State private var password = ""
    @State private var error = ""
    @State private var code = ""
    @State private var codeError = ""
    @State private var regNick = ""
    @State private var regAccount = ""
    @State private var regPassword = ""
    @State private var regMessage = ""
    @AppStorage("win97-user-nick") private var userNick = ""

    var body: some View {
        VStack(spacing: 16) {
            VStack(spacing: 4) {
                Text("换一张壁纸，换一个心情")
                    .font(.title3).bold()
                Text("你好我好大家好")
                    .font(.subheadline).foregroundStyle(.secondary)
            }
            .padding(.bottom, 8)
            TextField("账号", text: $username)
                .textFieldStyle(.roundedBorder)
                .textInputAutocapitalization(.never)
                .textContentType(.username)
            SecureField("密码", text: $password)
                .textFieldStyle(.roundedBorder)
                .textContentType(.password)
            if !error.isEmpty { Text(error).foregroundStyle(.red).font(.caption) }
            Button("登入") {
                if let message = store.login(username: username, password: password) {
                    error = message
                }
            }
            .buttonStyle(.borderedProminent)
            .disabled(username.isEmpty || password.isEmpty)
            Divider()
            // 用验证码登入：十分钟有效，用一次作废；登进来是临时身份，看不到钥匙、改不了目录。
            VStack(alignment: .leading, spacing: 8) {
                Text("用验证码登入").font(.subheadline).bold()
                Text("十分钟有效，用一次作废。")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                TextField("6 位验证码", text: $code)
                    .textFieldStyle(.roundedBorder)
                    .keyboardType(.numberPad)
                if !codeError.isEmpty { Text(codeError).foregroundStyle(.red).font(.caption) }
                Button("用验证码登入") {
                    if let message = store.loginWithCode(code) {
                        codeError = message
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(code.count != 6)
            }
            Spacer()
        }
        .padding()
        .navigationTitle("登入")
        .navigationBarTitleDisplayMode(.inline)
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
        VStack(alignment: .leading, spacing: 16) {
            Text("你好，\(user)").font(.title2).bold()
            if store.isTempSession {
                Text("临时登入").font(.subheadline)
                    .padding(.horizontal, 10).padding(.vertical, 4)
                    .background(.orange).foregroundStyle(.white)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                Text("临时登入只能用导出壁纸，看不到仓库钥匙，也改不了目录；退出登入或退出软件就失效。")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text("管理员").font(.subheadline)
                    .padding(.horizontal, 10).padding(.vertical, 4)
                    .background(.red).foregroundStyle(.white)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                Text("登入后目录卡片上会出现改置顶、删除的按钮，还有增加壁纸的入口，只有你能看到、只有你能改；别人不用登入、直接进目录。")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Divider()
            if store.isTempSession {
                // 临时登入：不显示仓库钥匙。
            } else {
                // 临时密码（只有主人能设）：给朋友用一次，登进去就作废；
                // 只放内存不存手机，退出软件也没了；只有主人的密码能一直用。
                VStack(alignment: .leading, spacing: 8) {
                    Text("临时密码（给朋友用一次）").font(.subheadline).bold()
                    Text("设一个密码告诉朋友，他登进去导出壁纸；登进去那一刻密码就作废，再登就得重新设。密码只放内存不存手机，退出软件也没了。")
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    SecureField("设一个临时密码", text: $tempPasswordInput)
                        .textFieldStyle(.roundedBorder)
                        .textInputAutocapitalization(.never)
                        .textContentType(.none)
                    HStack {
                        Button("设置临时密码") {
                            AccountStore.setTempPassword(tempPasswordInput)
                            tempPasswordInput = ""
                            tempNote = AccountStore.hasTempPassword ? "临时密码已设置（用一次就失效，退出软件也失效）。" : "临时密码已清除。"
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(tempPasswordInput.isEmpty)
                        if AccountStore.hasTempPassword {
                            Button("清除", role: .destructive) {
                                AccountStore.clearTempPassword()
                                tempNote = "临时密码已清除。"
                            }
                            .buttonStyle(.bordered)
                        }
                    }
                    if !tempNote.isEmpty { Text(tempNote).font(.caption).foregroundStyle(.secondary) }
                    Text(AccountStore.hasTempPassword ? "临时密码状态：已设置" : "临时密码状态：未设置")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Divider()
                // 给朋友生成验证码（只有主人能看到）：点一下算出当前窗口的 6 位数，
                // 告诉朋友，他在他手机上输进去就能登入导出壁纸；5 分钟内有效，用一次就作废。
                // 钥匙本身不显示、不写盘、不写日志。
                VStack(alignment: .leading, spacing: 8) {
                    Text("给朋友生成验证码").font(.subheadline).bold()
                    Text("点一下生成一个 6 位验证码，告诉朋友，他在他手机上输进去就能登入导出壁纸。5 分钟内有效，用一次就作废。")
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Button("生成验证码") {
                        generatedCode = AccountStore.currentCode()
                        codeCopied = false
                    }
                    .buttonStyle(.borderedProminent)
                    if !generatedCode.isEmpty {
                        HStack(spacing: 12) {
                            Text(generatedCode)
                                .font(.system(size: 36, weight: .bold, design: .monospaced))
                            Button(codeCopied ? "已复制" : "一键复制") {
                                UIPasteboard.general.string = generatedCode
                                codeCopied = true
                            }
                            .buttonStyle(.bordered)
                        }
                        Text("5 分钟内有效，用一次就作废。")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                Divider()
                // 导入壁纸包（批量）：挪到管理员页里，只有主人能进（2026-12-16 用户定）。
                VStack(alignment: .leading, spacing: 8) {
                    Text("导入壁纸包").font(.subheadline).bold()
                    Text("选一个 ZIP，一次导入很多张壁纸包进目录。")
                        .font(.caption).foregroundStyle(.secondary)
                    Button("导入壁纸包") { showBatchImport = true }
                        .buttonStyle(.borderedProminent)
                }
                Divider()
                // 读发行标记：选个壁纸包，读图片里藏的发行编号。
                VStack(alignment: .leading, spacing: 8) {
                    Text("读发行标记").font(.subheadline).bold()
                    Text("选一个壁纸包，读它图片里藏的发行编号，对回是哪张原创。")
                        .font(.caption).foregroundStyle(.secondary)
                    Button("选壁纸包读编号") { showIssuancePicker = true }
                        .buttonStyle(.bordered)
                    if !issuanceResult.isEmpty {
                        Text(issuanceResult).font(.caption).textSelection(.enabled)
                    }
                }
                Divider()
                VStack(alignment: .leading, spacing: 8) {
                    Text("GitHub 钥匙（改目录仓库时用）").font(.subheadline).bold()
                    Text("去 GitHub 拿：Settings → Developer settings → Personal access tokens → Fine-grained，只勾 win97-catalog、Contents 选 Read and write，生成后贴进来，填一次就行，只存这台手机的钥匙串里。")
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
                        .buttonStyle(.borderedProminent)
                        .disabled(token.isEmpty)
                        if tokenSaved {
                            Button("清除钥匙", role: .destructive) {
                                store.clearToken()
                                tokenSaved = false
                                tokenNote = "钥匙已清除。"
                            }
                            .buttonStyle(.bordered)
                        }
                    }
                    if !tokenNote.isEmpty { Text(tokenNote).font(.caption).foregroundStyle(.secondary) }
                    Text(tokenSaved ? "钥匙状态：已保存" : "钥匙状态：未保存")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Button("退出登入", role: .destructive) { store.logout() }
                .buttonStyle(.bordered)
            Spacer()
        }
        .padding()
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
        SHA256.hash(data: Data(deviceCode.utf8)).map { String(format: "%02x", $0) }.joined()
    }
    /// 给下载的包打设备标记：加密包先解、打完再加密；失败原样返回不耽误安装。
    static func markDownloaded(_ package: Data) -> Data {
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
    @AppStorage("win97-user-nick") private var userNick = ""
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if userNick.isEmpty {
                TextField("昵称（注册时填）", text: $nick).textFieldStyle(.roundedBorder)
                TextField("账号（手机号或邮箱）", text: $account)
                    .textFieldStyle(.roundedBorder).textInputAutocapitalization(.never)
                SecureField("密码（至少 6 位）", text: $password).textFieldStyle(.roundedBorder)
                HStack {
                    Button("注册") { Task { await auth(register: true) } }
                        .buttonStyle(.borderedProminent)
                        .disabled(account.isEmpty || password.count < 6)
                    Button("登录") { Task { await auth(register: false) } }
                        .buttonStyle(.bordered)
                        .disabled(account.isEmpty || password.count < 6)
                }
            } else {
                Text("已登录：\(userNick)").font(.headline)
                Button("退出登录", role: .destructive) { userNick = "" }
                    .buttonStyle(.bordered)
            }
            if !message.isEmpty { Text(message).font(.caption).foregroundStyle(.secondary) }
            Spacer()
        }
        .padding()
        .navigationTitle("用户登入")
        .navigationBarTitleDisplayMode(.inline)
    }
    private func auth(register: Bool) async {
        let url = URL(string: "https://win97-submit.zy5226858.workers.dev/" + (register ? "register" : "login"))!
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try? JSONSerialization.data(withJSONObject: [
            "account": account, "password": password,
            "nick": nick, "device": DeviceIssuance.deviceCode])
        do {
            let (data, _) = try await URLSession.shared.data(for: req)
            let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any]
            if (obj?["ok"] as? Int) == 1 {
                userNick = obj?["nick"] as? String ?? account
                message = register ? "注册成功。" : "登录成功。"
                password = ""
            } else {
                message = obj?["msg"] as? String ?? "没成功，再试一次。"
            }
        } catch {
            message = "连不上服务器，检查网络再试。"
        }
    }
}
