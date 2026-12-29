import SwiftUI

/// 管理员验证：输入 App 内置的管理员账号密码、或主人发的 6 位验证码，
/// 通过后才能进导出流程；验证码登入是临时身份，不用钥匙。
/// 改用 App 自己的账号体系（AccountStore），不再调用系统面容 / 锁屏
/// 密码——之前用 LAContext 的 .deviceOwnerAuthentication 会先弹
/// “为壁纸匣输入 iPhone 密码”，用户以为要输手机锁屏密码；现在
/// 只认 AccountView 里预置的那一个管理员账号。
struct AdminLoginView: View {
    var onUnlock: () -> Void
    @EnvironmentObject private var store: AccountStore
    @State private var username = AccountStore.ownerUsername
    @State private var password = ""
    @State private var error: String?
    @State private var code = ""
    @State private var codeError: String?

    var body: some View {
        VStack(spacing: 24) {
            Image(systemName: "lock.shield")
                .font(.system(size: 48))
                .foregroundStyle(.tint)
            Text("管理员登录")
                .font(.title2.weight(.semibold))
            VStack(spacing: 12) {
                TextField("账号", text: $username)
                    .textContentType(.username)
                    .textFieldStyle(.roundedBorder)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                SecureField("密码", text: $password)
                    .textContentType(.password)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(login)
            }
            if let error {
                Text(error)
                    .font(.footnote)
                    .foregroundStyle(.red)
                    .multilineTextAlignment(.center)
            }
            Button {
                login()
            } label: {
                Label("管理员登录", systemImage: "person.badge.key")
                    .padding(.horizontal, 24)
                    .padding(.vertical, 10)
            }
            .buttonStyle(.borderedProminent)
            .disabled(username.isEmpty || password.isEmpty)
            Divider()
            // 用验证码登入：十分钟有效，用一次作废；登进来是临时身份，不用钥匙。
            VStack(alignment: .leading, spacing: 8) {
                Text("用验证码登入").font(.subheadline).bold()
                Text("十分钟有效，用一次作废。")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                TextField("6 位验证码", text: $code)
                    .textFieldStyle(.roundedBorder)
                    .keyboardType(.numberPad)
                if let codeError {
                    Text(codeError)
                        .font(.footnote)
                        .foregroundStyle(.red)
                }
                Button("用验证码登入") {
                    loginWithCode()
                }
                .buttonStyle(.borderedProminent)
                .disabled(code.count != 6)
            }
            Spacer(minLength: 0)
        }
        .padding(32)
        .onAppear {
            if password.isEmpty,
               let saved = LoginKeychain.load(service: LoginKeychain.adminService) {
                username = saved.account
                password = saved.password
            }
        }
    }

    private func login() {
        if let message = store.login(username: username, password: password) {
            error = message
        } else {
            error = nil
            onUnlock()
        }
    }

    private func loginWithCode() {
        if let message = store.loginWithCode(code) {
            codeError = message
        } else {
            codeError = nil
            onUnlock()
        }
    }
}
