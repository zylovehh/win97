// TendiesPackage.swift
// 干净重写：.tendies 包的检查与描述符结构校验。
// 包结构（已验证）：标准 PosterBoard 描述符包，顶层为
//   descriptors/<UUID>/versions/1/contents/<名>.wallpaper/
// 内含 Background / Floating / Foreground 三个 .ca + Wallpaper.plist。
// 本文件不含广告 SDK、不含解锁逻辑、不含 exploit 代码。
//
// 说明：iOS 没有内置 zip 读写，zip 层由 ZipEditing 协议抽象，
// 接入时用 ZIPFoundation 或 SSZipArchive 实现该协议即可。

import Foundation

/// zip 读写抽象（接入方实现；本文件只依赖这个接口，不绑定具体 zip 库）。
public protocol ZipEditing {
    /// 列出包内全部条目路径。
    func listEntries(in archive: Data) throws -> [String]
    /// 读出指定条目的字节。
    func readEntry(_ path: String, in archive: Data) throws -> Data
    /// 返回一个新包：以 entries 为全部内容（用于改名、增删条目后重打）。
    func rebuild(entries: [(path: String, data: Data)]) throws -> Data
}

/// 描述符包的关键信息。
public struct TendiesPackageInfo {
    public let descriptorUUID: String
    public let wallpaperDirectory: String   // contents/<名>.wallpaper
    public let backgroundFile: String?      // 如 7400.WWDC_2022_Background-...ca
    public let floatingFile: String?        // 如 7400.WWDC_2022_Floating-...ca（或 Clownfish_ 前缀版）
    public let foregroundFile: String?
    /// 包里实际有的全部层文件（.ca，相对壁纸目录），清单认不出的也列进来，
    /// 界面拿它兜底展示——不再没头没脑报「无/空壳」。
    public let layerFiles: [String]
    public let hasRenderingConfiguration: Bool
    public let floatingHasClownfishPrefix: Bool
}

/// 包检查器：识别 ZYLOVEv1 / 标准 zip，并校验描述符结构。
public enum TendiesPackage {

    public enum Error: Swift.Error, LocalizedError {
        case notATendiesPackage
        case missingWallpaperDirectory
        case missingWallpaperPlist
        /// 转换产物自检没过，括号里是具体哪儿不对（大白话）。
        case legacySelfCheckFailed(String)

        public var errorDescription: String? {
            switch self {
            case .notATendiesPackage: return "这个包认不出来，不是能装的壁纸包"
            case .missingWallpaperDirectory: return "包里找不到壁纸目录"
            case .missingWallpaperPlist: return "包里找不到壁纸清单"
            case .legacySelfCheckFailed(let reason): return "老包转换自检没过：\(reason)"
            }
        }
    }

    /// 检查一个包（ZYLOVEv1 加密包或标准 zip），返回其描述符信息。
    /// ZYLOVEv1 包会先解密；标准 zip 直接检查。
    public static func inspect(_ data: Data, zip: ZipEditing) throws -> TendiesPackageInfo {
        let plaintext: Data
        if ZyLoveCrypto.isZyLove(data) {
            plaintext = try ZyLoveCrypto.decrypt(data)
        } else {
            plaintext = data
        }
        return try inspectPlaintextZip(plaintext, zip: zip)
    }

    /// 旧格式判断：包是不是 WWDC22 时代的单 wallpaper.ca 布局。
    /// 只看结构，不只看名字——壁纸坊导出的新包名字里也带 WWDC_2022
    /// （<编号>.WWDC_2022-…wallpaper、7400.WWDC_2022_…ca），但结构是
    /// 新的分层 LayeredAnimation，不能算老包。
    /// 老包 = 某个壁纸目录同时满足：
    ///   1. 有单个 wallpaper.ca（里头有 main.caml）；
    ///   2. 没有分层的 Background/Floating/Foreground .ca 目录；
    ///   3. Wallpaper.plist 的 type 不是 LayeredAnimation；
    ///   4. 名字或身份带 WWDC22 痕迹（目录名含 WWDC_2022/WWDC22、
    ///      描述符 UUID 是共用的 09E9B685-…、目录名以 7400. 开头、
    ///      清单 identifier 是 7400）。
    /// iOS 27 读不了这种布局：不转换直接装，不报错但永远不显示。
    /// iOS 26 能直接读，不用转。
    public static func isOldFormat(_ data: Data, zip: ZipEditing) -> Bool {
        let plaintext: Data
        if ZyLoveCrypto.isZyLove(data) {
            guard let d = try? ZyLoveCrypto.decrypt(data) else { return false }
            plaintext = d
        } else {
            plaintext = data
        }
        guard let entries = try? zip.listEntries(in: plaintext) else { return false }
        for plistPath in entries where plistPath.hasSuffix(".wallpaper/Wallpaper.plist") {
            let wallDir = String(plistPath.dropLast("Wallpaper.plist".count))
            let wallName = wallDir.split(separator: "/").last.map(String.init) ?? ""
            // 1. 单个 wallpaper.ca？没有就不是单 ca 老布局。
            guard entries.contains(wallDir + "wallpaper.ca/main.caml") else { continue }
            // 2. 有分层 .ca 目录就不是老包（新结构，名字带 WWDC_2022 也不算）。
            let hasLayeredPlane = entries.contains { path in
                guard path.hasPrefix(wallDir) else { return false }
                let rest = String(path.dropFirst(wallDir.count))
                let first = rest.split(separator: "/").first.map(String.init) ?? ""
                return first.hasSuffix(".ca") && isLayerPlaneDir(first)
            }
            if hasLayeredPlane { continue }
            // 3. 清单 type 是 LayeredAnimation 也不是老包。
            var plistType: String?
            var plistIdentifier: Int?
            if let plistData = try? zip.readEntry(plistPath, in: plaintext) {
                var format = PropertyListSerialization.PropertyListFormat.xml
                if let plist = try? PropertyListSerialization.propertyList(
                    from: plistData, format: &format) as? [String: Any] {
                    if let def = ((plist["assets"] as? [String: Any])?["lockAndHome"]
                        as? [String: Any])?["default"] as? [String: Any] {
                        plistType = def["type"] as? String
                    }
                    plistIdentifier = plist["identifier"] as? Int
                }
            }
            if plistType == "LayeredAnimation" { continue }
            // 描述符 UUID：descriptors/<UUID>/… 里 descriptors 后面那一段。
            var descriptorUUID = ""
            let parts = plistPath.split(separator: "/").map(String.init)
            if let d = parts.firstIndex(of: "descriptors"), d + 1 < parts.count {
                descriptorUUID = parts[d + 1]
            }
            // 4. WWDC 痕迹。
            if wallName.contains("WWDC_2022") || wallName.contains("WWDC22")
                || descriptorUUID == "09E9B685-7456-4856-9C10-47DF26B76C33"
                || wallName.hasPrefix("7400.")
                || plistIdentifier == 7400 {
                return true
            }
        }
        return false
    }

    /// 层目录名是不是 Background / Floating / Foreground 其中一层
    ///（名字里带这三个词其一就算；wallpaper.ca 本身不带，不算）。
    private static func isLayerPlaneDir(_ name: String) -> Bool {
        let lower = name.lowercased()
        return lower.contains("background") || lower.contains("floating")
            || lower.contains("foreground")
    }

