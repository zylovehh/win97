import SwiftUI

/// 目录列表模式的多列堆叠轮播（用户在 Muse 应用“目录堆叠轮播”里确认的设计）。
/// iPhone 竖屏两列，iPad 三列；每列是一竖列堆叠：正中间那张卡最大，
/// 带标题、副标题和下载按钮；往上下离中间越远卡片一级一级变小变窄，
/// 最后收成只露首字的细条，不是都一样小。
/// 拖一列：该列跟手，其余列反方向同幅滑；松手回弹吸附到整卡；
/// 闲时各列按相反方向自动轮播；点小卡把它滑到中间。
/// 拖动时手指滑过一张卡的边界就响一声咯哒声，跟手走，不只停稳了才响。
/// 猛地一甩：按甩出去的速度再多滑几张、自己滑过去落稳，带惯性。
/// 每张卡都显示自己的壁纸缩略图，不只中间那张才有图。
struct CatalogStackView: View {
    let items: [CatalogItem]
    @ObservedObject var favorites: FavoritesStore
    let isAdmin: Bool
    let adminBusy: Bool
    let isDownloaded: (CatalogItem) -> Bool
    let isDownloading: (CatalogItem) -> Bool
    let onDownload: (CatalogItem) async -> Void
    let onTogglePin: (CatalogItem) -> Void

    /// 主滚动偏移（卡片单位，可带小数）。偶数列用 +offset，奇数列用 -offset，
    /// 两列永远反方向走。列 c 的偏移 = dir(c) * masterOffset + phase(c)，
    /// phase 是整数（c*2），masterOffset 吸附到整数时每列都正好有卡居中。
    @State private var masterOffset: Double = 0
    /// 正在拖动的列（-1 = 没在拖）。
    @State private var dragColumn: Int = -1
    /// 本次拖动的竖向位移（点，+ 向下）。
    @State private var dragDy: CGFloat = 0
    /// 上次用户动手的时间：4 秒内不自动轮播，别跟手打架。
    @State private var lastInteract = Date.distantPast
    /// 前台/后台：切到后台自动轮播要停，不然咯哒声在后台还一直响。
    @Environment(\.scenePhase) private var scenePhase
    /// 拖动时上次响过咯哒声的卡位：手指滑过一张卡的边界就响一声，跟手走。
    @State private var lastTickIndex: Int? = nil
    /// 动画滑行时上次响过咯哒声的卡位（猛甩/点小卡/自动轮播走这条，拖动走 lastTickIndex）。
    @State private var lastAnimatedTickIndex: Int? = nil
    /// 自动轮播：每 2.8 秒推一格。
    @State private var autoTimer = Timer.publish(every: 2.8, on: .main, in: .common).autoconnect()

    private var columnCount: Int {
        UIDevice.current.userInterfaceIdiom == .pad ? 3 : 2
    }
    private func dir(_ column: Int) -> Double { column % 2 == 0 ? 1 : -1 }
    private func phase(_ column: Int) -> Double { Double(column * 2) }

