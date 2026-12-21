// WallpaperScaler.swift
// 老包按当前手机屏幕等比放大。
//
// 输入是已转成新格式的分层包（拆层重造那一步在前面，本文件不拆层），
// 本文件只做「分层包 → 按目标屏幕放大」这一步：
//   1. 每层 index.xml 文档尺寸改成目标尺寸；像素画布的根层加贴合变换；
//   2. Wallpaper.plist 的 logicalScreenClass 改成目标类；
//   3. 包名与层目录名跟着改目标类（标准命名）；
//   4. 视频层里的旧屏幕类文本替换成目标类；
//   5. 缺前景层现补一个空的（没前景层的深景包会让深景渲染器陷住）。
// 点画布（unitsInPixelsInPlayer=false）不加变换，靠播放器的 scalesToFitInPlayer
// 贴合——点画布再乘一遍会把图放错。
// 带深景渲染器陷住的状态操作的层，压成一张静态帧再发布；纯色层补一张实色图。
//
// 注意：深景配置（configurableOptions / renderingConfiguration）由拆层那步
// 直接写进产物（老包 versions/0、旧可配置项缺首选渲染配置，装包链按缺失
// 补齐补不上）；本文件只放大，不动这两份。
// 本文件不含广告 SDK、不含解锁逻辑、不含 exploit 代码。

import Foundation
import ImageIO
import UIKit

/// 老包按屏幕放大的转换器（zip 数据版：输入输出都是包数据，不碰磁盘树）。
public enum WallpaperScaler {

    public enum Error: Swift.Error {
        case notATendiesPackage
        case missingWallpaperDirectory
        case missingWallpaperPlist
    }

    // MARK: - 目标屏幕

    /// 目标屏幕：逻辑点尺寸 + 倍率 + 机型（iphone / ipad）。
    public struct TargetScreen: Hashable {
        public let width: Int
        public let height: Int
        public let scale: Int
        public let idiom: String

        public init(width: Int, height: Int, scale: Int, idiom: String) {
            self.width = width
            self.height = height
            self.scale = scale
            self.idiom = idiom
        }

        /// "440w-956h@3x~iphone" 这种屏幕类（Wallpaper.plist 与目录名共用）。
        public var screenClass: String { "\(width)w-\(height)h@\(scale)x~\(idiom)" }
    }

    /// 这台设备的屏幕：
    /// 先找前台窗口场景的屏幕，找不到退 UIScreen.main，再没有退 390×844@3x。
    /// 尺寸是屏幕当前方向的逻辑点数。
    public static func currentDeviceScreen() -> TargetScreen {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let ordered = scenes.sorted { lhs, rhs in
            func rank(_ state: UIScene.ActivationState) -> Int {
                switch state {
                case .foregroundActive: return 0
                case .foregroundInactive: return 1
                default: return 2
                }
            }
            return rank(lhs.activationState) < rank(rhs.activationState)
        }
        let screen = ordered.first(where: { !$0.screen.bounds.isEmpty })?.screen
            ?? scenes.first?.screen ?? UIScreen.main
        guard !screen.bounds.isEmpty else {
            return TargetScreen(width: 390, height: 844, scale: 3, idiom: "iphone")
        }
        let width = max(1, Int(screen.bounds.width.rounded()))
        let height = max(1, Int(screen.bounds.height.rounded()))
        let scale = max(1, Int(screen.scale.rounded()))
        let idiom = UIDevice.current.userInterfaceIdiom == .pad ? "ipad" : "iphone"
        return TargetScreen(width: width, height: height, scale: scale, idiom: idiom)
    }

