// ZyLoveCrypto.swift
// 干净重写：加密包加解密。
// BIZHIXIA2（build67 起目录新包）：钥匙不在 App 里，香港服务器按注册
// 账号发，登入拿钥匙存钥匙串，解密时现取；没登入/没钥匙解不开。
// ZYLOVEv1/WALLIVE1（旧包、本地库存储）：照样认、照样解，过渡不锁死
// 已下载的旧包和本地导入。本地新写仍写 v1（只存本机，不对外分发）。
// 本文件不含任何广告 SDK、不含任何解锁/验证逻辑、不含 exploit 代码。

import CryptoKit
import Foundation

/// ZYLOVEv1 包格式：
///   头 32 字节 = "ZYLOVEv1"(8) + 16 字节随机值 + 8 字节大端明文长度，
///   全部 32 字节头用作 AES-GCM 的 AAD；
///   32 字节起 = SealedBox(combined) = nonce(12) + 密文 + tag(16)。
/// 旧版包头也认（解密时两个魔数都接受），新包一律写 ZYLOVEv1。
public enum ZyLoveCrypto {

    // 格式常量：二进制内置的固定密钥材料。
    // 注意：这是加密包格式的公开常量，不是用户凭证。
    private static let materialA = Data([
        0x54, 0x97, 0xd1, 0x4e, 0x72, 0x0f, 0xaa, 0xa3,
        0xeb, 0x13, 0x69, 0x9f, 0x11, 0x1f, 0x4e, 0x12,
        0xf9, 0xbb, 0x67, 0x59, 0xb5, 0xce, 0x0a, 0xc5,
        0x6d, 0xfd, 0x9e, 0xbd, 0x28, 0xdc, 0xef, 0xc8,
    ])
    private static let materialB = Data([
        0x6a, 0x06, 0xf3, 0xe1, 0x01, 0x37, 0xa0, 0x09,
        0x5b, 0x49, 0xfe, 0x52, 0x1a, 0x1b, 0x64, 0xdd,
        0x74, 0xb4, 0xb3, 0x3b, 0xf5, 0xdc, 0xe4, 0x21,
        0xfd, 0xcf, 0xda, 0xc1, 0x9b, 0x3b, 0x9e, 0x82,
    ])
    private static let saltC = Data([
        0xff, 0x9f, 0xbc, 0xe3, 0xf8, 0xd8, 0xae, 0x22,
        0x1b, 0x6e, 0x16, 0x10, 0x63, 0xec, 0xd0, 0x2f,
    ])
    // 钥匙派生参数：改了这个字符串，钥匙就变了，旧包全解不开，所以保持原值不动。
    private static let info = Data("Wallive-offline-v1".utf8)

    /// 派生密钥：HKDF-SHA256(IKM = A‖B, salt = C, info 见上，L = 32)。
    public static var derivedKey: SymmetricKey {
        let inputKeyMaterial = SymmetricKey(data: materialA + materialB)
        return HKDF<SHA256>.deriveKey(
            inputKeyMaterial: inputKeyMaterial,
            salt: saltC,
            info: info,
            outputByteCount: 32
        )
    }

    public enum Error: Swift.Error {
        case badMagic
        case tooShort
        case lengthMismatch
        /// v2 包但本机没有服务器发的钥匙（没登入/钥匙被清）：解不开，
        /// 调用方提示先注册/登录，不要当坏包删。
        case noServerKey
    }

    /// 本地包头魔数（旧目录包 + 本地库存储）。
    private static let newMagic = Data("ZYLOVEv1".utf8)
    /// 更旧的包头魔数：只用来认旧包。
    private static let legacyMagic = Data("WALLIVE1".utf8)
    /// 服务器钥匙包头魔数 BIZHIXIA2（build67 起目录 213 张全换这种，
    /// 包名仍 .tendies 不变；格式与服务器 reencrypt 脚本一致）：
    /// 头 36 字节 = 魔数 9 + keyVersion 2 字节大端 + flags 1 字节
    /// + salt 16 字节 + 明文长度 8 字节大端，整头作 AAD；
    /// 其后 nonce 12 + AES-256-GCM 密文 + tag 16。
    /// 每包钥匙 = HKDF-SHA256(主钥匙, salt, info="BIZHIXIA2-key-v2")，
    /// 主钥匙服务器按注册账号发（decryptKey，hex 32 字节），App 不内置。
    /// 解密全在本机做，下载时不整包试解、不等服务器，不拖慢下载。
    private static let serverHeaderSize = 36