    var body: some View {
        GeometryReader { geo in
            let cols = columnCount
            let gap: CGFloat = 12
            let pad: CGFloat = 16
            let colW = (geo.size.width - pad * 2 - CGFloat(cols - 1) * gap) / CGFloat(cols)
            HStack(alignment: .top, spacing: gap) {
                ForEach(0..<cols, id: \.self) { column in
                    stackColumn(column, width: colW, height: geo.size.height)
                }
            }
            .padding(.horizontal, pad)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .clipped()
        .onChange(of: masterOffset) { _, newValue in
            // 动画滑行中（猛甩/点小卡/自动轮播）每过一张卡的边界响一声，跟手走。
            let idx = Int(round(newValue))
            if lastAnimatedTickIndex != idx {
                lastAnimatedTickIndex = idx
                ClickSound.shared.play()
            }
        }
        .onReceive(autoTimer) { _ in
            // 切后台就不轮播：后台还一直走，咯哒声在后台也响个不停。
            guard !items.isEmpty, dragColumn < 0, scenePhase == .active,
                  Date().timeIntervalSince(lastInteract) > 4 else { return }
            withAnimation(.spring(response: 0.55, dampingFraction: 0.95)) {
                masterOffset += 1
            }
        }
        .onAppear {
            ClickSound.shared.prepare()
            lastInteract = Date()
        }
    }

    /// 列 c 的当前偏移（含拖动中的临时量）。
    private func offset(for column: Int, pitch: CGFloat) -> Double {
        guard pitch > 0 else { return dir(column) * masterOffset + phase(column) }
        // 拖动列自己：dir*dir = +1，跟手；其余列：方向相反，-1，反向同幅。
        let drag = dragColumn < 0 ? 0 : dir(column) * dir(dragColumn) * Double(dragDy / pitch)
        return dir(column) * masterOffset + phase(column) + drag
    }

    /// 拖动换算用的名义 pitch（点/卡）：中间卡与邻卡中心距，拖起来 1:1。
    private func nominalPitch(colW: CGFloat) -> CGFloat {
        let bigH = colW * 1.55
        let minH: CGFloat = 44
        let h1 = minH + (bigH - minH) * CGFloat(exp(-0.85))
        return (bigH + h1) / 2 + 8
    }

    /// 一列的卡片布局：每张卡的中心 Y、宽高、到中间的距离。
    /// 卡片高度按到中间的距离指数衰减；位置按高度逐级累加（大卡把邻卡顶开，
    /// 小卡之间贴得紧），再按滚动小数插值，拖动全程连续不跳。
    private func layout(for column: Int, width colW: CGFloat, height H: CGFloat) -> [StackCardLayout] {
        let n = items.count
        guard n > 0 else { return [] }
        let bigH = colW * 1.55
        let minH: CGFloat = 44
        let minW = colW * 0.78
        let gap: CGFloat = 8
        let centerY = H * 0.5
        let pitch = nominalPitch(colW: colW)
        let o = offset(for: column, pitch: pitch)
        func hAt(_ ad: Double) -> CGFloat { minH + (bigH - minH) * CGFloat(exp(-0.85 * ad)) }
        func wAt(_ ad: Double) -> CGFloat { minW + (colW - minW) * CGFloat(exp(-0.85 * ad)) }
        let k0 = Int(floor(o))
        let pMin = k0 - 5
        let pMax = k0 + 5
        var h: [Int: CGFloat] = [:]
        var w: [Int: CGFloat] = [:]
        for p in pMin...pMax {
            let ad = abs(Double(p) - o)
            h[p] = hAt(ad)
            w[p] = wAt(ad)
        }
        // 累加：top[p] 是第 p 张卡顶边在内容坐标里的位置。
        var top: [Int: CGFloat] = [:]
        var acc: CGFloat = 0
        for p in pMin...pMax {
            top[p] = acc
            acc += (h[p] ?? minH) + gap
        }
        // 滚动中心 s（内容坐标）：在 virtual k 和 k+1 中心之间按小数插值。
        let k = k0
        let f = o - Double(k)
        let hK = h[k] ?? minH
        let hK1 = h[k + 1] ?? minH
        let cc = (hK + hK1) / 2 + gap
        let s = (top[k] ?? 0) + hK / 2 + CGFloat(f) * cc
        // 渲染（去重：小目录别同一张出现两次）。
        var seen = Set<Int>()
        var result: [StackCardLayout] = []
        for p in pMin...pMax {
            let idx = ((p % n) + n) % n
            if seen.contains(idx) { continue }
            seen.insert(idx)
            let cardH = h[p] ?? minH
            let cardW = w[p] ?? minW
            let y = centerY + ((top[p] ?? 0) + cardH / 2 - s)
            result.append(StackCardLayout(item: items[idx], centerY: y, width: cardW, height: cardH, distance: Double(p) - o))
        }
        return result
    }

    /// 一列：卡片按布局绝对定位，整列可竖向拖动。
    private func stackColumn(_ column: Int, width colW: CGFloat, height H: CGFloat) -> some View {
        let cards = layout(for: column, width: colW, height: H)
        let pitch = nominalPitch(colW: colW)
        let n = max(items.count, 1)
        let centerIdx = ((Int(round(offset(for: column, pitch: pitch))) % n) + n) % n
        let centerID: String? = items.isEmpty ? nil : items[centerIdx].id
        return ZStack {
            ForEach(cards) { card in
                StackCard(
                    item: card.item,
                    width: card.width,
                    height: card.height,
                    distance: card.distance,
                    isCenter: card.item.id == centerID,
                    downloaded: isDownloaded(card.item),
                    downloading: isDownloading(card.item),
                    favorites: favorites,
                    isAdmin: isAdmin,
                    adminBusy: adminBusy,
                    onDownload: { await onDownload(card.item) },
                    onTogglePin: { onTogglePin(card.item) },
                    onTapToCenter: { centerCard(card.item, in: column, pitch: pitch) }
                )
                .position(x: colW / 2, y: card.centerY)
            }
        }
        .frame(width: colW, height: H)
        .contentShape(Rectangle())
        .simultaneousGesture(
            // 手指一动就跟上：别等 8 个点才动，起手那一下最卡手感。
            DragGesture(minimumDistance: 0)
                .onChanged { value in
                    if dragColumn < 0 { dragColumn = column }
                    guard dragColumn == column else { return }
                    dragDy = value.translation.height
                    lastInteract = Date()
                    // 跟手响：手指滑过一张卡的边界就响一声，别只在停稳了才响。
                    let idx = Int(round(offset(for: column, pitch: pitch)))
                    if lastTickIndex != idx {
                        lastTickIndex = idx
                        ClickSound.shared.play()
                    }
                }
                .onEnded { value in
                    guard dragColumn == column else { return }
                    let dy = value.translation.height
                    // 先把拖动量折进 masterOffset（无动画，位置不动）。
                    let unsnapped = masterOffset + dir(column) * Double(dy / pitch)
                    masterOffset = unsnapped
                    dragColumn = -1
                    dragDy = 0
                    // 猛地一甩：按甩出去的速度再多滑几张、自己滑过去落稳——
                    // 预测落点减去已经滑过的，就是剩下的冲量，至多再冲 6 张。
                    let predictedDy = value.predictedEndTranslation.height
                    let extra = dir(column) * Double((predictedDy - dy) / pitch)
                    let clampedExtra = max(-6, min(6, extra))
                    let target = round(unsnapped + clampedExtra)
                    // 落点同步一下，别让滑行那一声 tick 在起手处多响一次。
                    lastAnimatedTickIndex = Int(round(unsnapped))
                    // 滑得越远用时越长：先快后慢地滑过去、轻轻落稳，不过冲。
                    let distance = abs(target - unsnapped)
                    let duration = min(1.0, 0.25 + 0.08 * distance)
                    withAnimation(.timingCurve(0.22, 0.61, 0.21, 1.0, duration: duration)) {
                        masterOffset = target
                    }
                    lastTickIndex = nil
                    lastInteract = Date()
                }
        )
    }

    /// 点小卡把它滑到中间：取离当前最近的那一次出现，弹簧过去，响一声。
    private func centerCard(_ item: CatalogItem, in column: Int, pitch: CGFloat) {
        guard let idx = items.firstIndex(where: { $0.id == item.id }) else { return }
        let n = Double(items.count)
        guard n > 0 else { return }
        let cur = offset(for: column, pitch: pitch)
        var delta = (Double(idx) - cur).truncatingRemainder(dividingBy: n)
        if delta > n / 2 { delta -= n }
        if delta < -n / 2 { delta += n }
        let targetMaster = dir(column) * ((cur + delta) - phase(column))
        withAnimation(.spring(response: 0.55, dampingFraction: 0.95)) {
            masterOffset = targetMaster
        }
        lastInteract = Date()
    }
}

/// 堆叠里一张卡的布局：中心 Y、宽高、到中间的距离。
private struct StackCardLayout: Identifiable {
    let item: CatalogItem
    let centerY: CGFloat
    let width: CGFloat
    let height: CGFloat
    let distance: Double
    var id: String { item.id }
}

/// 堆叠里的一张卡：每张卡都显示自己的封面图；中间大卡另外显示
/// 标题、副标题、下载按钮（+红心/图钉），没封面图的小卡才显示首字。
/// 中间卡点整张进详情页（和网格卡片一样，里面下载/红心/图钉是独立按钮）；
/// 小卡点一下滑到中间。
private struct StackCard: View {
    let item: CatalogItem
    let width: CGFloat
    let height: CGFloat
    let distance: Double
    let isCenter: Bool
    let downloaded: Bool
    let downloading: Bool
    @ObservedObject var favorites: FavoritesStore
    let isAdmin: Bool
    let adminBusy: Bool
    let onDownload: () async -> Void
    let onTogglePin: () -> Void
    let onTapToCenter: () -> Void

