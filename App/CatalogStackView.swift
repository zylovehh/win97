import SwiftUI

/// 目录列表模式的多列堆叠轮播（用户在 Muse 应用“目录堆叠轮播”里确认的设计）。
/// iPhone 竖屏两列，iPad 三列；每列是一竖列堆叠：正中间那张卡最大，
/// 带标题、副标题和下载按钮；往上下离中间越远卡片一级一级变小变窄，
/// 最后收成只露首字的细条，不是都一样小。
/// 滚动是原生的：一个 ScrollView（内容是 4 圈高的透明占位）提供手指拖、
/// 猛甩惯性、自然减速和回弹，跟网格页一模一样的手感；卡片列固定在
/// 屏幕上（offset 抵掉滚动），位置由滚动偏移算，偶数列和奇数列反方向走。
/// 点小卡把它滑到中间（改滚动位置 id，ScrollView 自己带弹簧滑过去）。
/// 不滑动的时候卡片自己不动，不自动轮播。滚动中每过一张卡的边界响一声
/// 咯哒声，跟手走，不只停稳了才响。每张卡都显示自己的壁纸缩略图。

/// 滚动偏移的传递键（内容顶部在 ScrollView 坐标系里的 minY，取负就是 contentOffset.y）。
/// iOS 17 就能用；onScrollGeometryChange 要 iOS 18，App 最低 iOS 17，用不了。
private struct StackScrollOffsetKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = nextValue() }
}

struct CatalogStackView: View {
    let items: [CatalogItem]
    @ObservedObject var favorites: FavoritesStore
    let isAdmin: Bool
    let adminBusy: Bool
    let isDownloaded: (CatalogItem) -> Bool
    let isDownloading: (CatalogItem) -> Bool
    let onDownload: (CatalogItem) async -> Void
    let onTogglePin: (CatalogItem) -> Void

    /// 原生滚动的偏移（点）：ScrollView 内容顶部的 GeometryReader 量出来，
    /// 卡片位置由它算（除以 pitch 得卡片单位）。手指拖、猛甩、回弹全是
    /// 原生 UIScrollView 的手感，跟网格页一模一样。
    @State private var scrollOffset: CGFloat = 0
    /// 手指正在拖动时的拖动量（点）：拖动中卡片跟着它走，松手后并进 scrollOffset。
    /// 叠加层盖在 ScrollView 上面、ScrollView 收不到手势，滚动全靠这个手势驱动；
    /// 卡片按钮是 Button，点按照常走（不再用 allowsHitTesting(false) 拦掉整层）。
    @State private var dragOffset: CGFloat = 0
    @State private var isDragging: Bool = false
    /// 咯哒声上次响过的卡位：滚动中每过一张卡的边界响一声。
    @State private var lastTickIndex: Int? = nil
    /// 滚动位置 id（起步定到中间、点小卡滑到中间用；平时不碰它）。
    @State private var scrollID: Int? = nil