    /// `"390w-844h@3x~iphone"` → 目标屏幕；解析不到返回 nil。
    public static func parseScreenClass(_ value: String?) -> TargetScreen? {
        guard let value, !value.isEmpty else { return nil }
        guard let regex = try? NSRegularExpression(pattern: #"^(\d+)w-(\d+)h@(\d+)x(?:~([a-z]+))?"#),
              let match = regex.firstMatch(in: value, range: NSRange(value.startIndex..., in: value)),
              match.numberOfRanges >= 4,
              let width = intCapture(value, match.range(at: 1)),
              let height = intCapture(value, match.range(at: 2)),
              let scale = intCapture(value, match.range(at: 3)) else { return nil }
        var idiom = "iphone"
        if match.numberOfRanges >= 5, match.range(at: 4).location != NSNotFound,
           let captured = Range(match.range(at: 4), in: value), !value[captured].isEmpty {
            idiom = String(value[captured])
        }
        return TargetScreen(width: width, height: height, scale: scale, idiom: idiom)
    }

    private static func intCapture(_ text: String, _ range: NSRange) -> Int? {
        guard let r = Range(range, in: text) else { return nil }
        return Int(text[r])
    }

    // MARK: - 转换结果

    /// 一个描述符放大后的结果（给调用方写日志用）。
    public struct WallpaperScaleResult: Hashable {
        /// 描述符 UUID。
        public let descriptorUUID: String
        /// 改名后的壁纸目录名。
        public let wallpaper: String
        /// 目标屏幕类，如 440w-956h@3x~iphone。
        public let screen: String
        /// 放大过的层角色。
        public let planes: [String]
        /// 改过的文件路径。
        public let changedFiles: [String]

        public var summary: String {
            "老包放大：\(wallpaper) → \(screen)（层：\(planes.joined(separator: "、"))）"
        }
    }

    // MARK: - 常量

    /// Wallpaper.plist 的 contentVersion（没写才补，写了的不动）。
    static let defaultContentVersion = 1.01
    /// 自适应时间倍数默认 2.0（
    /// 注意这是时间倍数，不是几何放大上限）。
    static let defaultAdaptiveTimeMultiplier = 2.0
    /// 深景渲染器的家族： legacy Marble/Lavender/WWDC22 盖成 Clownfish 才出深景。
    static let depthEffectFamily = "Clownfish"
    /// 视频层里的旧屏幕类（模板自带的老尺寸类）。
    static let oldScreenClass = "390w-844h@3x~iphone"

    // MARK: - 入口

    /// 老格式包一次到位：先转成新格式（TendiesPackage 同款拆层重造），
    /// 再按目标屏幕放大。任一步失败都抛错，调用方按老路兜底（按原样装）。
    /// 返回新包数据（明文 zip；调用方再按需加密）与放大结果。
    public static func convertingOldFormatForDeviceScreen(
        _ data: Data, screen: TargetScreen? = nil, zip: ZipEditing
    ) throws -> (data: Data, conversion: WallpaperScaleResult) {
        let converted = try TendiesPackage.convertingOldFormatToNew(data, zip: zip)
        let (scaled, results) = try scalePackage(converted, screen: screen, zip: zip)
        guard let first = results.first else { throw Error.missingWallpaperDirectory }
        // 装之前自检一遍：图齐不齐、清单指的层在不在、发布名对不对。
        // 验不过就抛错，调用方记日志按原样安装，不把半成品装进去变黑块。
        try TendiesPackage.legacyConversionSelfCheck(scaled, zip: zip)
        return (scaled, first)
    }

    /// 包里全部描述符都按目标屏幕放大（
    /// screen 不传就用这台设备的屏幕）。
    public static func scalePackage(
        _ data: Data, screen: TargetScreen? = nil, zip: ZipEditing
    ) throws -> (data: Data, results: [WallpaperScaleResult]) {
        let plain: Data
        if ZyLoveCrypto.isZyLove(data) {
            plain = try ZyLoveCrypto.decrypt(data)
        } else {
            plain = data
        }
        let entries = try zip.listEntries(in: plain)
        var working: [(path: String, data: Data)] = []
        for path in entries {
            // 目录条目不进工作集：解包端靠文件路径自己建目录，目录条目
            // 一旦被写成同名文件条目，就会跟目录里的图片撞名写不进去。
            // __MACOSX / .DS_Store / ._* 杂文件也不要。
            if path.hasSuffix("/") { continue }
            if TendiesPackage.isJunkEntry(path) { continue }
            working.append((path: path, data: try zip.readEntry(path, in: plain)))
        }
        let target = screen ?? currentDeviceScreen()
        var results: [WallpaperScaleResult] = []
        for plistPath in entries where plistPath.hasSuffix(".wallpaper/Wallpaper.plist") {
            let wallDir = String(plistPath.dropLast("Wallpaper.plist".count))
            results.append(try scaleDescriptor(in: &working, wallDir: wallDir, target: target))
        }
        guard !results.isEmpty else { throw Error.missingWallpaperDirectory }
        // 重打前清理条目：不补目录条目（解包端自己建目录，目录条目
        // 反而会撞名），重复路径只留一份，文件与目录同名时丢文件那条。
        return (try zip.rebuild(entries: sanitizedEntries(working)), results)
    }

    /// 重打前清理工作集条目：
    ///   1. 目录条目（斜杠结尾）全丢——解包端靠文件路径建目录，
    ///      目录条目被写成同名文件条目时会跟目录里的图片撞名；
    ///   2. 重复路径只留最后一份内容，位置按第一次出现；
    ///   3. 一条文件路径同时是别的条目的父目录时丢掉它
    ///      （如 assets 文件条目 + assets/图片，解包必撞）。
    static func sanitizedEntries(
        _ working: [(path: String, data: Data)]
    ) -> [(path: String, data: Data)] {
        var order: [String] = []
        var byPath: [String: Data] = [:]
        for entry in working where !entry.path.hasSuffix("/") {
            if byPath[entry.path] == nil { order.append(entry.path) }
            byPath[entry.path] = entry.data
        }
        let paths = order.filter { path in
            !order.contains { $0.hasPrefix(path + "/") }
        }
        return paths.map { (path: $0, data: byPath[$0] ?? Data()) }
    }

    // MARK: - 单个描述符

    /// 放大一个描述符（wallDir 以 "/" 结尾，如 …/contents/<名>.wallpaper/）。
    /// 改动直接写进 working（路径与内容一起换），返回结果。
    static func scaleDescriptor(
        in working: inout [(path: String, data: Data)],
        wallDir: String, target: TargetScreen
    ) throws -> WallpaperScaleResult {
        let plistPath = wallDir + "Wallpaper.plist"
        guard let plistData = readEntry(plistPath, in: working) else {
            throw Error.missingWallpaperPlist
        }
        var format = PropertyListSerialization.PropertyListFormat.xml
        guard let plist = try? PropertyListSerialization.propertyList(
            from: plistData, format: &format) as? [String: Any] else {
            throw Error.missingWallpaperPlist
        }
        // 描述符 UUID：descriptors/<UUID>/… 里 descriptors 后面那一段。
        let uuid: String = {
            let parts = wallDir.split(separator: "/").map(String.init)
            if let d = parts.firstIndex(of: "descriptors"), d + 1 < parts.count {
                return parts[d + 1]
            }
            return ""
        }()

        // 1. 每层现代化（index 尺寸 + 根层 id/变换 + 视频屏幕类）。
        var planes: [String] = []
        var changed: [String] = []
        for planeDirName in childPlaneDirs(of: wallDir, in: working) {
            guard let role = roleForPlane(planeDirName) else { continue }
            let planeDir = wallDir + planeDirName + "/"
            let (converted, written) = scalePlane(
                in: &working, planeDir: planeDir, role: role, target: target)
            if converted { planes.append(role); changed += written }
        }

        // 2. 缺哪层补哪层空的：没前景层的深景包会让深景渲染器陷住；
        // 背景/漂浮缺了清单就指空气，补空层让清单指向真实存在的目录。
        let existingRoles = Set(childPlaneDirs(of: wallDir, in: working).compactMap(roleForPlane))
        for role in ["Background", "Floating", "Foreground"]
        where !planes.contains(role) && !existingRoles.contains(role) {
            changed += addEmptyPlane(role: role, in: &working, wallDir: wallDir, target: target)
            planes.append(role)
        }

        // 3. 清单：family / 默认值 / 层文件名 / logicalScreenClass 改目标类。
        //    先把 logicalScreenClass 写成目标类，skeleton 名字就从它取。
        var updatedPlist = plist
        updatedPlist["logicalScreenClass"] = target.screenClass
        guard let allNames = scaledBundleNames(for: updatedPlist, family: depthEffectFamily, target: target) else {
            throw Error.notATendiesPackage
        }
        // 层文件名只留实际存在的层（切出或补空的），清单不指空气。
        let planeNames = allNames.planes.filter { planes.contains($0.key) }
        let names = (bundle: allNames.bundle, planes: planeNames)
        updatedPlist = updateWallpaperPlist(updatedPlist, planes: planeNames, target: target)
        let newPlistData = try PropertyListSerialization.data(
            fromPropertyList: updatedPlist, format: .binary, options: 0)

        // 4. 改名：包目录与层目录换成标准名（含目标类），清单与 userInfo 跟着换。
        let newWallDir = wallDirPrefix(wallDir) + names.bundle + "/"
        let renames = planeRenames(in: working, oldWallDir: wallDir, planeNames: names.planes)
        renamePrefix(in: &working, from: wallDir, to: newWallDir, planeRenames: renames)
        writeEntry(newWallDir + "Wallpaper.plist", data: newPlistData, in: &working)
        changed.append(newWallDir + "Wallpaper.plist")
        // 改名后把清单里所有组、所有变体的层文件名都指到新层名——
        // 不只 lockAndHome.default 那一组，包里也可能有 lockScreen 这一组。
        // （清单路径上面已经记进 changed，这里只改内容，不重复记。）
        _ = repointPlaneFileNames(in: &working, wallDir: newWallDir, planeNames: names.planes)
        // userInfo 的 wallpaperRepresentingFileName 跟着新包名。
        let contentsDir = wallDirPrefix(wallDir)
        let userInfoPath = contentsDir + "com.apple.posterkit.provider.contents.userInfo"
        if let userInfoData = readEntry(userInfoPath, in: working) {
            var userInfoFormat = PropertyListSerialization.PropertyListFormat.xml
            if var userInfo = try? PropertyListSerialization.propertyList(
                from: userInfoData, format: &userInfoFormat) as? [String: Any] {
                userInfo["wallpaperRepresentingFileName"] = names.bundle
                if let rewritten = try? PropertyListSerialization.data(
                    fromPropertyList: userInfo, format: .binary, options: 0) {
                    writeEntry(userInfoPath, data: rewritten, in: &working)
                    changed.append(userInfoPath)
                }
            }
        }
        // changed 里记的是改名前（旧目录下）的路径，跟着改名换成新路径。
        let renamedChanged = changed.map {
            renamedPath($0, oldWallDir: wallDir, newWallDir: newWallDir, planeRenames: renames)
        }
        return WallpaperScaleResult(
            descriptorUUID: uuid,
            wallpaper: names.bundle,
            screen: target.screenClass,
            planes: planes,
            changedFiles: renamedChanged)
    }

    /// 清单里所有组、所有变体的层文件名都指到新层名；改了返回 true。
    static func repointPlaneFileNames(
        in working: inout [(path: String, data: Data)],
        wallDir: String, planeNames: [String: String]
    ) -> Bool {
        let plistPath = wallDir + "Wallpaper.plist"
        guard let plistData = readEntry(plistPath, in: working) else { return false }
        var format = PropertyListSerialization.PropertyListFormat.xml
        guard var plist = try? PropertyListSerialization.propertyList(
            from: plistData, format: &format) as? [String: Any] else { return false }
        let planeKeys = [
            "backgroundAnimationFileName": "Background",
            "backgroundAnimationFileNameKey": "Background",
            "foregroundAnimationFileName": "Foreground",
            "foregroundAnimationFileNameKey": "Foreground",
            "floatingAnimationFileName": "Floating",
            "floatingAnimationFileNameKey": "Floating",
        ]
        var changed = false
        if var assets = plist["assets"] as? [String: Any] {
            for (groupKey, groupValue) in assets {
                guard var group = groupValue as? [String: Any] else { continue }
                for (variantKey, variantValue) in group {
                    guard var variant = variantValue as? [String: Any] else { continue }
                    for (key, role) in planeKeys {
                        if let current = variant[key] as? String, let name = planeNames[role],
                           current != name {
                            variant[key] = name
                            changed = true
                        }
                    }
                    group[variantKey] = variant
                }
                assets[groupKey] = group
            }
            if changed { plist["assets"] = assets }
        }
        guard changed,
              let rewritten = try? PropertyListSerialization.data(
                fromPropertyList: plist, format: .binary, options: 0) else { return false }
        writeEntry(plistPath, data: rewritten, in: &working)
        return true
    }

    // MARK: - 一层现代化

    /// 现代化一层：index.xml 文档尺寸改目标尺寸；根层 id 改角色名、
    /// 像素画布加 planeFitScale 变换；视频旧屏幕类替换；缺 assetManifest 补一份。
    /// CAML 带深景渲染器陷住的状态操作时，把整层压成一张静态帧再发布；
    /// 纯色层（没贴图、只有实色填充）补一张实色图。
    /// 返回（是否改了、改过的文件路径）。
    static func scalePlane(
        in working: inout [(path: String, data: Data)],
        planeDir: String, role: String, target: TargetScreen
    ) -> (converted: Bool, written: [String]) {
        var written: [String] = []
        let mainPath = planeDir + "main.caml"
        let indexPath = planeDir + "index.xml"
        let manifestPath = planeDir + "assetManifest.caml"
        guard let mainData = readEntry(mainPath, in: working),
              let original = String(data: mainData, encoding: .utf8) else {
            return (false, [])
        }
        // index.xml：读不到按空字典走（unitsInPixels 默认 false，点画布）。
        var index: [String: Any] = [:]
        if let indexData = readEntry(indexPath, in: working) {
            var indexFormat = PropertyListSerialization.PropertyListFormat.xml
            if let parsed = try? PropertyListSerialization.propertyList(
                from: indexData, format: &indexFormat) as? [String: Any] {
                index = parsed
            }
        }
        let unitsInPixels = planeUsesPixels(index, logicalWidth: target.width)
        let pixelScale = screenScaleValue(in: planeDir) ?? target.scale
        let stripped = stripScriptObjects(original)
        let text: String
        if hasTrappingCAML(stripped) {
            // 带陷住操作的状态：根层发布出去会让深景渲染器陷住，整层压成一张静态帧。
            text = flattenPlane(role: role, planeDir: planeDir,
                                width: Double(target.width), height: Double(target.height),
                                in: working)
        } else if let rewritten = try? updatePlaneRootLayer(
            stripped, role: role, docWidth: Double(target.width), docHeight: Double(target.height),
            unitsInPixels: unitsInPixels, pixelScale: pixelScale) {
            text = rewritten
        } else {
            return (false, [])
        }
        // 视频旧屏幕类 → 目标类（静态包里没有这个串，等于没做）。
        var mainText = replaceOldScreenClass(in: text, with: target.screenClass)
        writeEntry(mainPath, data: Data(mainText.utf8), in: &working)
        written.append(mainPath)
        // 纯色层补实色图：没贴图的层会让深景渲染器取图时陷住，
        // 有实色填充的就按文档尺寸画一张 PNG 放进 assets，再把引用写进层里。
        if let withImage = ensureBackgroundImage(
            mainText: mainText, role: role, planeDir: planeDir,
            docWidth: Double(target.width), docHeight: Double(target.height),
            in: &working) {
            mainText = withImage
            writeEntry(mainPath, data: Data(mainText.utf8), in: &working)
            written.append(planeDir + "assets/solid_\(role.lowercased()).png")
        }
        // index.xml 按模板重写：文档尺寸目标尺寸，published 是角色名。
        writeEntry(indexPath, data: Data(planeIndexXML(
            docWidth: Double(target.width), docHeight: Double(target.height), role: role).utf8),
            in: &working)
        written.append(indexPath)
        // 缺 assetManifest 补一份空的。
        if readEntry(manifestPath, in: working) == nil {
            writeEntry(manifestPath, data: Data(emptyAssetManifest.utf8), in: &working)
            written.append(manifestPath)
        }
        return (true, written)
    }

    /// 一层压成静态帧：用层里最大的那张图做全屏单图层；没图就给一个空层。
    static func flattenPlane(
        role: String, planeDir: String, width: Double, height: Double,
        in working: [(path: String, data: Data)]
    ) -> String {
        guard let image = pickPlaneImage(planeDir, in: working) else {
            return emptyPlaneXML(role: role, width: width, height: height)
        }
        return flatPlaneXML(role: role, image: image, width: width, height: height)
    }

    /// 层里最大的图片素材（大小相同取名字大的那张）。
    static func pickPlaneImage(
        _ planeDir: String, in working: [(path: String, data: Data)]
    ) -> String? {
        let assetsDir = planeDir + "assets/"
        let imageExtensions = ["png", "jpg", "jpeg", "heic", "heif"]
        var best: (size: Int, name: String)?
        for entry in working where entry.path.hasPrefix(assetsDir) {
            let name = String(entry.path.dropFirst(assetsDir.count))
            guard !name.isEmpty, !name.contains("/") else { continue }
            let lower = name.lowercased()
            guard imageExtensions.contains(where: { lower.hasSuffix(".\($0)") }) else { continue }
            let candidate = (entry.data.count, name)
            if best == nil || candidate > best! { best = candidate }
        }
        return best?.name
    }

    /// 纯色层补实色图：层里没有贴图引用、但画了实色填充时，按文档尺寸画一张
    /// PNG 放进 assets，再把引用写进最后一个空子层。已有图或没实色时返回 nil。
    static func ensureBackgroundImage(
        mainText: String, role: String, planeDir: String,
        docWidth: Double, docHeight: Double,
        in working: inout [(path: String, data: Data)]
    ) -> String? {
        guard !mainText.contains("<contents") else { return nil }
        guard let color = solidBackgroundColor(of: mainText) else { return nil }
        let image = "solid_\(role.lowercased()).png"
        let width = max(1, Int(docWidth.rounded()))
        let height = max(1, Int(docHeight.rounded()))
        guard let png = solidColorPNG(rgb: color, width: width, height: height) else { return nil }
        writeEntry(planeDir + "assets/" + image, data: png, in: &working)
        let rewritten = injectContents(mainText, image: image)
        guard rewritten != mainText else { return nil }
        return rewritten
    }

    /// `"0.02684 0.1512 0.2793"` → `(7, 39, 71)`，每通道夹在 0…255。
    static func rgb(fromComponents value: String) -> (Int, Int, Int)? {
        let parts = value.split(whereSeparator: \.isWhitespace).map(String.init)
        guard parts.count >= 3 else { return nil }
        var channels: [Int] = []
        for part in parts.prefix(3) {
            guard let channel = Double(part) else { return nil }
            channels.append(Int((min(max(channel, 0), 1) * 255).rounded()))
        }
        return (channels[0], channels[1], channels[2])
    }

    /// 层里最上面那块不透明实色（子层的 backgroundColor 属性优先于根层的
    /// backgroundColor 元素；同类里取文档顺序最后一处——后面的在上面盖着）。
    static func solidBackgroundColor(of text: String) -> (r: Int, g: Int, b: Int)? {
        let full = NSRange(text.startIndex..., in: text)
        var last: (r: Int, g: Int, b: Int)?
        if let regex = try? NSRegularExpression(pattern: #"backgroundColor="([^"]+)""#) {
            for match in regex.matches(in: text, range: full) {
                guard let range = Range(match.range(at: 1), in: text) else { continue }
                if let rgb = rgb(fromComponents: String(text[range])) {
                    last = (rgb.0, rgb.1, rgb.2)
                }
            }
        }
        if let regex = try? NSRegularExpression(pattern: #"<backgroundColor\b[^>]*\bvalue="([^"]+)""#) {
            for match in regex.matches(in: text, range: full) {
                guard let range = Range(match.range(at: 1), in: text) else { continue }
                if let rgb = rgb(fromComponents: String(text[range])) {
                    last = (rgb.0, rgb.1, rgb.2)
                }
            }
        }
        return last
    }

    /// 给最后一个空子层贴一张图（CAML 原样不动，只加引用）。
    static func injectContents(_ text: String, image: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: #"<CALayer\b[^>]*/>"#),
              let last = regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).last,
              let matchRange = Range(last.range, in: text) else { return text }
        let tag = String(text[matchRange])
        guard tag.hasSuffix("/>") else { return text }
        let head = String(tag.dropLast(2))
        let injected = head + "><contents type=\"CGImage\" src=\"assets/\(escapeXMLAttribute(image))\"/></CALayer>"
        var out = text
        out.replaceSubrange(matchRange, with: injected)
        return out
    }