    @State private var playingVideo = false

    /// 有图片封面：缩略图是图片（不是视频）时，每张卡都直接显示图。
    private var hasImageCover: Bool {
        !item.thumbnailURL.isEmpty && !Self.isVideoPath(item.thumbnailURL)
    }

    private var coverVideoURL: URL? {
        if Self.isVideoPath(item.thumbnailURL), let url = URL(string: item.thumbnailURL) {
            return url
        }
        if !item.previewURL.isEmpty, Self.isVideoPath(item.previewURL),
           let url = URL(string: item.previewURL) {
            return url
        }
        return nil
    }

    /// 内容（标题/副标题/下载）的不透明度：贴近中间才显出来。
    private var contentOpacity: Double {
        1 - min(1, abs(distance) * 2.5)
    }
    /// 首字的不透明度：离中间远了才显出来。
    private var charOpacity: Double {
        min(1, max(0, (abs(distance) - 0.35) * 2.5))
    }

    var body: some View {
        let radius = min(20, height / 2)
        let cardContent = ZStack {
            // 底色：按标题取个固定色，小卡就是这块色 + 首字。
            RoundedRectangle(cornerRadius: radius)
                .fill(Self.color(for: item))
                .frame(width: width, height: height)
            // 封面：每张卡都显示自己的壁纸缩略图，不只中间那张才有图。
            coverView
                .frame(width: width, height: height)
                .clipShape(RoundedRectangle(cornerRadius: radius))
            // 底部渐变罩，让压在图上的白字在亮图上也看得清。
            if contentOpacity > 0.02 {
                VStack {
                    Spacer()
                    LinearGradient(
                        colors: [.clear, .black.opacity(0.65)],
                        startPoint: .top, endPoint: .bottom
                    )
                    .frame(height: min(height * 0.6, 160))
                }
                .frame(width: width, height: height)
                .clipShape(RoundedRectangle(cornerRadius: radius))
                .opacity(contentOpacity)
            }
            // 顶部按钮 + 底部标题/副标题/下载（贴近中间时显）。
            if contentOpacity > 0.02 {
                VStack {
                    HStack {
                        if coverVideoURL != nil {
                            Button {
                                playingVideo.toggle()
                            } label: {
                                Image(systemName: playingVideo ? "pause.fill" : "play.fill")
                                    .foregroundStyle(.white)
                            }
                            .buttonStyle(RoundGlassButtonStyle())
                        }
                        Spacer()
                        Button {
                            favorites.toggle(item.id)
                        } label: {
                            Image(systemName: favorites.isFavorite(item.id) ? "heart.fill" : "heart")
                                .foregroundStyle(favorites.isFavorite(item.id) ? .red : .white)
                        }
                        .buttonStyle(RoundGlassButtonStyle())
                        if isAdmin {
                            Button(action: onTogglePin) {
                                Image(systemName: item.pinned ? "pin.fill" : "pin")
                                    .foregroundStyle(.white)
                            }
                            .buttonStyle(RoundGlassButtonStyle())
                            .disabled(adminBusy)
                        }
                    }
                    .padding(8)
                    Spacer()
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 6) {
                            Text(item.title)
                                .font(.subheadline).bold()
                                .foregroundStyle(.white)
                                .lineLimit(1)
                            if item.pinned {
                                Text("置顶")
                                    .font(.caption2).bold()
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 6).padding(.vertical, 2)
                                    .background(.red)
                                    .clipShape(RoundedRectangle(cornerRadius: 6))
                            }
                        }
                        Text(item.tags.map { "#\($0)" }.joined(separator: " ")
                            + (item.downloads > 0 ? " · 下载 \(item.downloads) 次" : ""))
                            .font(.caption).foregroundStyle(.white.opacity(0.85))
                            .lineLimit(1)
                        // 下载按钮只跟正中间那张大卡走，贴在卡片下部内侧。
                        Button {
                            Task { await onDownload() }
                        } label: {
                            HStack {
                                Spacer()
                                if downloading {
                                    ProgressView().tint(.white)
                                } else {
                                    Label(downloaded ? "已下载" : "下载", systemImage: "arrow.down.circle")
                                        .foregroundStyle(.white)
                                        .font(.subheadline.weight(.semibold))
                                }
                                Spacer()
                            }
                            .padding(.vertical, 10)
                            .modifier(LiquidGlassBar())
                        }
                        .buttonStyle(StackPressBounceButtonStyle())
                        .disabled(downloading)
                    }
                    .padding(10)
                    .fontDesign(.rounded)
                }
                .frame(width: width, height: height)
                .opacity(contentOpacity)
            }
            // 首字：只有没封面图的卡才用首字顶着，有图的卡不显示字。
            if !hasImageCover && charOpacity > 0.02 {
                Text(String(item.title.prefix(1)))
                    .font(.title.bold())
                    .foregroundStyle(.white)
                    .opacity(charOpacity)
            }
        }
        .frame(width: width, height: height)
        .clipShape(RoundedRectangle(cornerRadius: radius))
        if isCenter {
            NavigationLink(value: item.id) {
                cardContent
            }
            .buttonStyle(.plain)
        } else {
            cardContent
                .contentShape(RoundedRectangle(cornerRadius: radius))
                .onTapGesture { onTapToCenter() }
        }
    }

    /// 封面：图就显示图，视频就播视频当封面，没图就透明（露底色）。
    @ViewBuilder
    private var coverView: some View {
        if !Self.isVideoPath(item.thumbnailURL), !item.thumbnailURL.isEmpty {
            CachedCoverImage(urlString: item.thumbnailURL)
        } else if let url = coverVideoURL {
            if playingVideo {
                InlineVideoCover(url: url)
            } else {
                Color.clear
            }
        } else {
            Color.clear
        }
    }

    static func isVideoPath(_ path: String) -> Bool {
        ["mp4", "mov", "m4v"].contains((path as NSString).pathExtension.lowercased())
    }

    /// 按标题取个固定色：小卡的底色，同一张每次都一样。
    static func color(for item: CatalogItem) -> Color {
        let hash = abs(item.id.hashValue)
        let hue = Double(hash % 360) / 360.0
        return Color(hue: hue, saturation: 0.55, brightness: 0.72)
    }
}

/// 点动特效（本文件自带一份：CatalogView 那份是 private，ImportView 也有自己那份）。
private struct StackPressBounceButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.90 : 1.0)
            .opacity(configuration.isPressed ? 0.65 : 1.0)
            .animation(.spring(response: 0.35, dampingFraction: 0.55), value: configuration.isPressed)
    }
}