    /// 参照做法「真布局重造」：旧格式（WWDC22 布局，单个 wallpaper.ca）转换成
    /// iOS 27 能读的新布局（LayeredAnimation，每层一个 .ca 目录，Clownfish 命名）。
    /// 旧做法只换身份不动布局，iOS 27 写进去了也不显示；这里真的拆层重造：
    ///   1. 从旧 wallpaper.ca 的 main.caml 里按 BACKGROUND / FLOATING / FOREGROUND 切层
    ///      （括号深度扫描找配对闭合标签）；
    ///   2. 每层重写独立 main.caml：根层改名 _BACKGROUND 等，图片引用从
    ///      <contents><CGImage src=…/></contents> 简写成 <contents type="CGImage" src=…/>，
    ///      并把该层引用的 assets 挪进自己的目录，带上 index.xml（按参照模板重新生成）
    ///      与原 assetManifest.caml；
    ///   3. 重写现代 Wallpaper.plist（LayeredAnimation，二进制）与 contents 层 userInfo；
    ///   4. descriptor.identifier 写编号，其余条目原样保留（旧壁纸目录、旧 userInfo 除外）；
    ///   5. versions/<n> 统一改成 versions/1（老包多是 versions/0，装包链补深景
    ///      配置只认 versions/1，留着 0 就补不上、图库黑卡片）；
    ///   6. 根层 style 里的三态属性组（v_sleep/v_lock/v_home）翻译成每层的
    ///      Locked/Unlock/Sleep 状态，基础值先落锁屏态——只切层丢掉这组，
    ///      漂浮层基础位置在画布外、背景几张图叠着不分态，装完不是黑就是错位；
    ///   7. 深景两份配置直接写进产物（渲染配置 + 带首选渲染配置的可配置项，
    ///      覆盖老包那份没有首选渲染配置的），不指望装包链按缺失补。
    /// 描述符 UUID 与编号保持原样；装包链路（rewriteDescriptorIdentity / renameDescriptorContentsToMatch
    /// 等）会在安装时统一二次改号。返回新包数据（明文 zip；调用方再按需加密）。
    public static func convertingOldFormatToNew(_ data: Data, zip: ZipEditing) throws -> Data {
        let plaintext: Data
        if ZyLoveCrypto.isZyLove(data) {
            plaintext = try ZyLoveCrypto.decrypt(data)
        } else {
            plaintext = data
        }
        let entries = try zip.listEntries(in: plaintext)

        // 1. 定位旧壁纸目录：descriptors/<UUID>/versions/1/contents/<名>.wallpaper。
        guard let plistPath = entries.first(where: { $0.hasSuffix(".wallpaper/Wallpaper.plist") }) else {
            throw Error.missingWallpaperPlist
        }
        let parts = plistPath.split(separator: "/").map(String.init)
        guard parts.count >= 6, parts[0] == "descriptors" else {
            throw Error.missingWallpaperDirectory
        }
        // 产物一律 versions/1：老包是 versions/0，装包链（补深景配置、挪
        // userInfo）只认 versions/1，留着 0 深景配置补不上、图库黑卡片。
        let contentsPrefix = normalizedDescriptorVersionPath(
            parts[0..<parts.count - 2].joined(separator: "/"))  // …/versions/1/contents
        let wallOld = parts[0..<parts.count - 1].joined(separator: "/")
        let wallOldName = parts[parts.count - 2]  // <num>.WWDC_2022-<res>.wallpaper

        // 编号与分辨率：7400.WWDC_2022-390w-844h@3x~iphone.wallpaper → 7400 / 390w-844h@3x~iphone。
        guard let resMatch = firstRegexMatch(#"^\d+\.WWDC_2022-(.+)\.wallpaper$"#, in: wallOldName),
              let res = substring(wallOldName, resMatch.range(at: 1)) else {
            throw Error.notATendiesPackage
        }
        let num = String(wallOldName.prefix(while: { $0.isNumber }))
        guard !num.isEmpty else { throw Error.notATendiesPackage }

        // 2. 读旧包关键文件。
        let caOld = wallOld + "/wallpaper.ca"
        guard entries.contains(caOld + "/main.caml"),
              entries.contains(caOld + "/index.xml"),
              entries.contains(caOld + "/assetManifest.caml") else {
            throw Error.notATendiesPackage
        }
        // 文档尺寸取旧目录名的分辨率（参照做法：390w-844h…），解析不到兜底 390×844。
        func docDim(_ unit: String) -> Int? {
            guard let m = firstRegexMatch("(\\d+)\(unit)", in: res) else { return nil }
            return substring(res, m.range(at: 1)).flatMap(Int.init)
        }
        let docWidth = docDim("w") ?? 390
        let docHeight = docDim("h") ?? 844
        let manifest = try zip.readEntry(caOld + "/assetManifest.caml", in: plaintext)
        let mainCamlData = try zip.readEntry(caOld + "/main.caml", in: plaintext)
        guard let mainCaml = String(data: mainCamlData, encoding: .utf8) else {
            throw Error.notATendiesPackage
        }
        let oldPlistData = try zip.readEntry(wallOld + "/Wallpaper.plist", in: plaintext)
        var plistFormat = PropertyListSerialization.PropertyListFormat.xml
        let oldPlist = (try? PropertyListSerialization.propertyList(from: oldPlistData, format: &plistFormat)) as? [String: Any] ?? [:]

        // 3. 切层： BACKGROUND / FLOATING / FOREGROUND。
        var slices: [(plane: String, openTag: String, inner: String)] = []
        let nsCaml = mainCaml as NSString
        for plane in ["BACKGROUND", "FLOATING", "FOREGROUND"] {
            guard let m = firstRegexMatch("<CALayer\\b[^>]*name=\"\(plane)\"[^>]*>", in: mainCaml),
                  let openTag = substring(mainCaml, m.range),
                  let closeEnd = endOfMatchingLayerClose(in: mainCaml, from: m.range.location) else {
                continue
            }
            // 匹配到的那个 </CALayer> 就是区间里最后一个，取它前面的一段当层内 XML。
            let closeRange = nsCaml.range(of: "</CALayer>", options: .backwards,
                                          range: NSRange(location: m.range.location, length: closeEnd - m.range.location))
            guard closeRange.location != NSNotFound else { continue }
            let innerStart = m.range.location + m.range.length
            let inner = nsCaml.substring(with: NSRange(location: innerStart, length: closeRange.location - innerStart))
            slices.append((plane: plane, openTag: openTag, inner: inner))
        }
        guard !slices.isEmpty else { throw Error.notATendiesPackage }
        // 三态属性组：老包没有 states，休眠/锁屏/桌面三态全靠根层 style 里
        // 这组按图层名 + 视图记的 v_sleep/v_lock/v_home。切层时必须带走。
        let propertyGroups = legacyPropertyGroups(in: mainCaml)

        let wallNew = num + ".Clownfish-" + res + ".wallpaper"
        func caDirName(_ plane: String) -> String {
            let cap = plane.prefix(1) + plane.dropFirst().lowercased()  // Background / Floating / Foreground
            return num + ".Clownfish_" + cap + "-" + res + ".ca"
        }

        var out: [(path: String, data: Data)] = []
        var seen = Set<String>()
        func add(_ path: String, _ data: Data) {
            guard !seen.contains(path) else { return }
            seen.insert(path)
            out.append((path: path, data: data))
        }

        // 4. 每层一个 .ca 目录。
        for slice in slices {
            let dir = contentsPrefix + "/" + wallNew + "/" + caDirName(slice.plane)
            let cap = slice.plane.prefix(1) + slice.plane.dropFirst().lowercased()
            let planeGroups = propertyGroups.filter { $0.view == cap }
            var inner = normalizedAssetReferences(rewriteContentsNotation(slice.inner))
            // 基础值先落锁屏态：状态没被系统下发时（图库快照就常这样），
            // 看到的也是锁屏那一帧，不会漂浮层停在画布外、背景叠错图。
            inner = applyingLockedBaseValues(inner, groups: planeGroups)
            // 根层原来靠包外状态切回可见的，拆层后状态没了：根层写死
            // opacity=0 / hidden=1 会一直隐形，归一化成可见。
            let root = visibleRootTag(replacingFirstName(in: slice.openTag, with: "_" + slice.plane))
            let main = "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n\n"
                + "<caml xmlns=\"http://www.apple.com/CoreAnimation/1.0\">\n"
                + "  " + root + "\n"
                + inner + "\n"
                + legacyStatesXML(inner: inner, groups: planeGroups)
                + "  </CALayer>\n</caml>\n"
            add(dir + "/main.caml", Data(main.utf8))
            add(dir + "/index.xml",
                Data(modernIndexXML(docWidth: docWidth, docHeight: docHeight,
                                    published: "_" + slice.plane).utf8))
            add(dir + "/assetManifest.caml", manifest)
            for a in assetPaths(in: inner) {
                add(dir + "/" + a, try zip.readEntry(caOld + "/" + a, in: plaintext))
            }
        }

        // 5. 现代 Wallpaper.plist（二进制，LayeredAnimation）。
        let hasBackground = slices.contains { $0.plane == "BACKGROUND" }
        let hasFloating = slices.contains { $0.plane == "FLOATING" }
        let hasForeground = slices.contains { $0.plane == "FOREGROUND" }
        // 名字、appearanceAware、contentVersion 都留旧包原值，只换家族与
        // 层指向（参照做法也是只盖 family、其余不动）；自创新值没在真机
        // 能显示的新包里见过，别拿它当变量。
        let oldName = (oldPlist["name"] as? String) ?? "Clownfish"
        var assetsDef: [String: Any] = [
            "type": "LayeredAnimation",
            "identifier": Int(num) ?? 0,
            "name": oldName
        ]
        // 清单只指实际切出来的层，没切出的不写，免得指向不存在的目录。
        if hasBackground {
            assetsDef["backgroundAnimationFileName"] = num + ".Clownfish_Background-" + res + ".ca"
        }
        if hasFloating {
            assetsDef["floatingAnimationFileNameKey"] = num + ".Clownfish_Floating-" + res + ".ca"
        }
        if hasForeground {
            assetsDef["foregroundAnimationFileName"] = num + ".Clownfish_Foreground-" + res + ".ca"
        }
        var modernPlist: [String: Any] = [
            "appearanceAware": oldPlist["appearanceAware"] ?? false,
            "assets": ["lockAndHome": ["default": assetsDef]],
            "family": "Clownfish",
            "identifier": Int(num) ?? 0,
            "logicalScreenClass": res,
            "name": oldName,
            "version": 1
        ]
        if let contentVersion = oldPlist["contentVersion"] {
            modernPlist["contentVersion"] = contentVersion
        }
        for key in ["preferredProminentColor", "preferredTitleColor"] {
            if let v = oldPlist[key] { modernPlist[key] = v }
        }
        add(contentsPrefix + "/" + wallNew + "/Wallpaper.plist",
            try PropertyListSerialization.data(fromPropertyList: modernPlist, format: .binary, options: 0))

        // 6. contents 层 userInfo（身份对齐：三个身份位之一，装包链会再统一改号）。
        let contentsUserInfo: [String: Any] = [
            "posterEnvironmentOverrides": Data("{}".utf8),
            "wallpaperRepresentingFileName": wallNew,
            "wallpaperRepresentingIdentifier": Int(num) ?? 0
        ]
        add(contentsPrefix + "/com.apple.posterkit.provider.contents.userInfo",
            try PropertyListSerialization.data(fromPropertyList: contentsUserInfo, format: .binary, options: 0))

        // 6b. 深景两份配置直接写进产物，覆盖老包那份：老包的可配置项没有
        // 首选渲染配置，装包链只在缺失时补、不会覆盖；渲染配置老包压根
        // 没有，装包链又只往 versions/1 补。两份都齐，深景渲染器才认。
        // 版本目录 = contents 的上一层（已归一成 versions/1）。
        let versionPrefix = contentsPrefix.hasSuffix("/contents")
            ? String(contentsPrefix.dropLast("/contents".count)) : contentsPrefix
        if let rendering = Data(base64Encoded: legacyRenderingConfigurationBase64) {
            add(versionPrefix + "/com.apple.posterkit.provider.instance.renderingConfiguration.plist",
                rendering)
        }
        if let options = Data(base64Encoded: legacyConfigurableOptionsBase64) {
            add(contentsPrefix + "/.com.apple.posterkit.provider.contents.configurableOptions.plist",
                options)
        }

        // 7. 其余条目原样保留；旧壁纸目录整个不要，旧 userInfo 用上面重写的。
        // 目录条目（斜杠结尾）不带进新包：解包端靠文件路径自己建目录，
        // 目录条目一旦被写成同名文件条目，就会跟目录里的图片撞名、
        // 解包时写不进去（真机报错「未能将文件 assets 保存到文件夹」）。
        // __MACOSX / .DS_Store / ._* 这类杂文件也不要，免得污染描述符。
        var wroteDescriptorIdentifier = false
        for rawPath in entries {
            // 其余条目也跟着归一 versions/<n> → versions/1，跟上面新写的
            // 壁纸目录、深景配置落在同一个版本目录里，别劈成两半。
            let path = normalizedDescriptorVersionPath(rawPath)
            if rawPath.hasPrefix(wallOld + "/") { continue }
            if path.hasSuffix("/") { continue }
            if isJunkEntry(path) { continue }
            if path.hasSuffix("/com.apple.posterkit.provider.contents.userInfo") { continue }
            if path.hasSuffix("/com.apple.posterkit.provider.descriptor.identifier") {
                add(path, Data(num.utf8))
                wroteDescriptorIdentifier = true
                continue
            }
            add(path, try zip.readEntry(rawPath, in: plaintext))
        }
        // 身份侧标原来没有就补一份，编号跟清单、userInfo 对齐。
        if !wroteDescriptorIdentifier, parts.count >= 2 {
            add("descriptors/\(parts[1])/com.apple.posterkit.provider.descriptor.identifier",
                Data(num.utf8))
        }
        return try zip.rebuild(entries: out)
    }

    // MARK: - 容器格式（原机 PosterBoard 整包拷贝）

    /// 容器格式里的一张壁纸：一个描述符就是一张。
    public struct ContainerWallpaper: Identifiable, Hashable, Sendable {
        public let descriptorUUID: String
        public let wallpaperDirectory: String   // 如 7575.Titanium_Natural-D83.wallpaper
        public let identifier: Int?             // Wallpaper.plist 的 identifier，如 7575
        public let family: String?              // 如 Titanium
        public let name: String?                // 如 Natural / Blue / White / Black
        public var id: String { descriptorUUID }

        /// 选择页上显示的名字：编号 + 家族 + 颜色，如「7575 · Titanium 原色」。
        public var displayName: String {
            var head = ""
            if let identifier { head += "\(identifier)" }
            if let family { head += head.isEmpty ? family : " · \(family)" }
            if let name {
                let color = Self.localizedColorName(name)
                head += head.isEmpty ? color : " \(color)"
            }
            return head.isEmpty ? wallpaperDirectory : head
        }

        /// 颜色名翻中文（只做显示用，不改包里任何东西）。
        private static func localizedColorName(_ name: String) -> String {
            switch name.lowercased() {
            case "natural": return "原色"
            case "blue": return "蓝色"
            case "white": return "白色"
            case "black": return "黑色"
            case "gold": return "金色"
            case "silver": return "银色"
            case "gray", "grey": return "灰色"
            case "green": return "绿色"
            case "red": return "红色"
            case "pink": return "粉色"
            case "purple": return "紫色"
            case "yellow": return "黄色"
            case "orange": return "橙色"
            default: return name
            }
        }
    }

    /// 明文包数据：ZYLOVEv1 加密包先解密（跟 isOldFormat / convertingOldFormatToNew 同款）。
    private static func plaintextForContainer(_ data: Data) throws -> Data {
        if ZyLoveCrypto.isZyLove(data) {
            return try ZyLoveCrypto.decrypt(data)
        }
        return data
    }

    /// 容器格式判断：包里有没有「埋在 Container/... 前缀下面」的描述符。
    /// 标准包的 Wallpaper.plist 路径以 descriptors/ 开头；容器格式的包
    ///（原机 PosterBoard 整包拷贝）前面还挂着
    /// Container/Library/Application Support/PRBPosterExtensionDataStore/…/Extensions/…，
    /// 导致 inspect() 认不出，直接报 missingWallpaperDirectory（error 1）。
    /// 只要找到一条「descriptors 不在开头」的描述符 plist，就算容器格式。
    public static func isContainerFormat(_ data: Data, zip: ZipEditing) -> Bool {
        guard let plain = try? plaintextForContainer(data),
              let entries = try? zip.listEntries(in: plain) else { return false }
        return entries.contains { containerDescriptorPlistPath($0) != nil }
    }

    /// 容器格式里全部壁纸（按编号从小到大排）：每条描述符 plist 对应一张。
    /// 不是容器格式、或容器里一条描述符都没有时返回空数组。
    public static func containerWallpapers(_ data: Data, zip: ZipEditing) throws -> [ContainerWallpaper] {
        let plain = try plaintextForContainer(data)
        let entries = try zip.listEntries(in: plain)
        var seen = Set<String>()
        var out: [ContainerWallpaper] = []
        for path in entries {
            guard let found = containerDescriptorPlistPath(path) else { continue }
            // 同一个 UUID 只取第一条 plist（两个容器拼一个包时可能重复）。
            guard seen.insert(found.uuid).inserted else { continue }
            var identifier: Int?
            var family: String?
            var name: String?
            if let plistData = try? zip.readEntry(path, in: plain) {
                // format 必须先在外面声明成 var 再传 inout，不能塞进 if-let 的条件链里
                //（条件链里只允许 Optional 绑定和 Bool 条件，非 Optional 的 var 会编不过）。
                var format = PropertyListSerialization.PropertyListFormat.xml
                if let plist = try? PropertyListSerialization.propertyList(from: plistData, format: &format) as? [String: Any] {
                    identifier = plist["identifier"] as? Int
                    family = plist["family"] as? String
                    name = plist["name"] as? String
                }
            }
            out.append(ContainerWallpaper(
                descriptorUUID: found.uuid,
                wallpaperDirectory: found.wallpaperDirectory,
                identifier: identifier,
                family: family,
                name: name
            ))
        }
        // 编号从小到大排（7575、7580、7585、7590 这种顺序），没编号的沉底。
        return out.sorted {
            let a = $0.identifier ?? Int.max
            let b = $1.identifier ?? Int.max
            if a != b { return a < b }
            return $0.descriptorUUID < $1.descriptorUUID
        }
    }

    /// 把容器格式里的一张壁纸抽出来，重打成标准单张包：
    ///   descriptors/<UUID>/versions/1/contents/…
    /// 做法跟已验证的 repackage_15pro.py 一样：描述符那棵树整个搬到顶层，
    /// versions/<n> 统一改成 versions/1（安装链只认 versions/1），其余文件
    /// 逐字节原样保留——userInfo 本来就在 contents 根层，搬完还在根层；
    /// Wallpaper.plist 的 identifier、编号、family 一律不动。
    /// 返回明文 zip；调用方按老路（setPackage）再加密、检查、安装。
    public static func extractContainerWallpaper(_ data: Data, descriptorUUID: String, zip: ZipEditing) throws -> Data {
        let plain = try plaintextForContainer(data)
        let entries = try zip.listEntries(in: plain)
        // 定位这张壁纸的描述符前缀：…/descriptors/<UUID>/（Container 前缀有多长都行）。
        guard let plistPath = entries.first(where: {
            guard let found = containerDescriptorPlistPath($0) else { return false }
            return found.uuid == descriptorUUID
        }) else {
            throw Error.missingWallpaperPlist
        }
        guard let marker = plistPath.range(of: "descriptors/\(descriptorUUID)/") else {
            throw Error.missingWallpaperDirectory
        }
        let descriptorPrefix = String(plistPath[plistPath.startIndex..<marker.upperBound])
        let descriptorEntries = entries.filter { $0.hasPrefix(descriptorPrefix) }
        guard !descriptorEntries.isEmpty else { throw Error.missingWallpaperDirectory }

        var out: [(path: String, data: Data)] = []
        var seen = Set<String>()
        for path in descriptorEntries {
            let rel = String(path.dropFirst(descriptorPrefix.count))
            // rel 开头是 versions/<n>/…（或空串、或侧标文件名）：版本号统一改成 1，
            // 只改第一段，不动 supplements/0 这种里面的数字。
            let newRel = normalizedVersionSegment(rel)
            let newPath = "descriptors/\(descriptorUUID)/" + newRel
            guard !seen.contains(newPath) else { continue }
            seen.insert(newPath)
            if path.hasSuffix("/") {
                out.append((path: newPath, data: Data()))
            } else {
                out.append((path: newPath, data: try zip.readEntry(path, in: plain)))
            }
        }
        return try zip.rebuild(entries: out)
    }

    /// 把「versions/<数字>/…」开头的相对路径改成「versions/1/…」；
    /// 不是 versions 开头的（描述符根目录的侧标文件、空串）原样不动。
    private static func normalizedVersionSegment(_ rel: String) -> String {
        let parts = rel.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard parts.count >= 2, parts[0] == "versions", Int(parts[1]) != nil else { return rel }
        var fixed = parts
        fixed[1] = "1"
        return fixed.joined(separator: "/")
    }

    /// 一条「容器格式描述符 plist」路径拆出来的信息：
    ///   …/descriptors/<UUID>/versions/<n>/contents/<名>.wallpaper/Wallpaper.plist
    /// 标准包（descriptors 在开头）不算——它走 inspect() 的老路。
    /// 返回 nil 表示这条路径不是容器格式的描述符 plist。
    private static func containerDescriptorPlistPath(_ path: String) -> (uuid: String, wallpaperDirectory: String)? {
        // 系统动态壁纸（如天文）没有 .wallpaper 目录，只有描述符配置；
        // 认 descriptors/<UUID>/versions/<n>/contents/ 下任意文件即可。
        if !path.hasSuffix(".wallpaper/Wallpaper.plist") {
            let parts = path.split(separator: "/").map(String.init)
            guard parts.count >= 7, parts[0] != "descriptors",
                  let d = parts.firstIndex(of: "descriptors"),
                  d + 4 < parts.count,
                  parts[d + 1].count == 36,
                  parts[d + 2] == "versions",
                  Int(parts[d + 3]) != nil,
                  parts[d + 4] == "contents" else { return nil }
            return (uuid: parts[d + 1], wallpaperDirectory: "系统动态壁纸")
        }
        let parts = path.split(separator: "/").map(String.init)
        guard parts.count >= 8 else { return nil }
        let n = parts.count
        // 倒数 6 段：descriptors / <UUID> / versions / <数字> / contents / <名>.wallpaper，
        // 最后一段是 Wallpaper.plist。
        guard parts[n - 7] == "descriptors",
              parts[n - 6].count == 36,
              parts[n - 5] == "versions",
              Int(parts[n - 4]) != nil,
              parts[n - 3] == "contents",
              parts[n - 2].hasSuffix(".wallpaper") else { return nil }
        // descriptors 不在开头才是容器格式；标准包（descriptors 在开头）不算。
        guard parts[0] != "descriptors" else { return nil }
        return (uuid: parts[n - 6], wallpaperDirectory: parts[n - 2])
    }

    // MARK: - 旧格式转换的正则与 XML 小工具


    // MARK: - 三态属性组与深景配置模板

    /// 深景渲染配置模板（PRPosterRenderingConfiguration，深景与动态效果都开；
    /// 与 DepthPackageBuilder 那份字节一致）。
    private static let legacyRenderingConfigurationBase64 =
        "YnBsaXN0MDDUAQIDBAUGFBdZJGFyY2hpdmVyWCRvYmplY3RzVCR0b3BYJHZlcnNpb25fEA9OU0tleWVkQXJjaGl2ZXKjBwgOVSRudWxs0wkKCwwNDVYkY2xhc3NfEBNkZXB0aEVmZmVjdERpc2FibGVkXxAVbW90aW9uRWZmZWN0c0Rpc2FibGVkgAII0g8QERJYJGNsYXNzZXNaJGNsYXNzbmFtZaISE18QHlBSUG9zdGVyUmVuZGVyaW5nQ29uZmlndXJhdGlvblhOU09iamVjdNEVFlRyb290gAESAAGGoAgRGyQpMkRITlVccoqMjZKbpqnK09bb3QAAAAAAAAEBAAAAAAAAABgAAAAAAAAAAAAAAAAAAADi"

    /// 可配置项模板（PRPosterConfigurableOptions，带首选渲染配置、深景开；
    /// 老包那份没有首选渲染配置这一项，装包链按缺失补也不会覆盖它）。
    private static let legacyConfigurableOptionsBase64 =
        "YnBsaXN0MDDUAQIDBAUGODtZJGFyY2hpdmVyWCRvYmplY3RzVCR0b3BYJHZlcnNpb25fEA9OU0tleWVkQXJjaGl2ZXKrBwgZGhsgJCovMjVVJG51bGzYCQoLDA0ODxAREhMUFRYXGFYkY2xhc3NfEBphbWJpZW50U3VwcG9ydGVkRGF0YUxheW91dFlsdW1pbmFuY2VfECBwcmVmZXJyZWRIb21lU2NyZWVuQ29uZmlndXJhdGlvbl8QH3ByZWZlcnJlZFJlbmRlcmluZ0NvbmZpZ3VyYXRpb25fEB9wcmVmZXJyZWRUaW1lRm9udENvbmZpZ3VyYXRpb25zXxAUcHJlZmVycmVkVGl0bGVDb2xvcnNUcm9sZYAKEACAA4AEgAeABYAFgAJfEBZQUlBvc3RlclJvbGVMb2NrU2NyZWVuIz/gAAAAAAAA0wkcHR4fEl8QHWFsbG93c01vZGlmeWluZ0xlZ2liaWxpdHlCbHVyXnByZWZlcnJlZFN0eWxlgAkJ0gkhIiNaTlMub2JqZWN0c4AGoNIlJicoWCRjbGFzc2VzWiRjbGFzc25hbWWiKClXTlNBcnJheVhOU09iamVjdNMJKywtLi5fEBNkZXB0aEVmZmVjdERpc2FibGVkXxAVbW90aW9uRWZmZWN0c0Rpc2FibGVkgAgI0iUmMDGiMSlfEB5QUlBvc3RlclJlbmRlcmluZ0NvbmZpZ3VyYXRpb27SJSYzNKI0KV8QKVBSUG9zdGVyRGVzY3JpcHRvckhvbWVTY3JlZW5Db25maWd1cmF0aW9u0iUmNjeiNylfEBtQUlBvc3RlckNvbmZpZ3VyYWJsZU9wdGlvbnPROTpUcm9vdIABEgABhqAACAARABsAJAApADIARABQAFYAZwBuAIsAlQC4ANoA/AETARgBGgEcAR4BIAEiASQBJgEoAUEBSgFRAXEBgAGCAYMBiAGTAZUBlgGbAaQBrwGyAboBwwHKAeAB+AH6AfsCAAIDAiQCKQIsAlgCXQJgAn4CgQKGAogAAAAAAAACAQAAAAAAAAA8AAAAAAAAAAAAAAAAAAACjQ=="

    /// `descriptors/<UUID>/versions/<n>/…` → `descriptors/<UUID>/versions/1/…`；
    /// 不是这个形状的路径原样不动（只改版本段，不动 supplements/0 里的数字）。
    private static func normalizedDescriptorVersionPath(_ path: String) -> String {
        var parts = path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard parts.count >= 4, parts[0] == "descriptors", parts[2] == "versions",
              Int(parts[3]) != nil else { return path }
        parts[3] = "1"
        return parts.joined(separator: "/")
    }

    /// 老包三态属性组一条：哪个视图、哪层、哪个属性、休眠/锁屏/桌面三值。
    private struct LegacyPropertyGroup {
        let view: String
        let layerName: String
        let keyPath: String
        let sleep: String
        let lock: String
        let home: String
    }

    /// 从根层 style 的 wallpaperPropertyGroups 里读三态属性组。
    /// 每条是一个 NSDictionary：layerName / keyPath / v_sleep / v_lock /
    /// v_home / view，值都在 value 属性里。读不到就返回空（无三态的老包）。
    private static func legacyPropertyGroups(in mainCaml: String) -> [LegacyPropertyGroup] {
        guard let start = mainCaml.range(of: "<wallpaperPropertyGroups"),
              let end = mainCaml.range(of: "</wallpaperPropertyGroups>",
                                       range: start.upperBound..<mainCaml.endIndex) else {
            return []
        }
        let block = String(mainCaml[start.lowerBound..<end.upperBound])
        var out: [LegacyPropertyGroup] = []
        let ns = block as NSString
        guard let dictRegex = try? NSRegularExpression(
            pattern: "<NSDictionary>(.*?)</NSDictionary>",
            options: [.dotMatchesLineSeparators]) else { return [] }
        func field(_ dict: String, _ tag: String) -> String? {
            firstRegexMatch("<\(tag)\\b[^>]*\\bvalue=\"([^\"]*)\"", in: dict)
                .flatMap { substring(dict, $0.range(at: 1)) }
        }
        for match in dictRegex.matches(in: block, range: NSRange(location: 0, length: ns.length)) {
            guard let dictRange = Range(match.range(at: 1), in: block) else { continue }
            let dict = String(block[dictRange])
            guard let layerName = field(dict, "layerName"),
                  let keyPath = field(dict, "keyPath"),
                  let view = field(dict, "view") else { continue }
            out.append(LegacyPropertyGroup(
                view: view, layerName: layerName, keyPath: keyPath,
                sleep: field(dict, "v_sleep") ?? "",
                lock: field(dict, "v_lock") ?? "",
                home: field(dict, "v_home") ?? ""))
        }
        return out
    }

    /// 层内图层名 → id（状态覆盖按 id 指层，老包属性组按名字记）。
    private static func layerIDsByName(in inner: String) -> [String: String] {
        var out: [String: String] = [:]
        let ns = inner as NSString
        guard let regex = try? NSRegularExpression(pattern: "<CA[A-Za-z]*Layer\\b[^>]*>") else {
            return out
        }
        for match in regex.matches(in: inner, range: NSRange(location: 0, length: ns.length)) {
            let tag = ns.substring(with: match.range)
            if let name = xmlAttributeValue(tag, "name"),
               let id = xmlAttributeValue(tag, "id"), out[name] == nil {
                out[name] = id
            }
        }
        return out
    }

    /// 三态属性组 → Locked/Unlock/Sleep 状态 + 六条空过渡（编辑器导出同款形状）。
    /// v_lock→Locked、v_home→Unlock、v_sleep→Sleep，值原样搬（旋转本来就是弧度，
    /// 状态覆盖也吃弧度）。这一层没有属性组也写空状态，形状跟新包一致。
    private static func legacyStatesXML(inner: String, groups: [LegacyPropertyGroup]) -> String {
        let ids = layerIDsByName(in: inner)
        let usable = groups.filter { ids[$0.layerName] != nil }
        func stateXML(_ name: String, _ pick: (LegacyPropertyGroup) -> String) -> String {
            var elements = ""
            for group in usable {
                let value = pick(group)
                guard !value.isEmpty, Double(value) != nil,
                      let target = ids[group.layerName] else { continue }
                elements += "        <LKStateSetValue targetId=\"\(escapeXMLAttribute(target))\" "
                    + "keyPath=\"\(escapeXMLAttribute(group.keyPath))\">"
                    + "<value type=\"real\" value=\"\(escapeXMLAttribute(value))\"/>"
                    + "</LKStateSetValue>\n"
            }
            if elements.isEmpty {
                return "      <LKState name=\"\(name)\">\n        <elements/>\n      </LKState>\n"
            }
            return "      <LKState name=\"\(name)\">\n        <elements>\n"
                + elements + "        </elements>\n      </LKState>\n"
        }
        var out = "    <states>\n"
        out += stateXML("Locked") { $0.lock }
        out += stateXML("Unlock") { $0.home }
        out += stateXML("Sleep") { $0.sleep }
        out += "    </states>\n    <stateTransitions>\n"
        for (from, to) in [("*", "Unlock"), ("Unlock", "*"), ("*", "Locked"),
                           ("Locked", "*"), ("*", "Sleep"), ("Sleep", "*")] {
            out += "      <LKStateTransition fromState=\"\(from)\" toState=\"\(to)\">\n"
                + "        <elements/>\n      </LKStateTransition>\n"
        }
        out += "    </stateTransitions>\n"
        return out
    }

    /// 把锁屏态的值落到图层基础属性上（位置/尺寸/透明度/圆角/旋转）。
    /// 状态没下发时看到的就是锁屏帧；状态下发后三态覆盖照常接管。
    private static func applyingLockedBaseValues(
        _ inner: String, groups: [LegacyPropertyGroup]
    ) -> String {
        guard !groups.isEmpty else { return inner }
        var byLayer: [String: [String: String]] = [:]
        for group in groups where !group.lock.isEmpty {
            byLayer[group.layerName, default: [:]][group.keyPath] = group.lock
        }
        guard !byLayer.isEmpty,
              let regex = try? NSRegularExpression(pattern: "<CA[A-Za-z]*Layer\\b[^>]*>") else {
            return inner
        }
        let ns = inner as NSString
        var out = inner
        // 从后往前换，前面匹配的位置才不会被换掉的长度顶偏。
        for match in regex.matches(in: inner, range: NSRange(location: 0, length: ns.length)).reversed() {
            let tag = ns.substring(with: match.range)
            guard let name = xmlAttributeValue(tag, "name"),
                  let values = byLayer[name] else { continue }
            var newTag = tag
            func numberList(_ attr: String) -> [String] {
                (xmlAttributeValue(newTag, attr) ?? "")
                    .split(whereSeparator: \.isWhitespace).map(String.init)
            }
            if values["position.x"] != nil || values["position.y"] != nil {
                var pos = numberList("position")
                while pos.count < 2 { pos.append("0") }
                if let v = values["position.x"] { pos[0] = v }
                if let v = values["position.y"] { pos[1] = v }
                newTag = setXMLAttribute(newTag, "position", pos.joined(separator: " "))
            }
            if values["bounds.size.width"] != nil || values["bounds.size.height"] != nil {
                var bounds = numberList("bounds")
                while bounds.count < 4 { bounds.append("0") }
                if let v = values["bounds.size.width"] { bounds[2] = v }
                if let v = values["bounds.size.height"] { bounds[3] = v }
                newTag = setXMLAttribute(newTag, "bounds", bounds.joined(separator: " "))
            }
            for keyPath in ["opacity", "cornerRadius", "zPosition",
                            "transform.rotation.x", "transform.rotation.y",
                            "transform.rotation.z"] {
                if let v = values[keyPath] {
                    newTag = setXMLAttribute(newTag, keyPath, v)
                }
            }
            if newTag != tag, let range = Range(match.range, in: out) {
                out.replaceSubrange(range, with: newTag)
            }
        }
        return out
    }

    /// 取开标签里的属性。
    private static func xmlAttributeValue(_ tag: String, _ name: String) -> String? {
        firstRegexMatch("\\b" + NSRegularExpression.escapedPattern(for: name) + "=\"([^\"]*)\"",
                        in: tag)
            .flatMap { substring(tag, $0.range(at: 1)) }
    }

    /// 改开标签里的属性，没有就补在 ">"（或 "/>") 前。
    private static func setXMLAttribute(_ tag: String, _ name: String, _ value: String) -> String {
        let pattern = "\\b" + NSRegularExpression.escapedPattern(for: name) + "=\"[^\"]*\""
        if let match = firstRegexMatch(pattern, in: tag),
           let range = Range(match.range, in: tag) {
            return tag.replacingCharacters(in: range, with: "\(name)=\"\(value)\"")
        }
        if tag.hasSuffix("/>") {
            return String(tag.dropLast(2)) + " \(name)=\"\(value)\"/>"
        }
        guard let end = tag.range(of: ">", options: .backwards) else { return tag }
        return tag[tag.startIndex..<end.lowerBound] + " \(name)=\"\(value)\"" + tag[end.lowerBound...]
    }

    /// XML 属性值转义。
    private static func escapeXMLAttribute(_ value: String) -> String {
        value.replacingOccurrences(of: "&", with: "&amp;")
              .replacingOccurrences(of: "\"", with: "&quot;")
              .replacingOccurrences(of: "<", with: "&lt;")
              .replacingOccurrences(of: ">", with: "&gt;")
    }

    /// 参照做法 index.xml 模板（modernIndexXML）：键名按字母序、值逐项照抄二进制里还原的模板。
    /// 文档尺寸取旧目录名分辨率（旧文件里是 2412×5244，跟层坐标 390×844 对不上，所以不再复制旧 index.xml）；
    /// publishedObjectNames 填该层改名后的根层名（_BACKGROUND / _FLOATING / _FOREGROUND）。
    private static func modernIndexXML(docWidth: Int, docHeight: Int, published: String) -> String {
        """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <dict>
        \t<key>assetManifest</key>
        \t<string>assetManifest.caml</string>
        \t<key>documentHeight</key>
        \t<real>\(docHeight)</real>
        \t<key>documentResizesToView</key>
        \t<false/>
        \t<key>documentWidth</key>
        \t<real>\(docWidth)</real>
        \t<key>dynamicGuidesEnabled</key>
        \t<true/>
        \t<key>geometryFlipped</key>
        \t<false/>
        \t<key>guidesEnabled</key>
        \t<true/>
        \t<key>interactiveMouseEventsEnabled</key>
        \t<true/>
        \t<key>interactiveShowsCursor</key>
        \t<true/>
        \t<key>interactiveTouchEventsEnabled</key>
        \t<false/>
        \t<key>loopEnd</key>
        \t<real>+infinity</real>
        \t<key>loopStart</key>
        \t<real>0.0</real>
        \t<key>loopingEnabled</key>
        \t<true/>
        \t<key>multitouchDisablesMouse</key>
        \t<false/>
        \t<key>multitouchEnabled</key>
        \t<false/>
        \t<key>plugins</key>
        \t<array/>
        \t<key>presentationMouseEventsEnabled</key>
        \t<true/>
        \t<key>presentationShowsCursor</key>
        \t<true/>
        \t<key>presentationTouchEventsEnabled</key>
        \t<false/>
        \t<key>publishedObjectNames</key>
        \t<array>
        \t\t<string>\(published)</string>
        \t</array>
        \t<key>rootDocument</key>
        \t<string>main.caml</string>
        \t<key>savesWindowFrame</key>
        \t<false/>
        \t<key>scalesToFitInPlayer</key>
        \t<true/>
        \t<key>showsTouches</key>
        \t<true/>
        \t<key>snappingEnabled</key>
        \t<true/>
        \t<key>timelineMarkers</key>
        \t<string>[(null)]</string>
        \t<key>touchesColor</key>
        \t<string>1 1 0 0.8</string>
        \t<key>unitsInPixelsInPlayer</key>
        \t<false/>
        </dict>
        </plist>
        """
    }

    private static func firstRegexMatch(_ pattern: String, in text: String) -> NSTextCheckingResult? {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        return regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text))
    }

    private static func substring(_ text: String, _ range: NSRange) -> String? {
        Range(range, in: text).map { String(text[$0]) }
    }

    /// 从某个 <CALayer / <CAEmitterLayer 开标签的位置起，用深度扫描找它配对的闭合标签，
    /// 返回闭合标签结束位置的下一字符索引。找不到返回 nil（自闭合 <CALayer …/> 不计层）。
    private static func endOfMatchingLayerClose(in text: String, from start: Int) -> Int? {
        guard let regex = try? NSRegularExpression(pattern: "<(/?)(CALayer|CAEmitterLayer)[\\s>/]") else {
            return nil
        }
        let ns = text as NSString
        var depth = 0
        var i = start
        while i < ns.length {
            guard let m = regex.firstMatch(in: text, range: NSRange(location: i, length: ns.length - i)) else {
                return nil
            }
            let isClose = ns.substring(with: m.range(at: 1)) == "/"
            if isClose {
                depth -= 1
                if depth == 0 { return m.range.location + m.range.length }
            } else {
                // 开标签是否自闭合：看它的「>」前一个字符是不是「/」。
                let gt = ns.range(of: ">", range: NSRange(location: m.range.location, length: ns.length - m.range.location))
                if gt.location != NSNotFound, gt.location > 0 {
                    let prev = ns.substring(with: NSRange(location: gt.location - 1, length: 1))
                    if prev != "/" { depth += 1 }
                }
            }
            i = m.range.location + m.range.length
        }
        return nil
    }

    /// 旧写法 <contents><CGImage src="assets/x.png"/></contents> →
    /// 新写法 <contents type="CGImage" src="assets/x.png"/>。
    private static func rewriteContentsNotation(_ inner: String) -> String {
        guard let regex = try? NSRegularExpression(
            pattern: "<contents>\\s*<CGImage src=\"([^\"]+)\"/>\\s*</contents>") else { return inner }
        return regex.stringByReplacingMatches(
            in: inner, range: NSRange(inner.startIndex..., in: inner),
            withTemplate: "<contents type=\"CGImage\" src=\"$1\"/>")
    }

    /// 层内引用的图片路径，统一成 assets/<文件名>：
    /// src 的各种写法都认（双引号/单引号、assets/、./assets/、../assets/），
    /// 不然图没搬过去、src 指着空气，装完就是黑的。
    private static func assetPaths(in inner: String) -> [String] {
        guard let regex = try? NSRegularExpression(
            pattern: #"src\s*=\s*["'](?:\./|\.\./)?(assets/[^"']+)["']"#) else { return [] }
        let ns = inner as NSString
        var out = Set<String>()
        for m in regex.matches(in: inner, range: NSRange(inner.startIndex..., in: inner)) {
            out.insert(ns.substring(with: m.range(at: 1)))
        }
        return out.sorted()
    }

    /// 把层内 src 写法统一成 src="assets/<文件名>"，跟搬过去的图片对上。
    private static func normalizedAssetReferences(_ inner: String) -> String {
        guard let regex = try? NSRegularExpression(
            pattern: #"src\s*=\s*["'](?:\./|\.\./)?(assets/[^"']+)["']"#) else { return inner }
        return regex.stringByReplacingMatches(
            in: inner, range: NSRange(inner.startIndex..., in: inner),
            withTemplate: "src=\"$1\"")
    }

    /// 平面根层归一化成可见：opacity 写死 0、hidden 写死 1 的改回来，
    /// 其余属性原样不动。
    private static func visibleRootTag(_ tag: String) -> String {
        var out = tag
        for (name, bad, good) in [("opacity", "0", "1"), ("hidden", "1", "0")] {
            guard let regex = try? NSRegularExpression(
                pattern: "\\b\(name)=\"\(bad)(?:\\.0+)?\""),
                  let m = regex.firstMatch(in: out, range: NSRange(out.startIndex..., in: out)) else { continue }
            out = (out as NSString).replacingCharacters(in: m.range, with: "\(name)=\"\(good)\"")
        }
        return out
    }

    /// 包里的杂文件：__MACOSX 镜像、.DS_Store、._ 开头的资源叉。
    static func isJunkEntry(_ path: String) -> Bool {
        if path.hasPrefix("__MACOSX/") || path.contains("/__MACOSX/") { return true }
        let name = path.split(separator: "/").last.map(String.init) ?? path
        return name == ".DS_Store" || name.hasPrefix("._")
    }

    /// 老包转换产物自检：装之前先自己验一遍，验不过就抛错，
    /// 调用方按原样安装，不把半成品装进去变黑块。
    /// 查六件事：清单能回读；清单指的三层目录都在包里；
    /// 每层 main.caml 引用的图片在该层 assets/ 里真有文件且非空；
    /// 每层 index.xml 的 publishedObjectNames 跟 main.caml 根层 id 同名；
    /// 版本目录是 versions/1 且深景两份配置都在（缺了图库黑卡片）；
    /// 每层带 Locked/Unlock/Sleep 三态（老包三态丢了就错位/隐形）。
    public static func legacyConversionSelfCheck(_ data: Data, zip: ZipEditing) throws {
        let plaintext: Data
        if ZyLoveCrypto.isZyLove(data) {
            plaintext = try ZyLoveCrypto.decrypt(data)
        } else {
            plaintext = data
        }
        let entries = try zip.listEntries(in: plaintext)
        // 文件与目录同名并存（assets 文件条目 + assets/ 图片）解包必撞，先拦。
        let filePaths = entries.filter { !$0.hasSuffix("/") }
        let fileSet = Set(filePaths)
        for path in filePaths where filePaths.contains(where: { $0.hasPrefix(path + "/") }) {
            throw Error.legacySelfCheckFailed("条目 \(path) 跟它下面的文件撞名，解包会写不进去")
        }
        guard let plistPath = entries.first(where: { $0.hasSuffix(".wallpaper/Wallpaper.plist") }) else {
            throw Error.legacySelfCheckFailed("转换后找不到壁纸清单")
        }
        // 版本目录必须是 versions/1：留着老包的 versions/0，装包链补深景
        // 配置时找不到目录，渲染配置补不上，图库就是黑卡片。
        guard plistPath.contains("/versions/1/") else {
            throw Error.legacySelfCheckFailed("转换后版本目录不是 versions/1，装包链补不上深景配置")
        }
        guard fileSet.contains(where: {
            $0.hasSuffix("com.apple.posterkit.provider.instance.renderingConfiguration.plist")
        }) else {
            throw Error.legacySelfCheckFailed("转换后缺深景渲染配置，图库会黑")
        }
        let optionsPath = entries.first {
            $0.hasSuffix(".com.apple.posterkit.provider.contents.configurableOptions.plist")
        }
        let optionsData = optionsPath.flatMap { try? zip.readEntry($0, in: plaintext) }
        guard let optionsData,
              String(decoding: optionsData, as: UTF8.self)
                .contains("preferredRenderingConfiguration") else {
            throw Error.legacySelfCheckFailed("转换后可配置项缺首选渲染配置，深景认不出来")
        }
        let wallDir = String(plistPath.dropLast("Wallpaper.plist".count))
        let plistData = try zip.readEntry(plistPath, in: plaintext)
        var format = PropertyListSerialization.PropertyListFormat.xml
        guard let plist = try? PropertyListSerialization.propertyList(
            from: plistData, format: &format) as? [String: Any],
              let def = ((plist["assets"] as? [String: Any])?["lockAndHome"]
                as? [String: Any])?["default"] as? [String: Any] else {
            throw Error.legacySelfCheckFailed("转换后壁纸清单读不回来")
        }
        let planeKeys = ["backgroundAnimationFileName", "backgroundAnimationFileNameKey",
                         "floatingAnimationFileName", "floatingAnimationFileNameKey",
                         "foregroundAnimationFileName", "foregroundAnimationFileNameKey"]
        var checkedPlanes = Set<String>()
        for key in planeKeys {
            guard let planeName = def[key] as? String, !planeName.isEmpty,
                  checkedPlanes.insert(planeName).inserted else { continue }
            let planeDir = wallDir + planeName + "/"
            guard fileSet.contains(planeDir + "main.caml") else {
                throw Error.legacySelfCheckFailed("清单指的层 \(planeName) 在包里不存在")
            }
            let mainData = try zip.readEntry(planeDir + "main.caml", in: plaintext)
            guard let mainText = String(data: mainData, encoding: .utf8) else {
                throw Error.legacySelfCheckFailed("层 \(planeName) 的 main.caml 不是文本")
            }
            // 每层都得带三态：老包三态在根层属性组里，切层丢了的话漂浮层
            // 停在画布外、背景分不清态，装完错位或隐形。
            for stateName in ["Locked", "Unlock", "Sleep"]
            where !mainText.contains("<LKState name=\"\(stateName)\"") {
                throw Error.legacySelfCheckFailed("层 \(planeName) 缺 \(stateName) 状态，老包三态丢了")
            }
            for asset in assetPaths(in: mainText) {
                let assetPath = planeDir + asset
                guard fileSet.contains(assetPath),
                      let bytes = try? zip.readEntry(assetPath, in: plaintext),
                      !bytes.isEmpty else {
                    throw Error.legacySelfCheckFailed("层 \(planeName) 引用的图片 \(asset) 没搬过去")
                }
            }
            // index.xml publishedObjectNames 与根层 id 同名。
            if let indexData = try? zip.readEntry(planeDir + "index.xml", in: plaintext) {
                var indexFormat = PropertyListSerialization.PropertyListFormat.xml
                let index = (try? PropertyListSerialization.propertyList(
                    from: indexData, format: &indexFormat)) as? [String: Any]
                let published = (index?["publishedObjectNames"] as? [String])?.first
                let rootID = firstRegexMatch(#"<CALayer\b[^>]*\bid="([^"]+)""#, in: mainText)
                    .flatMap { substring(mainText, $0.range(at: 1)) }
                if let published, let rootID, published != rootID {
                    throw Error.legacySelfCheckFailed(
                        "层 \(planeName) 的发布名 \(published) 跟根层 id \(rootID) 对不上")
                }
            }
        }
        guard !checkedPlanes.isEmpty else {
            throw Error.legacySelfCheckFailed("转换后清单里一层都没指")
        }
    }

    /// 把开标签里第一处 name="…" 改成新名字。
    private static func replacingFirstName(in openTag: String, with newName: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: "name=\"[^\"]*\""),
              let m = regex.firstMatch(in: openTag, range: NSRange(openTag.startIndex..., in: openTag)) else {
            return openTag
        }
        return (openTag as NSString).replacingCharacters(in: m.range, with: "name=\"\(newName)\"")
    }

    /// 系统原生容器包的包信息：没有壁纸清单，靠原生标记认。
    /// 标记三选一：条目路径带系统环境扩展名、建议元数据里写着
    /// 系统环境扩展、描述符身份是非数字文本（普通包纯数字编号）。
    /// 都没有就返回 nil，调用方按真坏包报错，普通包检查不放松。
    /// 描述符 UUID 从路径 descriptors/<UUID>/ 那段取（容器前缀多长都行），
    /// 取不到就用身份文本兜底，详情页名称/描述符都有得显示。
    private static func nativePackageInfo(entries: [String], zipData: Data, zip: ZipEditing) -> TendiesPackageInfo? {
        var identity = ""
        for path in entries where path.hasSuffix("descriptor.identifier") {
            if let data = try? zip.readEntry(path, in: zipData),
               let text = String(data: data, encoding: .utf8) {
                identity = text.trimmingCharacters(in: .whitespacesAndNewlines)
                break
            }
        }
        var isNative = entries.contains { $0.contains("MercuryPoster") }
        if !isNative, !identity.isEmpty, Int(identity) == nil { isNative = true }
        if !isNative {
            for path in entries where path.hasSuffix("identifierURL.suggestionMetadata.plist") {
                if let data = try? zip.readEntry(path, in: zipData),
                   let text = String(data: data, encoding: .isoLatin1),
                   text.contains("MercuryPoster") { isNative = true; break }
            }
        }
        guard isNative else { return nil }
        var descriptorUUID = identity
        for path in entries {
            let parts = path.split(separator: "/").map(String.init)
            if let index = parts.firstIndex(of: "descriptors"), index + 1 < parts.count,
               parts[index + 1].count == 36 {
                descriptorUUID = parts[index + 1]
                break
            }
        }
        return TendiesPackageInfo(
            descriptorUUID: descriptorUUID.isEmpty ? "系统原生壁纸" : descriptorUUID,
            wallpaperDirectory: "系统原生壁纸",
            backgroundFile: nil, floatingFile: nil, foregroundFile: nil,
            layerFiles: [], hasRenderingConfiguration: false,
            floatingHasClownfishPrefix: false)
    }

    /// 检查已解密的标准 zip 包。
    public static func inspectPlaintextZip(_ zipData: Data, zip: ZipEditing) throws -> TendiesPackageInfo {
        let entries = try zip.listEntries(in: zipData)
        guard let plistPath = entries.first(where: { $0.hasSuffix(".wallpaper/Wallpaper.plist") }) else {
            // 系统原生容器包（16/17pro/18pro 那种）：没有壁纸清单
            // （Wallpaper.plist），画面由系统引擎按颜色标识现渲染，
            // 本来就不该走清单检查。认出原生标记就直接给包信息，
            // 不再报「找不到壁纸清单」、详情页也不再误显「还没选包」。
            // 原生标记（跟封面/深景入口同一口径）：路径或建议元数据里
            // 有系统环境扩展名，或描述符身份是非数字文本
            // （普通包是纯数字编号）。没有原生标记的真坏包照样报错。
            if let native = nativePackageInfo(entries: entries, zipData: zipData, zip: zip) {
                return native
            }
            // 系统动态壁纸包：descriptors/<UUID>/versions/1/contents/ 下只有配置，没有 .wallpaper。
            if let any = entries.first(where: { $0.hasPrefix("descriptors/") && $0.contains("/versions/") && $0.contains("/contents/") }) {
                let parts = any.split(separator: "/").map(String.init)
                if parts.count >= 2 {
                    return TendiesPackageInfo(
                        descriptorUUID: parts[1],
                        wallpaperDirectory: "系统动态壁纸",
                        backgroundFile: nil, floatingFile: nil, foregroundFile: nil,
                        layerFiles: [], hasRenderingConfiguration: false,
                        floatingHasClownfishPrefix: false)
                }
            }
            throw Error.missingWallpaperPlist
        }
        // 路径形如 descriptors/<UUID>/versions/1/contents/<名>.wallpaper/Wallpaper.plist
        // 容器格式（原机整包拷贝）前面还挂着 Container/… 前缀：描述符段
        // 不在开头也认，按 descriptors 后面那段取 UUID，不再误报找不到目录。
        let parts = plistPath.split(separator: "/")
        guard parts.count >= 6,
              let descriptorIndex = parts.firstIndex(of: "descriptors"),
              descriptorIndex + 1 < parts.count else {
            throw Error.missingWallpaperDirectory
        }
        let uuid = String(parts[descriptorIndex + 1])
        // V1.46 修回归（构建 #381 后用户报「图层全是无/空壳」）：原来
        // wallpaperDir 取 parts[3..<count-1]，把 "1/contents" 又带了一遍，
        // 拼出的前缀变成 …/1/contents/1/contents/<名>.wallpaper/，按它找层
        // 永远是空——三行全报无/空壳。目录名只取 .wallpaper 那一段；
        // 前缀直接从清单路径裁出来（最后一段 Wallpaper.plist 去掉），
        // 不管中间几层都对得上。
        let wallpaperDir = String(parts[parts.count - 2])
        guard let slash = plistPath.lastIndex(of: "/") else {
            throw Error.missingWallpaperDirectory
        }
        let prefix = String(plistPath[plistPath.startIndex...slash])

        // 读 Wallpaper.plist，取三层文件名（键在 assets.lockAndHome.default 下）。
        let plistData = try zip.readEntry(plistPath, in: zipData)
        var format = PropertyListSerialization.PropertyListFormat.xml
        let plist = try PropertyListSerialization.propertyList(from: plistData, format: &format)
        var backgroundFile: String?
        var floatingFile: String?
        var foregroundFile: String?
        if let root = plist as? [String: Any],
           let assets = root["assets"] as? [String: Any],
           let lockAndHome = assets["lockAndHome"] as? [String: Any],
           let def = lockAndHome["default"] as? [String: Any] {
            backgroundFile = def["backgroundAnimationFileName"] as? String
            floatingFile = def["floatingAnimationFileNameKey"] as? String
            foregroundFile = def["foregroundAnimationFileName"] as? String
        }
        // 识别修正：不能光信清单键——键写了但包里没这个文件，照样算「无」；
        // 键没写但包里实际躺着对应层目录（.ca 结尾、名字含 Background/Floating/Foreground），
        // 按目录名补认。两边对上才报「有」。
        let wallpaperEntries = entries.filter { $0.hasPrefix(prefix) && $0 != prefix + "Wallpaper.plist" }
        let childDirs = Set(wallpaperEntries.compactMap { path -> String? in
            let rest = path.dropFirst(prefix.count)
            let comps = rest.split(separator: "/")
            return comps.count >= 1 ? String(comps[0]) : nil
        }).filter { $0.hasSuffix(".ca") }

        func effectiveLayer(_ key: String?, keyword: String) -> String? {
            if let key, !key.isEmpty, childDirs.contains(key) { return key }
            return childDirs.first { $0.localizedCaseInsensitiveContains(keyword) }
        }
        let effectiveBackground = effectiveLayer(backgroundFile, keyword: "Background")
        let effectiveFloating = effectiveLayer(floatingFile, keyword: "Floating")
        let effectiveForeground = effectiveLayer(foregroundFile, keyword: "Foreground")
        // 包里实际有的层，全部列出来（相对壁纸目录的 .ca 项）。
        let layerFiles = childDirs.sorted()

        let hasRenderingConfiguration = entries.contains {
            $0.hasSuffix("com.apple.posterkit.provider.instance.renderingConfiguration.plist")
        }
        let floatingHasClownfishPrefix = (effectiveFloating ?? "").hasPrefix("Clownfish_")

        return TendiesPackageInfo(
            descriptorUUID: uuid,
            wallpaperDirectory: wallpaperDir,
            backgroundFile: effectiveBackground,
            floatingFile: effectiveFloating,
            foregroundFile: effectiveForeground,
            layerFiles: layerFiles,
            hasRenderingConfiguration: hasRenderingConfiguration,
            floatingHasClownfishPrefix: floatingHasClownfishPrefix
        )
    }
}
