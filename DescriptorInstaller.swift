// DescriptorInstaller.swift
// 描述符安装的第一段（本地可做，不需要特权）：校验并暂存描述符包。
// 第二段（真正写盘）走 AirliftInstaller，不再经过已删除的手写 lockdownd/AFC。
//
// 顺带修了一个老问题：ZYLOVEv1 加密包以前是拿原包（还是加密的）去解条目，
// 解出来是错的；现在先解密成标准 zip 再暂存。
// 本文件不含广告 SDK、不含解锁逻辑、不含 exploit 代码。

import Foundation

/// 描述符安装器：本地暂存。
public struct DescriptorInstaller {

    public enum Error: Swift.Error {
        case invalidPackage
    }

    private let zip: ZipEditing

    public init(zip: ZipEditing) {
        self.zip = zip
    }

    /// 校验并暂存描述符包，返回暂存目录与描述符 UUID。
    /// 暂存目录可直接交给 AirliftInstaller 写盘。
    public func stage(_ packageData: Data) throws -> (stageDirectory: URL, descriptorUUID: String) {
        let info = try TendiesPackage.inspect(packageData, zip: zip)
        // ZYLOVEv1 包先解密，否则后面解出来的条目全是错的。
        let plainData: Data
        if ZyLoveCrypto.isZyLove(packageData) {
            plainData = try ZyLoveCrypto.decrypt(packageData)
        } else {
            plainData = packageData
        }
        let stage = FileManager.default.temporaryDirectory
            .appendingPathComponent("win97-stage-\(info.descriptorUUID)")
        try? FileManager.default.removeItem(at: stage)
        try FileManager.default.createDirectory(at: stage, withIntermediateDirectories: true)
        // 把包内条目原样解到暂存目录（zip 层由 ZipEditing 提供）。
        let entries = try zip.listEntries(in: plainData)
        // 防撞名：一条文件条目同时是别的条目的父目录时（如 assets 文件
        // 条目 + assets/图片），写文件会撞上已建好的目录直接报错，
        // 这种条目跳过；重复路径也只写一次。
        let fileEntries = entries.filter { !$0.hasSuffix("/") }
        var written = Set<String>()
        for path in fileEntries {
            if fileEntries.contains(where: { $0.hasPrefix(path + "/") }) { continue }
            guard written.insert(path).inserted else { continue }
            let data = try zip.readEntry(path, in: plainData)
            let dest = stage.appendingPathComponent(path)
            try FileManager.default.createDirectory(
                at: dest.deletingLastPathComponent(), withIntermediateDirectories: true
            )
            try data.write(to: dest)
        }
        normalizeContainerPrefix(stage: stage, descriptorUUID: info.descriptorUUID)
        return (stage, info.descriptorUUID)
    }

    /// 目录下载的原生包是整容器拷贝形态：条目挂着
    /// 「<机型>/Container/Library/Application Support/PRBPosterExtensionDataStore/<代际>/Extensions/com.apple.MercuryPoster/descriptors/<UUID>/…」
    /// 前缀，描述符不在包根。手动导入的原生包是 descriptors/<UUID> 在根，
    /// 备料/隧道都按根形态找。根形态没有时，把容器前缀里 descriptors
    /// 下的全部描述符目录（18pro 有 colorA–D 四个）原样拷到暂存根
    /// descriptors/ 下，归一成手动导入形态，后面走同一条原样直写路：
    /// 不改 UUID、不改身份文件。找不到就什么都不做，照旧报错（真坏包）。
    private func normalizeContainerPrefix(stage: URL, descriptorUUID: String) {
        let fm = FileManager.default
        let rootDescriptors = stage.appendingPathComponent("descriptors")
        var isDir: ObjCBool = false
        if fm.fileExists(atPath: rootDescriptors.appendingPathComponent(descriptorUUID).path,
                         isDirectory: &isDir), isDir.boolValue {
            return
        }
        // 在暂存树里找 descriptors/<descriptorUUID> 目录（跳过 __MACOSX 影子）。
        guard let enumerator = fm.enumerator(
            at: stage, includingPropertiesForKeys: [.isDirectoryKey]) else { return }
        var nestedParent: URL?
        for case let url as URL in enumerator {
            let parts = url.pathComponents
            if parts.contains("__MACOSX") { continue }
            guard url.lastPathComponent == descriptorUUID,
                  parts.count >= 2, parts[parts.count - 2] == "descriptors",
                  (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true
            else { continue }
            nestedParent = url.deletingLastPathComponent()
            break
        }
        guard let nestedParent,
              let siblings = try? fm.contentsOfDirectory(
                at: nestedParent, includingPropertiesForKeys: [.isDirectoryKey])
        else { return }
        try? fm.createDirectory(at: rootDescriptors, withIntermediateDirectories: true)
        for sibling in siblings
        where UUID(uuidString: sibling.lastPathComponent) != nil
            && (try? sibling.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true {
            let dest = rootDescriptors.appendingPathComponent(sibling.lastPathComponent)
            if !fm.fileExists(atPath: dest.path) {
                try? fm.copyItem(at: sibling, to: dest)
            }
        }
    }
}