    init(items: [CatalogItem], favorites: FavoritesStore, isAdmin: Bool, adminBusy: Bool,
         isDownloaded: @escaping (CatalogItem) -> Bool, isDownloading: @escaping (CatalogItem) -> Bool,
         onDownload: @escaping (CatalogItem) async -> Void, onTogglePin: @escaping (CatalogItem) -> Void) {
        self.items = items
        self.favorites = favorites
        self.isAdmin = isAdmin
        self.adminBusy = adminBusy
        self.isDownloaded = isDownloaded
        self.isDownloading = isDownloading
        self.onDownload = onDownload
        self.onTogglePin = onTogglePin
        // 起步定到中间锚点（2 圈处），上下都能滑很远；空目录不设。
        _scrollID = State(initialValue: items.isEmpty ? nil : items.count * 2)
    }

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
            let pitch = nominalPitch(colW: colW)
            let n = max(items.count, 1)
            let cycle = CGFloat(n) * pitch
            let contentHeight = cycle * 4
            ScrollViewReader { scrollProxy in
                ZStack(alignment: .top) {
                    // 滚动层：只放透明占位 + 锚点（提供手指拖、猛甩惯性、回弹和滚动位置），
                    // 卡片不在里面，不会被滚动带走，猛甩也不会出现空白。
                    ScrollView(.vertical, showsIndicators: false) {
                        ZStack(alignment: .top) {
                            Color.clear.frame(height: contentHeight)
                            // 每 pitch 一个锚点（点小卡滑到中间、起步定到中间用；平时看不见）。
                            ForEach(0..<(n * 4), id: \.self) { i in
                                Color.clear
                                    .frame(width: 1, height: 1)
                                    .id(i)
                                    .position(x: 1, y: CGFloat(i) * pitch)
                            }
                        }
                        .background(
                            GeometryReader { proxy in
                                Color.clear.preference(
                                    key: StackScrollOffsetKey.self,
                                    value: proxy.frame(in: .named("stackScroll")).minY
                                )
                            }
                        )
                    }
                    .coordinateSpace(name: "stackScroll")
                    .scrollPosition(id: $scrollID, anchor: .top)
                    // 滚动偏移从内容顶部的 minY 取负（卡片在固定层里，不会被滚动带走，
                    // 信号慢半拍也只是位置晚一点跟上，不会空屏）。
                    // 手指拖动时不理这个信号：滚动全靠拖动手势驱动，ScrollView 的
                    // 旧偏移会把 dragOffset 顶回去、卡片抖。
                    .onPreferenceChange(StackScrollOffsetKey.self) { minY in
                        guard !isDragging else { return }
                        let offset = -minY
                        scrollOffset = offset
                        // 每过一张卡的边界响一声。
                        let idx = Int(round(Double(offset / pitch)))
                        if lastTickIndex != idx {
                            lastTickIndex = idx
                            ClickSound.shared.play()
                        }
                    }
                    .onAppear {
                        ClickSound.shared.prepare()
                        // 兜底：万一滚动位置没在起步时定到中间，这里无动画跳过去
                        // （布局按圈循环，跳过去画面一模一样）。
                        if let id = scrollID {
                            var t = Transaction()
                            t.disablesAnimations = true
                            withTransaction(t) { scrollProxy.scrollTo(id, anchor: .top) }
                        }
                    }
                    .onChange(of: items.count) { _, newCount in
                        // 目录刚拉到（条数从 0 变成 N）：无动画跳到中间锚点，
                        // 布局是按圈循环的，跳过去画面一模一样，只是上下都能滑了。
                        guard newCount > 0 else { return }
                        var t = Transaction()
                        t.disablesAnimations = true
                        withTransaction(t) { scrollID = newCount * 2 }
                    }
                    // 卡片层：固定盖在滚动层上面，位置只由 scrollOffset 算，
                    // 不跟 ScrollView 的内容一起动，猛甩也不会被带出屏幕。
                    // 这层自己接拖动手势：手指拖动直接改卡片位置（displayOffset），
                    // 松手并进 scrollOffset、ScrollView 再跟过去对齐；
                    // 卡片按钮是 Button，点按照常走（不再整层关点按）。
                    HStack(alignment: .top, spacing: gap) {
                        ForEach(0..<cols, id: \.self) { column in
                            stackColumn(column, width: colW, height: geo.size.height)
                        }
                    }
                    .padding(.horizontal, pad)
                    .frame(maxWidth: .infinity, alignment: .top)
                    .gesture(
                        DragGesture(minimumDistance: 2)
                            .onChanged { value in
                                isDragging = true
                                dragOffset = value.translation.height
                                // 拖动中每过一张卡的边界响一声。
                                let idx = Int(round(Double(displayOffset / pitch)))
                                if lastTickIndex != idx {
                                    lastTickIndex = idx
                                    ClickSound.shared.play()
                                }
                            }
                            .onEnded { value in
                                // 并进 scrollOffset，再让 ScrollView 跟过去对齐
                                // （最近的锚点，带弹簧，卡片落稳）。
                                let target = displayOffset
                                dragOffset = 0
                                isDragging = false
                                scrollOffset = target
                                let anchor = max(0, min(n * 4 - 1, Int(round(Double(target / pitch)))))
                                withAnimation(.spring(response: 0.4, dampingFraction: 0.9)) {
                                    scrollID = anchor
                                }
                            }
                    )
                }
            }
        }
        .clipped()
    }

    /// 显示用的滚动偏移：平时就是 scrollOffset，手指拖动时再减去拖动量
    /// （往上拖 translation 是负，减负等于往上加，卡片跟着手指往上走）。
    private var displayOffset: CGFloat { scrollOffset - dragOffset }

    /// 列 c 的当前偏移（卡片单位）：滚动偏移除以 pitch，偶数列 +、奇数列 -，
    /// 两列永远反方向走；phase 是整数（c*2），偏移到整数时每列都正好有卡居中。
    private func offset(for column: Int, pitch: CGFloat) -> Double {
        guard pitch > 0 else { return phase(column) }
        return dir(column) * Double(displayOffset / pitch) + phase(column)
    }

    /// 滚动换算用的名义 pitch（点/卡）：中间卡与邻卡中心距，滚动时 1:1。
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

    /// 一列：卡片按布局绝对定位；滚动是外层 ScrollView 的事，这里不管手势。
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
    }

    /// 点小卡把它滑到中间：算离当前最近的那一次出现，改滚动位置 id，
    /// ScrollView 自己带弹簧滑过去（原生手感），路上每过一张卡响一声。
    private func centerCard(_ item: CatalogItem, in column: Int, pitch: CGFloat) {
        guard pitch > 0, let idx = items.firstIndex(where: { $0.id == item.id }) else { return }
        let n = items.count
        guard n > 0 else { return }
        let cur = offset(for: column, pitch: pitch)
        var delta = (Double(idx) - cur).truncatingRemainder(dividingBy: Double(n))
        if delta > Double(n) / 2 { delta -= Double(n) }
        if delta < -Double(n) / 2 { delta += Double(n) }
        // 当前滚动位置（卡片单位）+ 要走的张数（偶数列顺着走、奇数列反着走），夹在锚点范围里。
        let curAnchor = Int(round(Double(scrollOffset / pitch)))
        let target = max(0, min(n * 4 - 1, curAnchor + Int(round(dir(column) * delta))))
        withAnimation(.spring(response: 0.4, dampingFraction: 0.95)) {
            scrollID = target
        }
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

    /// 封面：图就显示图，视频就播视频当封面（跟网格卡片一样，默认就播，
    /// 不播就露底色、只剩首字，看着像坏掉的粉块），没图没视频才透明。
    @ViewBuilder
    private var coverView: some View {
        if !Self.isVideoPath(item.thumbnailURL), !item.thumbnailURL.isEmpty {
            CachedCoverImage(urlString: item.thumbnailURL)
        } else if let url = coverVideoURL {
            InlineVideoCover(url: url)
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
