import SwiftUI

/// 目录列表模式的多列堆叠轮播（用户在 Muse 应用“目录堆叠轮播”里确认的设计）。
/// iPhone 竖屏两列，iPad 横屏六列、竖屏三列；每列是一竖列堆叠：正中间那张卡最大，
/// 带标题、副标题和下载按钮；往上下离中间越远卡片一级一级变小变窄，
/// 最后收成只露首字的细条，不是都一样小。
/// 滚动的手感：卡片层盖在 ScrollView 上面（ScrollView 收不到手势），
/// 这层自己接拖动手势——手指拖动卡片跟手走；松手时按松手速度滑行衰减
/// （指数减速，像网格页原生滚动的惯性：甩一下自己滑很远、慢慢停下），
/// 停稳后对齐到最近的锚点（偏移是 pitch 的整数倍，每列都正好有卡居中，
/// 两列大卡对齐在同一高度）。ScrollView 只剩透明占位和锚点，
/// 点小卡滑到中间、起步定到中间走它。卡片位置只由 scrollOffset 一个值算，
/// 不再跟 ScrollView 的偏移来回同步，松手那下不会跳。
/// 点小卡把它滑到中间（改滚动位置 id，ScrollView 自己带弹簧滑过去）。
/// 不滑动的时候卡片自己不动，不自动轮播。滚动中每过一张卡的边界响一声
/// 咯哒声，跟手走，不只停稳了才响。每张卡都显示自己的壁纸缩略图。

struct CatalogStackView: View {
    let items: [CatalogItem]
    @ObservedObject var favorites: FavoritesStore
    let isAdmin: Bool
    let adminBusy: Bool
    let isDownloaded: (CatalogItem) -> Bool
    let isDownloading: (CatalogItem) -> Bool
    let onDownload: (CatalogItem) async -> Void
    let onTogglePin: (CatalogItem) -> Void
    /// 原位展开详情：中间大卡封面跟详情大封面同位匹配。
    var heroNamespace: Namespace.ID? = nil
    var expandedSourceID: String = ""
    var onExpand: (CatalogItem, String) -> Void = { _, _ in }

    /// 滚动的偏移（点）：卡片位置只由它算（除以 pitch 得卡片单位）。
    /// 手指拖动、猛甩滑行、对齐、点小卡都直接改它，不再跟 ScrollView 的
    /// 偏移来回同步，松手那下不会跳。
    @State private var scrollOffset: CGFloat = 0
    /// 手指正在拖动时的拖动量（点）：拖动中卡片跟着它走，松手后并进 scrollOffset。
    /// 叠加层盖在 ScrollView 上面、ScrollView 收不到手势，滚动全靠这个手势驱动；
    /// 卡片按钮是 Button，点按照常走（不再用 allowsHitTesting(false) 拦掉整层）。
    @State private var dragOffset: CGFloat = 0
    /// 猛甩后的滑行：松手时的速度按指数衰减，卡片自己往前滑、越滑越慢，
    /// 停稳后对齐到最近的锚点；手指再按下来或点小卡就停掉它。
    /// 滑行跟着屏幕刷新走（TimelineView 每帧推一次），不是手动计时器，
    /// 滑起来不掉帧；拖动那块不动，手指拖还是跟手走。
    @State private var flingVelocity: CGFloat = 0
    @State private var flingLastDate: Date? = nil
    @State private var flingStartDate: Date? = nil
    @State private var flingActive: Bool = false
    /// 咯哒声上次响过的卡位：滚动中每过一张卡的边界响一声。
    @State private var lastTickIndex: Int? = nil
    /// 滚动位置 id（起步定到中间、点小卡滑到中间用；平时不碰它）。
    @State private var scrollID: Int? = nil