    /// 是不是服务器钥匙包（魔数读服务器配置，默认 BIZHIXIA2）。
    public static func isServerEncrypted(_ data: Data) -> Bool {
        let magic = Data(MirrorConfig.keyRule.magic.utf8)
        return data.prefix(magic.count) == magic
    }

    /// 主钥匙 + salt 派生每包钥匙（info 读服务器配置钥匙规则）。
    private static func serverPackageKey(master: Data, salt: Data) -> SymmetricKey {
        HKDF<SHA256>.deriveKey(
            inputKeyMaterial: SymmetricKey(data: master),
            salt: salt,
            info: Data(MirrorConfig.keyRule.info.utf8),
            outputByteCount: 32)
    }

    /// 解密加密包 -> 明文 ZIP（BIZHIXIA2 用服务器钥匙，旧包用本地钥匙）。
    public static func decrypt(_ package: Data) throws -> Data {
        if isServerEncrypted(package) {
            guard package.count >= serverHeaderSize + 12 + 16 else { throw Error.tooShort }
            guard let master = CatalogAuth.currentPackageKey() else {
                throw Error.noServerKey
            }
            let header = package.prefix(serverHeaderSize)
            let salt = header.dropFirst(12).prefix(16)
            let body = package.dropFirst(serverHeaderSize)
            let sealedBox = try AES.GCM.SealedBox(combined: body)
            let plaintext = try AES.GCM.open(
                sealedBox,
                using: serverPackageKey(master: master, salt: Data(salt)),
                authenticating: header)
            let expectedLength = header.dropFirst(28).withUnsafeBytes {
                $0.load(as: UInt64.self).bigEndian
            }
            guard plaintext.count == expectedLength else { throw Error.lengthMismatch }
            return plaintext
        }
        guard package.count >= 32 + 12 + 16 else { throw Error.tooShort }
        let magic = package.prefix(8)
        guard magic == newMagic || magic == legacyMagic else { throw Error.badMagic }
        let header = package.prefix(32)
        let body = package.dropFirst(32)
        let sealedBox = try AES.GCM.SealedBox(combined: body)
        let plaintext = try AES.GCM.open(sealedBox, using: derivedKey, authenticating: header)
        let expectedLength = header.dropFirst(24).withUnsafeBytes { $0.load(as: UInt64.self).bigEndian }
        guard plaintext.count == expectedLength else { throw Error.lengthMismatch }
        return plaintext
    }

    /// 用服务器钥匙加密成 BIZHIXIA2 包（下载打标记后重封用，格式同服务器）。
    /// 没钥匙抛 noServerKey，绝不退回本地钥匙把新包降级成旧加密。
    public static func encryptServer(_ plaintext: Data) throws -> Data {
        guard let master = CatalogAuth.currentPackageKey() else {
            throw Error.noServerKey
        }
        var header = Data(MirrorConfig.keyRule.magic.utf8)
        var version = UInt16(MirrorConfig.keyRule.keyVersion).bigEndian
        header.append(Data(bytes: &version, count: 2))
        header.append(0) // flags
        let salt = Data((0..<16).map { _ in UInt8.random(in: 0...255) })
        header.append(salt)
        var length = UInt64(plaintext.count).bigEndian
        header.append(Data(bytes: &length, count: 8))
        let sealedBox = try AES.GCM.seal(
            plaintext,
            using: serverPackageKey(master: master, salt: salt),
            authenticating: header)
        return header + sealedBox.combined!
    }

    /// 加密明文 ZIP -> ZYLOVEv1 包（与原包长度结构一致：32 + 12 + 明文 + 16）。
    public static func encrypt(_ plaintext: Data) throws -> Data {
        var header = Data("ZYLOVEv1".utf8)
        header.append(Data((0..<16).map { _ in UInt8.random(in: 0...255) }))
        var length = UInt64(plaintext.count).bigEndian
        header.append(Data(bytes: &length, count: 8))
        let sealedBox = try AES.GCM.seal(plaintext, using: derivedKey, authenticating: header)
        // SealedBox.combined = nonce(12) + 密文 + tag(16)。
        return header + sealedBox.combined!
    }

    /// 快速判断：是否为加密包（只看魔数，不解密；v2/v1/旧包头都算）。
    public static func isZyLove(_ data: Data) -> Bool {
        if data.prefix(9) == serverMagic { return true }
        let magic = data.prefix(8)
        return magic == newMagic || magic == legacyMagic
    }
}