    /// 实色 PNG（一张纯色图）。画不出来返回 nil。
    #if canImport(ImageIO) && canImport(CoreGraphics)
    private static func solidColorPNG(rgb: (Int, Int, Int), width: Int, height: Int) -> Data? {
        guard let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        context.setFillColor(CGColor(red: CGFloat(rgb.0) / 255, green: CGFloat(rgb.1) / 255,
                                     blue: CGFloat(rgb.2) / 255, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        guard let cgImage = context.makeImage() else { return nil }
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            data as CFMutableData, "public.png" as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, cgImage, nil)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return data as Data
    }
    #else
    private static func solidColorPNG(rgb: (Int, Int, Int), width: Int, height: Int) -> Data? { nil }
    #endif

    /// 清单现代化（+ logicalScreenClass 改目标类）：
    /// family 一律 Clownfish；contentVersion / disableAdaptiveTime /
    /// maximumAdaptiveTimeMultiplier 没写才补；type 没写补 LayeredAnimation；
    /// 层文件名按实际层目录名写。
    static func updateWallpaperPlist(
        _ data: [String: Any], planes: [String: String], target: TargetScreen,
        maxMultiplier: Double = defaultAdaptiveTimeMultiplier
    ) -> [String: Any] {
        var out = data
        out["family"] = depthEffectFamily
        if out["contentVersion"] == nil { out["contentVersion"] = defaultContentVersion }
        if out["disableAdaptiveTime"] == nil { out["disableAdaptiveTime"] = true }
        if out["maximumAdaptiveTimeMultiplier"] == nil {
            out["maximumAdaptiveTimeMultiplier"] = maxMultiplier
        }
        out["logicalScreenClass"] = target.screenClass
        var assets = out["assets"] as? [String: Any] ?? [:]
        var lockAndHome = assets["lockAndHome"] as? [String: Any] ?? [:]
        var payload = lockAndHome["default"] as? [String: Any] ?? [:]
        if payload["type"] == nil { payload["type"] = "LayeredAnimation" }
        // 主备键配对：Background / Foreground 用 plain 名当主，
        // Floating 用 …Key 当主；另一边空了就删掉，别留 stale 键。
        let keys: [(role: String, primary: String, alternate: String)] = [
            ("Background", "backgroundAnimationFileName", "backgroundAnimationFileNameKey"),
            ("Floating", "floatingAnimationFileNameKey", "floatingAnimationFileName"),
            ("Foreground", "foregroundAnimationFileName", "foregroundAnimationFileNameKey"),
        ]
        for (role, primary, alternate) in keys {
            if let plane = planes[role] {
                payload[primary] = plane
                let existing = payload[alternate]
                if existing == nil || (existing as? String)?.isEmpty == true {
                    payload.removeValue(forKey: alternate)
                }
            } else {
                payload.removeValue(forKey: primary)
                payload.removeValue(forKey: alternate)
            }
        }
        lockAndHome["default"] = payload
        assets["lockAndHome"] = lockAndHome
        out["assets"] = assets
        return out
    }

    /// 缺哪层现补一个空的。
    /// 先写成 <角色小写>.ca，改名那步再按角色换成标准名。
    static func addEmptyPlane(
        role: String,
        in working: inout [(path: String, data: Data)],
        wallDir: String, target: TargetScreen
    ) -> [String] {
        let dest = wallDir + role.lowercased() + ".ca/"
        let mainCAML = dest + "main.caml"
        let indexPath = dest + "index.xml"
        let manifest = dest + "assetManifest.caml"
        writeEntry(mainCAML, data: Data(emptyPlaneXML(
            role: role, width: Double(target.width),
            height: Double(target.height)).utf8), in: &working)
        writeEntry(indexPath, data: Data(planeIndexXML(
            docWidth: Double(target.width), docHeight: Double(target.height),
            role: role).utf8), in: &working)
        writeEntry(manifest, data: Data(emptyAssetManifest.utf8), in: &working)
        return [mainCAML, indexPath, manifest]
    }

    // MARK: - 改名（标准命名）

    /// `<assetId>.<Family>-<目标类>.wallpaper` 与各层
    /// `<assetId>.<Family>_<角色>-<目标类>.ca`（
    /// assetId 取清单里 default 变体的 identifier，取不到取清单自己的 identifier）。
    static func scaledBundleNames(
        for data: [String: Any], family: String, target: TargetScreen
    ) -> (bundle: String, planes: [String: String])? {
        let assets = (data["assets"] as? [String: Any])?["lockAndHome"] as? [String: Any] ?? [:]
        let variant = (assets["default"] as? [String: Any])
            ?? assets.values.compactMap { $0 as? [String: Any] }.first
            ?? [:]
        var assetID = variant["identifier"]
        if assetID == nil { assetID = data["identifier"] }
        guard let assetID else { return nil }
        let id = String(describing: assetID)
        let bundle = "\(id).\(family)-\(target.screenClass).wallpaper"
        var planes: [String: String] = [:]
        for role in ["Background", "Floating", "Foreground"] {
            planes[role] = "\(id).\(family)_\(role)-\(target.screenClass).ca"
        }
        return (bundle, planes)
    }

    /// 层目录旧名 → 新名（按角色；没这层就不列）。
    static func planeRenames(
        in working: [(path: String, data: Data)],
        oldWallDir: String, planeNames: [String: String]
    ) -> [(old: String, new: String)] {
        var out: [(old: String, new: String)] = []
        for (role, newName) in planeNames {
            for entry in working where entry.path.hasPrefix(oldWallDir) {
                let rest = String(entry.path.dropFirst(oldWallDir.count))
                let first = rest.split(separator: "/").first.map(String.init) ?? ""
                if first.hasSuffix(".ca"), roleForPlane(first) == role {
                    out.append((old: oldWallDir + first + "/", new: oldWallDir + newName + "/"))
                    break
                }
            }
        }
        return out
    }

    /// 一条路径按改名规则换名（先换层目录、再换包目录前缀；改名记录与
    /// renamePrefix 共用同一份逻辑，日志里的路径才不会对不上）。
    static func renamedPath(
        _ path: String, oldWallDir: String, newWallDir: String,
        planeRenames: [(old: String, new: String)]
    ) -> String {
        var result = path
        for rename in planeRenames where result.hasPrefix(rename.old) {
            result = rename.new + result.dropFirst(rename.old.count)
        }
        if result.hasPrefix(oldWallDir) {
            result = newWallDir + result.dropFirst(oldWallDir.count)
        }
        return result
    }

    /// 工作集里改前缀：包目录换名，层目录按角色换 skeleton 名，
    /// 其余条目只换包目录前缀。路径逐条换，不用管深浅顺序。
    static func renamePrefix(
        in working: inout [(path: String, data: Data)],
        from oldWallDir: String, to newWallDir: String,
        planeRenames: [(old: String, new: String)]
    ) {
        for i in working.indices {
            working[i].path = renamedPath(
                working[i].path, oldWallDir: oldWallDir,
                newWallDir: newWallDir, planeRenames: planeRenames)
        }
    }

    // MARK: - planeFitScale

    /// 根画布贴合文档的倍数。
    /// 只对像素画布生效：点画布本来就跟屏幕同一坐标系，播放器的
    /// scalesToFitInPlayer 会贴合，再乘就把图放错了，所以返回 1.0。
    static func planeFitScale(
        tag: String, docWidth: Double, docHeight: Double,
        unitsInPixels: Bool, pixelScale: Int
    ) -> Double {
        guard unitsInPixels else { return 1.0 }
        var oldWidth = docWidth
        var oldHeight = docHeight
        if let bounds = xmlAttributeValue(tag, "bounds") {
            let parts = bounds.split(whereSeparator: \.isWhitespace).map(String.init)
            if parts.count >= 4, let width = Double(parts[2]), let height = Double(parts[3]) {
                oldWidth = width
                oldHeight = height
            }
        }
        let divisor = pixelScale == 0 ? 1.0 : Double(pixelScale)
        let pointWidth = oldWidth / divisor
        let pointHeight = oldHeight / divisor
        guard pointWidth > 0, pointHeight > 0 else { return 1.0 }
        return max(docWidth / pointWidth, docHeight / pointHeight)
    }

    /// 给开标签追加 scale 变换（倍数约等于 1 就不动）。
    static func appendScaleTransform(_ tag: String, scale: Double) -> String {
        guard abs(scale - 1.0) > 1e-6 else { return tag }
        let existing = (xmlAttributeValue(tag, "transform") ?? "").trimmingCharacters(in: .whitespaces)
        var transform = existing.isEmpty ? "" : existing + " "
        transform += String(format: "scale(%.6f, %.6f, 1)", scale, scale)
        return setXMLAttribute(tag, "transform", transform)
    }

    /// 根层改名 + 贴合：
    /// 根层 id 改成角色名，内部 targetId 跟着指过去；像素画布加 planeFitScale。
    static func updatePlaneRootLayer(
        _ text: String, role: String,
        docWidth: Double, docHeight: Double,
        unitsInPixels: Bool, pixelScale: Int
    ) throws -> String {
        guard let regex = try? NSRegularExpression(pattern: #"<CALayer\b[^>]*>"#),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let matchRange = Range(match.range, in: text) else {
            throw Error.notATendiesPackage
        }
        let tag = String(text[matchRange])
        let oldID = xmlAttributeValue(tag, "id")
        var newTag = setXMLAttribute(tag, "id", role)
        newTag = appendScaleTransform(newTag, scale: planeFitScale(
            tag: tag, docWidth: docWidth, docHeight: docHeight,
            unitsInPixels: unitsInPixels, pixelScale: pixelScale))
        var out = text
        if let oldID, oldID != role {
            out = out.replacingOccurrences(of: "targetId=\"\(oldID)\"", with: "targetId=\"\(role)\"")
        }
        out.replaceSubrange(matchRange, with: newTag)
        return out
    }

    /// 这层文档是不是像素单位：
    /// index 里 unitsInPixelsInPlayer 有就信它；没有就看 documentWidth
    /// 是不是明显大于逻辑宽（比如 iOS 17 的 3174×3174 flow 画布）；
    /// 再没有默认点——老包常两个键都没有，按像素读会把 390×844 的画布
    /// 当成 130×281 点，图直接放 3 倍大。
    static func planeUsesPixels(_ index: [String: Any], logicalWidth: Int) -> Bool {
        if let value = index["unitsInPixelsInPlayer"],
           CFGetTypeID(value as CFTypeRef) == CFBooleanGetTypeID(),
           let flag = value as? Bool {
            return flag
        }
        if let docWidth = number(index["documentWidth"]), logicalWidth != 0 {
            return docWidth > Double(logicalWidth) + 1.0
        }
        return false
    }

    private static func number(_ value: Any?) -> Double? {
        if let n = value as? NSNumber { return n.doubleValue }
        if let d = value as? Double { return d }
        if let i = value as? Int { return Double(i) }
        return nil
    }

    // MARK: - 视频屏幕类

    /// 文本里的旧屏幕类换成目标类（
    /// 静态包里没有这个串，等于没做）。
    static func replaceOldScreenClass(in text: String, with screenClass: String) -> String {
        text.replacingOccurrences(of: oldScreenClass, with: screenClass)
    }

    /// 路径里带的屏幕类的倍率：
    /// 如 `…-390w-844h@3x~iphone.ca` → 3；没有返回 nil。
    /// 用途：像素画布的 bounds 除以它自己的倍率（层自己的类优先，取不到退目标倍率）。
    static func screenScaleValue(in path: String) -> Int? {
        for component in path.split(separator: "/").map(String.init) {
            guard let regex = try? NSRegularExpression(pattern: #"(\d+)w-(\d+)h@(\d+)x"#),
                  let match = regex.firstMatch(in: component, range: NSRange(component.startIndex..., in: component)),
                  match.numberOfRanges >= 4,
                  let scale = intCapture(component, match.range(at: 3)) else { continue }
            return scale
        }
        return nil
    }

    // MARK: - 层角色与 CAML 小工具

    /// 层目录名 → Background / Floating / Foreground。
    static func roleForPlane(_ pathName: String) -> String? {
        var name = pathName.split(separator: "/").last.map(String.init)?.lowercased() ?? ""
        if name.hasSuffix(".ca") { name = String(name.dropLast(3)) }
        let tokens = name.split(whereSeparator: { !($0 >= "a" && $0 <= "z") }).map(String.init)
        if tokens.contains("foreground") || tokens.contains("fg") { return "Foreground" }
        if tokens.contains("floating") || tokens.contains("fl") { return "Floating" }
        if tokens.contains("background") || tokens.contains("bg") { return "Background" }
        return nil
    }

    /// 深景渲染器陷住的状态操作。
    static func hasTrappingCAML(_ text: String) -> Bool {
        guard let regex = try? NSRegularExpression(
            pattern: #"<LKStateAddElement\b|<LKStateRemoveElement\b|\bCAMeshTransform\b|(?:^|[\s\"])meshTransform\s*="#) else {
            return false
        }
        return regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
    }

    /// 去掉外挂 JS（空 <scriptComponents/> 本来就没东西）。
    static func stripScriptObjects(_ text: String) -> String {
        guard let regex = try? NSRegularExpression(
            pattern: #"<scriptObject\b[^>]*?/>|<scriptObject\b[^>]*?>.*?</scriptObject>"#,
            options: [.dotMatchesLineSeparators]) else {
            return text
        }
        return regex.stringByReplacingMatches(
            in: text, range: NSRange(text.startIndex..., in: text), withTemplate: "")
    }

    /// 取开标签里的属性。
    static func xmlAttributeValue(_ tag: String, _ name: String) -> String? {
        guard let regex = try? NSRegularExpression(
            pattern: "\\b" + NSRegularExpression.escapedPattern(for: name) + #"="([^"]*)""#) else {
            return nil
        }
        let range = NSRange(tag.startIndex..., in: tag)
        guard let match = regex.firstMatch(in: tag, range: range),
              let captured = Range(match.range(at: 1), in: tag) else { return nil }
        return String(tag[captured])
    }

    /// 改开标签里的属性，没有就补在 ">" 前。
    static func setXMLAttribute(_ tag: String, _ name: String, _ value: String) -> String {
        let pattern = "\\b" + NSRegularExpression.escapedPattern(for: name) + #"="[^"]*""#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: tag, range: NSRange(tag.startIndex..., in: tag)) else {
            guard let end = tag.range(of: ">", options: .backwards) else { return tag }
            let head = tag[tag.startIndex..<end.lowerBound]
            let tail = tag[end.lowerBound...]
            return head + " \(name)=\"\(value)\"" + tail
        }
        let range = Range(match.range, in: tag)!
        return tag.replacingCharacters(in: range, with: "\(name)=\"\(value)\"")
    }

    /// XML 属性值转义。
    static func escapeXMLAttribute(_ value: String) -> String {
        value
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }

    // MARK: - 模板

    /// 空的 assetManifest。
    static let emptyAssetManifest = """
        <?xml version="1.0" encoding="UTF-8"?>

        <caml xmlns="http://www.apple.com/CoreAnimation/1.0">
          <MicaAssetManifest>
            <modules type="NSArray"/>
          </MicaAssetManifest>
        </caml>

        """


    /// 空三态 + 六条空过渡（编辑器导出同款形状）：补的空层、压平的层也带，
    /// 免得转换自检把它们判成三态丢失、整包回退原样。
    static let emptyStatesXML = """
            <states>
              <LKState name="Locked">
                <elements/>
              </LKState>
              <LKState name="Unlock">
                <elements/>
              </LKState>
              <LKState name="Sleep">
                <elements/>
              </LKState>
            </states>
            <stateTransitions>
              <LKStateTransition fromState="*" toState="Unlock">
                <elements/>
              </LKStateTransition>
              <LKStateTransition fromState="Unlock" toState="*">
                <elements/>
              </LKStateTransition>
              <LKStateTransition fromState="*" toState="Locked">
                <elements/>
              </LKStateTransition>
              <LKStateTransition fromState="Locked" toState="*">
                <elements/>
              </LKStateTransition>
              <LKStateTransition fromState="*" toState="Sleep">
                <elements/>
              </LKStateTransition>
              <LKStateTransition fromState="Sleep" toState="*">
                <elements/>
              </LKStateTransition>
            </stateTransitions>
        """

    /// 空层：已发布、没内容的根层。
    static func emptyPlaneXML(role: String, width: Double, height: Double) -> String {
        func g(_ value: Double) -> String { String(format: "%g", value) }
        return """
            <?xml version="1.0" encoding="UTF-8"?>

            <caml xmlns="http://www.apple.com/CoreAnimation/1.0">
              <CALayer id="\(role)" allowsEdgeAntialiasing="1" allowsGroupOpacity="1" bounds="0 0 \(g(width)) \(g(height))" contentsFormat="RGBA8" cornerCurve="circular" geometryFlipped="0" hidden="0" name="\(role)" position="\(g(width / 2)) \(g(height / 2))">
            \(emptyStatesXML)  </CALayer>
            </caml>

            """
    }

    /// 压平的层：一张全屏图做单图层（文档空间里）。
    static func flatPlaneXML(role: String, image: String, width: Double, height: Double) -> String {
        // `%g` 是最短的、能还原的写法：390 写成 "390"，852.5 写成 "852.5"。
        func g(_ value: Double) -> String { String(format: "%g", value) }
        return """
            <?xml version="1.0" encoding="UTF-8"?>

            <caml xmlns="http://www.apple.com/CoreAnimation/1.0">
              <CALayer id="\(role)" allowsEdgeAntialiasing="1" allowsGroupOpacity="1" bounds="0 0 \(g(width)) \(g(height))" contentsFormat="RGBA8" cornerCurve="circular" geometryFlipped="1" hidden="0" name="Root Layer" position="\(g(width / 2)) \(g(height / 2))">
                <sublayers>
                  <CALayer allowsEdgeAntialiasing="1" allowsGroupOpacity="1" bounds="0 0 \(g(width)) \(g(height))" contentsFormat="RGBA8" cornerCurve="circular" name="\(escapeXMLAttribute(image))" position="\(g(width / 2)) \(g(height / 2))">
                    <contents type="CGImage" src="assets/\(escapeXMLAttribute(image))"/>
                  </CALayer>
                </sublayers>
            \(emptyStatesXML)  </CALayer>
            </caml>

            """
    }

    /// 现代 index.xml（published 是角色名，
    /// 文档尺寸是目标尺寸；unitsInPixelsInPlayer=false，即点画布）。
    static func planeIndexXML(docWidth: Double, docHeight: Double, role: String) -> String {
        func real(_ value: Double) -> String { "\(value)" }
        return """
            <?xml version="1.0" encoding="UTF-8"?>
            <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
            <plist version="1.0">
            <dict>
            \t<key>assetManifest</key>
            \t<string>assetManifest.caml</string>
            \t<key>documentHeight</key>
            \t<real>\(real(docHeight))</real>
            \t<key>documentResizesToView</key>
            \t<false/>
            \t<key>documentWidth</key>
            \t<real>\(real(docWidth))</real>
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
            \t\t<string>\(role)</string>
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

    // MARK: - 工作集小工具

    /// 工作集里读一条（没有返回 nil）。
    static func readEntry(_ path: String, in working: [(path: String, data: Data)]) -> Data? {
        working.first(where: { $0.path == path })?.data
    }

    /// 工作集里写一条（没有就追加）。
    static func writeEntry(_ path: String, data: Data, in working: inout [(path: String, data: Data)]) {
        if let i = working.firstIndex(where: { $0.path == path }) {
            working[i].data = data
        } else {
            working.append((path: path, data: data))
        }
    }

    /// 壁纸目录去掉最后一段（…/contents/）。
    static func wallDirPrefix(_ wallDir: String) -> String {
        guard wallDir.hasSuffix("/") else { return wallDir }
        let trimmed = String(wallDir.dropLast())
        guard let slash = trimmed.lastIndex(of: "/") else { return "" }
        return String(trimmed[trimmed.startIndex...slash])
    }

    /// 壁纸目录直属的层目录名（.ca 结尾，按名字排）。
    static func childPlaneDirs(
        of wallDir: String, in working: [(path: String, data: Data)]
    ) -> [String] {
        var found = Set<String>()
        for entry in working where entry.path.hasPrefix(wallDir) {
            let rest = String(entry.path.dropFirst(wallDir.count))
            let first = rest.split(separator: "/").first.map(String.init) ?? ""
            if first.hasSuffix(".ca") { found.insert(first) }
        }
        return found.sorted()
    }
}