    init(items: [CatalogItem], favorites: FavoritesStore, isAdmin: Bool, adminBusy: Bool,
         isDownloaded: @escaping (CatalogItem) -> Bool, isDownloading: @escaping (CatalogItem) -> Bool,
         onDownload: @escaping (CatalogItem) async -> Void, onTogglePin: @escaping (CatalogItem) -> Void,
         heroNamespace: Namespace.ID? = nil, expandedSourceID: String = "",
         onExpand: @escaping (CatalogItem, String) -> Void = { _, _ in }) {
        self.items = items
        self.favorites = favorites
        self.isAdmin = isAdmin
        self.adminBusy = adminBusy
        self.isDownloaded = isDownloaded
        self.isDownloading = isDownloading
        self.onDownload = onDownload
        self.onTogglePin = onTogglePin
        self.heroNamespace = heroNamespace
        self.expandedSourceID = expandedSourceID
        self.onExpand = onExpand
        // 起步定到中间锚点（2 圈处），上下都能滑很远；空目录不设。
        _scrollID = State(initialValue: items.isEmpty ? nil : items.count * 2)
    }

    private var columnCount: Int {
        // iPad 横屏 6 列、竖屏 3 列（V3.0 用户定）；iPhone 2 列。
        if UIDevice.current.userInterfaceIdiom == .pad {
            return UIScreen.main.bounds.width > UIScreen.main.bounds.height ? 6 : 3
        }
        return 2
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
                // 滑行跟屏幕刷新走：TimelineView 每帧给一个时间，
                // advanceFling 按真实时间差推滑行，不掉帧。
                TimelineView(.animation(paused: !flingActive)) { timeline in
                    ZStack(alignment: .top) {
                    // 滚动层：只放透明占位 + 锚点（点小卡滑到中间、起步定到中间用），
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
                    }
                    .scrollPosition(id: $scrollID, anchor: .top)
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
                        flingActive = false
                        var t = Transaction()
                        t.disablesAnimations = true
                        withTransaction(t) { scrollID = newCount * 2 }
                    }
                    // 卡片层：固定盖在滚动层上面，位置只由 scrollOffset 算，
                    // 不跟 ScrollView 的内容一起动，猛甩也不会被带出屏幕。
                    // 这层自己接拖动手势（叠加层盖住 ScrollView，它收不到手势，
                    // 滚动全靠这个手势驱动；卡片按钮是 Button，点按照常走，
                    // 不再整层关点按）。松手时按松手速度滑行衰减、停稳后对齐锚点，
                    // 手感跟网格页的原生滚动一样：甩一下自己滑很远、慢慢停下，
                    // 停下时两列大卡对齐在同一高度。
                    HStack(alignment: .top, spacing: gap) {
                        ForEach(0..<cols, id: \.self) { column in
                            stackColumn(column, width: colW, height: geo.size.height)
                        }
                    }
                    .padding(.horizontal, pad)
                    .frame(maxWidth: .infinity, alignment: .top)
                    // 注意：这里必须用 highPriorityGesture，不能用普通 gesture——
                    // 中间那张大卡是按钮（点开原位展开详情），小卡和按钮也都
                    // 是可点的；普通 gesture 抢不过它们，按住拖不动、松手就直接
                    // 进了详情页。highPriorityGesture 让拖动优先：手指一动卡片就
                    // 跟手走；只点不拖时拖动不激活，点按照常进详情页/滑到中间。
                    .highPriorityGesture(
                        DragGesture(minimumDistance: 2)
                            .onChanged { value in
                                // 手指再按下来：正在滑行就停掉，卡片跟手指走。
                                flingActive = false
                                dragOffset = value.translation.height
                            }
                            .onEnded { value in
                                // 松手：拖动量并进 scrollOffset（显示位置不动），
                                // 再按松手速度滑行；慢拖直接对齐。
                                let startOffset = displayOffset
                                dragOffset = 0
                                scrollOffset = startOffset
                                flingActive = false
                                let releaseVelocity = -value.velocity.height
                                if abs(releaseVelocity) < 80 {
                                    snapToNearestAnchor(pitch: pitch, viewportHeight: geo.size.height)
                                } else {
                                    // 猛甩：记下松手速度和时间，滑行由 TimelineView
                                    // 跟着屏幕刷新一帧帧推（见 advanceFling），
                                    // 不是手动计时器，滑起来不掉帧。
                                    flingVelocity = releaseVelocity
                                    flingLastDate = Date()
                                    flingStartDate = Date()
                                    flingActive = true
                                }
                            }
                    )
                }
                // 滑行推进：TimelineView 每帧给一个新时间，advanceFling
                // 按真实时间差推滑行（速度指数衰减），跟屏幕刷新同步。
                .onChange(of: timeline.date) { _, newDate in
                    advanceFling(now: newDate, pitch: pitch, viewportHeight: geo.size.height)
                }
                // 咯哒声：显示偏移每过一张卡的边界响一声（拖动、滑行、对齐都走这里）。
                .onChange(of: displayOffset) { _, newOffset in
                    let idx = Int(round(Double(newOffset / pitch)))
                    if lastTickIndex != idx {
                        lastTickIndex = idx
                        ClickSound.shared.play()
                    }
                }
            }
        }
    }
    .clipped()
    // 上下边渐隐：远处小卡条在顶栏下边和 dock 上边淡掉，
    // 不硬切一条贴着药丸，看起来乱（2026-12-18 截图）。
    .mask {
        LinearGradient(
            stops: [.init(color: .clear, location: 0),
                    .init(color: .black, location: 0.07),
                    .init(color: .black, location: 0.93),
                    .init(color: .clear, location: 1)],
            startPoint: .top, endPoint: .bottom)
    }
}

    /// 显示用的滚动偏移：平时就是 scrollOffset，手指拖动时再减去拖动量
    /// （往上拖 translation 是负，减负等于往上加，卡片跟着手指往上走）。
    private var displayOffset: CGFloat { scrollOffset - dragOffset }

    /// ScrollView 够得着的最远锚点：内容高 4 圈，视口高 H，最远偏移是内容高 - H；
    /// 锚点是 pitch 的整数倍，超过这个的锚点 ScrollView 顶不到，落点会差半张卡。
    private func maxAnchor(pitch: CGFloat, viewportHeight: CGFloat) -> Int {
        let n = max(items.count, 1)
        guard pitch > 0 else { return 0 }
        let contentHeight = CGFloat(n) * pitch * 4
        let reachable = contentHeight - viewportHeight
        guard reachable > 0 else { return 0 }
        return max(0, min(n * 4 - 1, Int(floor(reachable / pitch))))
    }

    /// 松手/滑停后对齐到最近的锚点：偏移是 pitch 的整数倍时，每列都正好有卡居中，
    /// 两列大卡对齐在同一高度。锚点夹在 ScrollView 够得着的范围里，
    /// 免得 ScrollView 顶到内容边、落点差半张卡。
    private func snapToNearestAnchor(pitch: CGFloat, viewportHeight: CGFloat) {
        guard pitch > 0 else { return }
        let maxA = maxAnchor(pitch: pitch, viewportHeight: viewportHeight)
        let anchor = max(0, min(maxA, Int(round(Double(scrollOffset / pitch)))))
        withAnimation(.spring(response: 0.35, dampingFraction: 0.9)) {
            scrollOffset = CGFloat(anchor) * pitch
            scrollID = anchor
        }
    }

    /// 滑行推进（跟屏幕刷新走）：TimelineView 每帧给一个时间，
    /// 按真实时间差推滑行，速度指数衰减（跟原来手动计时器一样的
    /// 物理：速度、衰减 0.7 秒、停下条件），只是计时换成跟屏幕
    /// 刷新同步，滑起来不掉帧。速度小了、超时 3 秒、到边就停下对齐。
    /// 拖动那块不动，手指拖还是跟手走；堆叠样子一点没变。
    private func advanceFling(now: Date, pitch: CGFloat, viewportHeight: CGFloat) {
        guard flingActive, let last = flingLastDate, let start = flingStartDate else { return }
        let dt = min(max(now.timeIntervalSince(last), 0.001), 0.05)
        flingLastDate = now
        if now.timeIntervalSince(start) > 3.0 {
            flingActive = false
            snapToNearestAnchor(pitch: pitch, viewportHeight: viewportHeight)
            return
        }
        var offset = scrollOffset
        offset += flingVelocity * CGFloat(dt)
        flingVelocity *= CGFloat(exp(-dt / 0.7))
        let hi = CGFloat(maxAnchor(pitch: pitch, viewportHeight: viewportHeight)) * pitch
        if offset > hi {
            flingActive = false
            scrollOffset = hi
            snapToNearestAnchor(pitch: pitch, viewportHeight: viewportHeight)
            return
        }
        if offset < 0 {
            flingActive = false
            scrollOffset = 0
            snapToNearestAnchor(pitch: pitch, viewportHeight: viewportHeight)
            return
        }
        scrollOffset = offset
        if abs(flingVelocity) <= 80 {
            flingActive = false
            snapToNearestAnchor(pitch: pitch, viewportHeight: viewportHeight)
        }
    }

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
        let maxA = maxAnchor(pitch: pitch, viewportHeight: H)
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
                    onTapToCenter: { centerCard(card.item, in: column, pitch: pitch, maxAnchor: maxA) },
                    heroNamespace: heroNamespace,
                    heroID: "stack-\(column)-\(card.item.id)",
                    heroHidden: expandedSourceID == "stack-\(column)-\(card.item.id)",
                    onExpand: { onExpand(card.item, "stack-\(column)-\(card.item.id)") }
                )
                .position(x: colW / 2, y: card.centerY)
            }
        }
        .frame(width: colW, height: H)
    }

    /// 点小卡把它滑到中间：算离当前最近的那一次出现，改滚动位置 id，
    /// ScrollView 自己带弹簧滑过去（原生手感），路上每过一张卡响一声。
    /// 卡片位置也一起带弹簧过去（位置只由 scrollOffset 算，不再等 ScrollView 回报）。
    private func centerCard(_ item: CatalogItem, in column: Int, pitch: CGFloat, maxAnchor: Int) {
        guard pitch > 0, let idx = items.firstIndex(where: { $0.id == item.id }) else { return }
        let n = items.count
        guard n > 0 else { return }
        flingActive = false
        let cur = offset(for: column, pitch: pitch)
        var delta = (Double(idx) - cur).truncatingRemainder(dividingBy: Double(n))
        if delta > Double(n) / 2 { delta -= Double(n) }
        if delta < -Double(n) / 2 { delta += Double(n) }
        // 当前滚动位置（卡片单位）+ 要走的张数（偶数列顺着走、奇数列反着走），夹在锚点范围里。
        let curAnchor = Int(round(Double(scrollOffset / pitch)))
        let target = max(0, min(maxAnchor, curAnchor + Int(round(dir(column) * delta))))
        withAnimation(.spring(response: 0.4, dampingFraction: 0.95)) {
            scrollOffset = CGFloat(target) * pitch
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
/// 中间卡点整张原位展开详情（和网格卡片一样，里面下载/红心/图钉是独立按钮）；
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
    var heroNamespace: Namespace.ID? = nil
    var heroID: String = ""
    var heroHidden: Bool = false
    var onExpand: () -> Void = {}

    @State private var playingVideo = false
    @State private var heartBurst = false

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
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .fill(Self.color(for: item))
                .frame(width: width, height: height)
            // 封面：每张卡都显示自己的壁纸缩略图，不只中间那张才有图。
            // 中间大卡的封面跟详情大封面同位匹配，点开从原位放大。
            heroCoverView
                .frame(width: width, height: height)
                .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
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
                .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
                .opacity(contentOpacity)
            }
            // 顶部按钮 + 底部标题/副标题/下载（贴近中间时显）。
            if contentOpacity > 0.02 {
                VStack {
                    HStack {
                        // 收藏心在左上角，播放键仍在右上角。
                        Button {
                            let adding = !favorites.isFavorite(item.id)
                            withAnimation(.spring(response: 0.35, dampingFraction: 0.55)) {
                                favorites.toggle(item.id)
                            }
                            PolishHaptic.tap()
                            if adding {
                                heartBurst = true
                                DispatchQueue.main.asyncAfter(deadline: .now() + 0.65) {
                                    heartBurst = false
                                }
                            }
                        } label: {
                            Image(systemName: favorites.isFavorite(item.id) ? "heart.fill" : "heart")
                                .font(.system(size: 14))
                                .foregroundStyle(favorites.isFavorite(item.id) ? .red : .white)
                                .contentTransition(.symbolEffect(.replace))
                                .scaleEffect(favorites.isFavorite(item.id) ? 1.15 : 1)
                                .overlay { if heartBurst { HeartBurstView() } }
                        }
                        .buttonStyle(StaticCardRoundButtonStyle(size: 36))
                        .accessibilityLabel(favorites.isFavorite(item.id) ? "取消收藏 \(item.title)" : "收藏 \(item.title)")
                        Spacer()
                        if isAdmin {
                            Button(action: onTogglePin) {
                                Image(systemName: item.pinned ? "pin.fill" : "pin")
                                    .foregroundStyle(.white)
                            }
                            .buttonStyle(RoundGlassButtonStyle())
                            .disabled(adminBusy)
                        }
                        // 播放键在右上角：点一下播一遍，再点停住回到封面；
                        // 播完自己停、回到封面，播放图标再现，不循环。
                        if coverVideoURL != nil {
                            Button {
                                withAnimation(.spring(response: 0.35, dampingFraction: 0.7)) {
                                    playingVideo.toggle()
                                }
                                PolishHaptic.tap()
                            } label: {
                                Image(systemName: playingVideo ? "pause.fill" : "play.fill")
                                    .font(.system(size: 14))
                                    .foregroundStyle(.white)
                            }
                            .buttonStyle(StaticCardRoundButtonStyle(size: 36))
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
                        // 下载药丸只跟正中间那张大卡走，老位置（卡片下部居中）不变，
                        // 宽度只刚包住字，不再整条拉满。
                        HStack {
                            Spacer()
                            Button {
                                Task { await onDownload() }
                            } label: {
                                Group {
                                    // 下载按钮只要字不要图标（哥哥 2026-12-18 定）。
                                    if downloading {
                                        Text("下载中").font(.subheadline.weight(.semibold))
                                            .foregroundStyle(.white)
                                    } else if downloaded {
                                        Text("已下载")
                                            .foregroundStyle(.green)
                                            .font(.subheadline.weight(.semibold))
                                    } else {
                                        Text("下载")
                                            .foregroundStyle(.white)
                                            .font(.subheadline.weight(.semibold))
                                    }
                                }
                                .contentTransition(.symbolEffect(.replace))
                                .padding(.horizontal, 16)
                                .padding(.vertical, 10)
                                .modifier(StaticDownloadPill())
                            }
                            .buttonStyle(.plain)
                            .disabled(downloading)
                            .accessibilityLabel(downloading ? "正在下载 \(item.title)" : (downloaded ? "已下载 \(item.title)，点按重新下载" : "下载 \(item.title)"))
                            Spacer()
                        }
                    }
                    .padding(10)
                    .fontDesign(.rounded)
                }
                .frame(width: width, height: height)
                .opacity(contentOpacity)
                // 近乎隐形的邻卡按钮不吃点击，点小卡才能居中。
                .allowsHitTesting(isCenter)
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
        .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
        .onChange(of: isCenter) { _, center in
            if !center { playingVideo = false }
        }
        .onChange(of: heroHidden) { _, hidden in
            if hidden { playingVideo = false }
        }
        if isCenter {
            // 点中间大卡原位展开详情；卡内爱心/播放/下载是独立按钮不展开。
            Button(action: onExpand) {
                cardContent
            }
            .buttonStyle(.plain)
            .accessibilityLabel("展开 \(item.title) 详情")
        } else {
            cardContent
                .contentShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
                .onTapGesture { onTapToCenter() }
        }
    }

    /// 中间大卡封面同位匹配；展开期间原卡封面藏起来，关闭缩回再露。
    @ViewBuilder
    private var heroCoverView: some View {
        if isCenter, let heroNamespace, !heroHidden {
            coverView.matchedGeometryEffect(id: heroID, in: heroNamespace)
        } else {
            coverView.opacity(heroHidden ? 0 : 1)
        }
    }

    /// 封面：默认只显示静态封面，点了右上播放键才播一遍预览（不循环），
    /// 播完停住回到封面样子；封面本身是视频、没静态图时停在首帧当封面，不自动播。
    @ViewBuilder
    private var coverView: some View {
        if playingVideo, let url = coverVideoURL {
            ZStack {
                if hasImageCover {
                    CachedCoverImage(urlString: item.thumbnailURL)
                }
                InlineVideoCover(url: url, autoPlay: true) { playingVideo = false }
            }
        } else if hasImageCover {
            CachedCoverImage(urlString: item.thumbnailURL)
        } else if let url = coverVideoURL {
            InlineVideoCover(url: url, autoPlay: false)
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
