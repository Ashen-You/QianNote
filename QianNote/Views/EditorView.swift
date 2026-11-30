import SwiftUI
import PencilKit
import PhotosUI
import UIKit

struct EditorView: View {
    @EnvironmentObject private var store: NoteStore
    @Environment(\.dismiss) private var dismiss
    /// 系统撤销管理器：三指滑动 / 摇一摇 / 外接键盘 ⌘Z 都经由它触发
    @Environment(\.undoManager) private var undoManager
    /// iPhone（紧凑宽度）走另一套排版：顶栏精简、工具栏贴底、页面列表改成弹窗
    @Environment(\.horizontalSizeClass) private var sizeClass

    let noteID: UUID

    @StateObject private var tools = ToolStore()
    @StateObject private var controllers = CanvasControllerPool()
    /// 连续滚动模式的整本撤销历史（共享画布不经过单页 CanvasController）
    @StateObject private var continuousUndo = ContinuousInkUndoHandle()
    @State private var pageIndex = 0
    @State private var showPagePanel = true
    @State private var showRename = false
    @State private var renameText = ""
    @State private var sheet: EditorSheet?
    @State private var errorMessage: String?

    /// 沉浸式全屏：隐藏顶栏 / 底栏 / 工具栏 / 缩略图，页面铺满整屏
    @State private var immersive = false
    /// 全屏时按宽度还是按高度适配
    @State private var fitToWidth = false
    /// 工具面板（颜色 / 粗细）是否展开。默认关闭：默认工具是「手拖」，没有颜色可调
    @State private var showPalette = false
    /// 左侧工具栏是否显示（浮层，可收起让页面整块可用）
    @AppStorage("editor.showToolRail") private var showRail = true
    @State private var showPhotoPicker = false
    @State private var photoItem: PhotosPickerItem?
    /// 手势操作后的短暂提示（两指撤销 / 三指重做）
    @State private var toast: String?
    @State private var toastTask: Task<Void, Never>?

    /// 用户缩放倍率（1 = 适配整页）
    @State private var zoom: CGFloat = 1
    /// UI 测试探针（仅 -uiTestProbe 启动时有内容）
    @StateObject private var inkProbe = InkProbe.shared
    /// 缩放后的平移量（点）
    @State private var pan: CGSize = .zero
    /// 纯手拖：1× 时上下拖动累积的位移，用来翻页
    @State private var swipeAccum: CGFloat = 0
    /// 多页纵向连续滚动（衔接滚动）：所有页在一个纵向列表里无缝排布。
    /// 默认开启；关闭时回到单页视图（可缩放、上下拖动翻页）。
    @State private var continuous = true
    /// 程序跳页（点缩略图/底栏）时置位，避免滚动到位的 onAppear 再反过来触发 scrollTo 形成回环
    @State private var isProgrammaticScroll = false
    /// 连续滚动模式下整本笔记的墨迹（全局坐标，第 i 页原点在 y = i * pageHeight）。
    /// 这块画布是唯一的书写层，所以笔可以跨页连续画。
    @State private var sharedInk = PKDrawing()
    /// 外部替换 sharedInk 的版本号。画布靠它决定要不要回写，
    /// 不用每次 SwiftUI 刷新都序列化整本 drawing 做字节比较。
    @State private var sharedInkRevision = 0
    /// 整本墨迹是否已经从磁盘加载完成。
    /// 加载期间禁止书写：合并结果回填画布时会把这段时间写下的笔画覆盖掉。
    @State private var inkLoaded = false
    /// 异步加载的代号，快速切页 / 插页时只认最后一次
    @State private var inkLoadToken = 0
    /// 连续滚动模式下的可视页；页面背景靠它决定要不要渲染 PDF 底图
    @StateObject private var visiblePage = VisiblePageModel()

    enum EditorSheet: Identifiable {
        case share(URL)
        case paper
        case pages

        var id: String {
            switch self {
            case .share(let url): return "share-\(url.absoluteString)"
            case .paper: return "paper"
            case .pages: return "pages"
            }
        }
    }

    private var note: Note? { store.note(id: noteID) }

    /// 多页且开着连续滚动时，书写层是整本共享画布
    private var isContinuousCanvas: Bool {
        continuous && (note?.pages.count ?? 0) > 1
    }

    private var inkCanUndo: Bool {
        isContinuousCanvas ? continuousUndo.canUndo : controllers.canUndo
    }

    private var inkCanRedo: Bool {
        isContinuousCanvas ? continuousUndo.canRedo : controllers.canRedo
    }

    private var compact: Bool { sizeClass == .compact }

    var body: some View {
        ZStack {
            Theme.editorBackdrop.ignoresSafeArea()

            if let note {
                workspace(note)
            } else {
                VStack(spacing: 10) {
                    Image(systemName: "trash")
                        .font(.largeTitle)
                        .foregroundStyle(.secondary)
                    Text("这本笔记已被删除")
                        .foregroundStyle(.secondary)
                }
            }
        }
        .ignoresSafeArea(.keyboard, edges: .bottom)
        .navigationBarBackButtonHidden(true)
        .toolbar(.hidden, for: .navigationBar)
        .overlay(alignment: .top) {
            topBar
                .opacity(immersive ? 0 : 1)
                .allowsHitTesting(!immersive)
        }
        .overlay(alignment: .bottom) {
            bottomBar
                .opacity(immersive ? 0 : 1)
                .allowsHitTesting(!immersive)
        }
        // UI 测试探针：把画布真实状态（笔画数 / 墨迹包围盒）暴露成一个无障碍元素，
        // 测试读一次 a11y 就能判断"写没写上"，不必截全屏图数像素。
        // 只有带 -uiTestProbe 启动时才存在，正式运行时这块视图根本不渲染。
        .overlay(alignment: .topLeading) {
            if InkProbe.enabled {
                Text(inkProbe.text)
                    .font(.system(size: 1))
                    .frame(width: 1, height: 1)
                    .opacity(0.01)
                    .allowsHitTesting(false)
                    .accessibilityIdentifier("inkProbe")
                // 菜单里的 Toggle 状态读不可靠，测试直接读这里：
                // 值就是当前真正生效的模式（多页 + 连续滚动）
                Text("continuous=\(continuous && (note?.pages.count ?? 0) > 1 ? 1 : 0)")
                    .font(.system(size: 1))
                    .frame(width: 1, height: 1)
                    .opacity(0.01)
                    .allowsHitTesting(false)
                    .accessibilityIdentifier("modeProbe")
            }
        }
        .overlay {
            if immersive, let note {
                immersiveControls(note)
                    .transition(.opacity)
            }
        }
        .photosPicker(isPresented: $showPhotoPicker, selection: $photoItem, matching: .images)
        .onChange(of: photoItem) { _, newValue in
            guard let newValue else { return }
            Task { @MainActor in
                if let data = try? await newValue.loadTransferable(type: Data.self) {
                    insertImage(data)
                }
                photoItem = nil
            }
        }
        .sheet(item: $sheet) { item in
            switch item {
            case .share(let url):
                ShareSheet(items: [url])
            case .paper:
                paperSheet
            case .pages:
                if let note {
                    PageGridSheet(note: note, pageIndex: $pageIndex)
                }
            }
        }
        .alert("重命名笔记", isPresented: $showRename) {
            TextField("标题", text: $renameText)
            Button("取消", role: .cancel) {}
            Button("保存") { store.rename(noteID, to: renameText) }
        }
        .overlay(alignment: .bottom) {
            VStack(spacing: 8) {
                if let toast {
                    toastBadge(toast)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
                if let errorMessage {
                    ErrorBanner(message: errorMessage) { self.errorMessage = nil }
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .padding(.bottom, 96)
        }
        .animation(.easeInOut(duration: 0.2), value: errorMessage)
        .animation(.easeInOut(duration: 0.18), value: toast)
        .onDisappear {
            store.markUpdated(noteID)
        }
    }

    // MARK: - 主工作区

    private func workspace(_ note: Note) -> some View {
        HStack(spacing: 0) {
            Group {
                if continuous && note.pages.count > 1 {
                    continuousArea(note)
                } else {
                    pageArea(note)
                }
            }
            // 面板打开时，页面压一层轻遮罩：视觉上退到下一层，且不吃触摸（Pencil 照常书写）
            .overlay { paletteScrim }

            // 手机宽度放不下右侧那一竖条，改成底部工具栏里的「页面」按钮弹窗
            if showPagePanel && !immersive && !compact {
                PageStripView(note: note, pageIndex: $pageIndex)
                    .frame(width: 118)
                    .padding(.trailing, 10)
                    .transition(.move(edge: .trailing).combined(with: .opacity))
            }
        }
        // 工具栏和工具面板都浮在页面之上，不再挤占画布宽度（以前工具栏是 HStack 成员，一展开就少 70pt）
        .overlay(alignment: .leading) { railFloating }
        // 注意要挂在 padding 之前：挂在后面时 overlay 的范围是整块屏幕，面板顶部会被顶栏压住
        .overlay(alignment: compact ? .bottom : .leading) { paletteFloating }
        .padding(.top, immersive ? 0 : (compact ? 58 : 70))
        .padding(.bottom, immersive ? 0 : (compact ? 74 : 84))
        .animation(.easeInOut(duration: 0.24), value: immersive)
        .onAppear {
            pageIndex = min(pageIndex, max(note.pages.count - 1, 0))
            visiblePage.index = pageIndex
            controllers.systemUndoManager = undoManager
            if let page = note.pages[safe: pageIndex] {
                controllers.activate(page.id)
            }
        }
        .onChange(of: pageIndex) { _, newValue in
            visiblePage.index = newValue
            if let page = note.pages[safe: newValue] {
                controllers.activate(page.id)
            } else {
            }
        }
        .onChange(of: note.pages.count) { _, newCount in
            if pageIndex >= newCount {
                pageIndex = max(0, newCount - 1)
            }
        }
    }

    // MARK: - 工具栏浮层

    /// 工具栏宽 58 + 左边距 12；面板贴在它右侧再留 8
    private let railWidth: CGFloat = 58
    private let railInset: CGFloat = 12

    /// 整页（全屏）模式下也用同一套工具栏和面板。
    /// 之前全屏有一份单独的窄胶囊（只有七支笔、没有手、没有颜色面板），
    /// 进出全屏时工具的排列和可用项都对不上，看起来像两套东西。
    @ViewBuilder
    private var railFloating: some View {
        // 手机上工具栏在底部（CompactToolBar），左边这条不出现
        if !compact {
            if showRail {
                railCard
                    .padding(.leading, immersive ? 8 : railInset)
                    .transition(.move(edge: .leading).combined(with: .opacity))
                    .zIndex(3)
            } else {
                railRevealTab
                    .padding(.leading, 4)
                    .transition(.opacity)
                    .zIndex(3)
            }
        }
    }

    /// 工具栏卡片：竖着放不下（横屏 / 小屏）时退化成可滚动，不再被容器直接切掉
    private var railCard: some View {
        GeometryReader { geo in
            ViewThatFits(in: .vertical) {
                railContent
                ScrollView(.vertical, showsIndicators: false) {
                    railContent
                }
                .scrollBounceBehavior(.basedOnSize)
            }
            .frame(width: railWidth, height: geo.size.height, alignment: .center)
        }
        .frame(width: railWidth)
    }

    private var railContent: some View {
        ToolRailView(tools: tools, showPalette: $showPalette) {
            withAnimation(.easeInOut(duration: 0.22)) { hideRail() }
        }
    }

    /// 收起之后留在屏幕左边缘的小把手，点一下把工具栏叫回来
    private var railRevealTab: some View {
        Button {
            withAnimation(.easeInOut(duration: 0.22)) { showRail = true }
        } label: {
            Image(systemName: "chevron.right")
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(Color.primary.opacity(0.5))
                .frame(width: 20, height: 54)
                .qianNoteGlassCapsule()
        }
        .buttonStyle(.plain)
        .accessibilityLabel("显示工具栏")
    }

    private func hideRail() {
        showPalette = false
        showRail = false
    }

    // MARK: - 工具面板浮层

    /// 面板卡片：外面留 12pt 给阴影，卡片左边缘正好贴着工具栏右侧（12 + 58 + 8）
    private var paletteCard: some View {
        ToolPaletteView(tools: tools)
            .padding(12)
    }

    /// 盖在页面上的浮层。用 ViewThatFits：放得下就按内容高度显示，
    /// 放不下（小屏 / 横屏）才退化成可滚动的面板，不再像以前那样被容器直接切掉。
    @ViewBuilder
    private var paletteFloating: some View {
        if compact {
            // 手机上从底部工具栏上方弹出，横向铺开更好点
            if showPalette {
                GeometryReader { geo in
                    ViewThatFits(in: .vertical) {
                        paletteCard
                        ScrollView(.vertical, showsIndicators: false) {
                            paletteCard
                        }
                        .scrollBounceBehavior(.basedOnSize)
                    }
                    .frame(width: 224, alignment: .leading)
                    .frame(maxHeight: geo.size.height, alignment: .bottom)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                }
                .padding(.leading, 10)
                .padding(.bottom, 8)
                .transition(.move(edge: .bottom).combined(with: .opacity))
                .zIndex(2)
            }
        } else if showPalette && showRail {
            GeometryReader { geo in
                ViewThatFits(in: .vertical) {
                    paletteCard
                    ScrollView(.vertical, showsIndicators: false) {
                        paletteCard
                    }
                    .scrollBounceBehavior(.basedOnSize)
                }
                .frame(width: 224, alignment: .leading)
                // 与竖向居中的工具栏并排时垂直居中对齐，看起来像从工具栏上「长」出来的一页
                .frame(maxHeight: geo.size.height, alignment: .center)
            }
            .padding(.leading, (immersive ? 8 : railInset) + railWidth + 4)
            .transition(.move(edge: .leading).combined(with: .opacity))
            .zIndex(2)
        }
    }

    /// 面板下面的遮盖层：左边深、向右淡出，做出「面板在上面、页面在下面」的层次。
    /// 面板打开时是模态的：点页面任意处（面板以外）就收起面板，比再回去点工具顺手。
    @ViewBuilder
    private var paletteScrim: some View {
        if !compact && showPalette && showRail {
            LinearGradient(colors: [Color.black.opacity(0.14),
                                    Color.black.opacity(0.04),
                                    .clear],
                           startPoint: .leading,
                           endPoint: .trailing)
                .contentShape(Rectangle())
                .onTapGesture { closePalette() }
                .transition(.opacity)
        } else if compact && showPalette {
            // 手机上面板从底部弹出，这里盖一层轻遮罩，点页面收起
            Color.black.opacity(0.16)
                .contentShape(Rectangle())
                .onTapGesture { closePalette() }
                .transition(.opacity)
        }
    }

    private func closePalette() {
        withAnimation(.easeInOut(duration: 0.2)) { showPalette = false }
    }

    private func pageArea(_ note: Note) -> some View {
        GeometryReader { geo in
            let pageWidth = CGFloat(max(note.pageWidth, 1))
            let pageHeight = CGFloat(max(note.pageHeight, 1))
            let inset: CGFloat = immersive ? 0 : (compact ? 8 : 24)
            let availableWidth = max(geo.size.width - inset, 1)
            let availableHeight = max(geo.size.height - inset, 1)
            let scaleToWidth = availableWidth / pageWidth
            let scaleToHeight = availableHeight / pageHeight
            // 全屏时可按宽度铺满（上下可滚动空间更大），否则取较小的那个保证整页可见
            let fit = max(0.1, immersive && fitToWidth ? scaleToWidth : min(scaleToWidth, scaleToHeight))
            let contentWidth = pageWidth * fit * zoom
            let contentHeight = pageHeight * fit * zoom

            NotePageView(note: note,
                         pageIndex: pageIndex,
                         tools: tools,
                         controller: controllers.controller(for: currentPageID(note)),
                         visiblePage: visiblePage,
                         pdfScale: pdfRenderScale(for: note.pageSize),
                         onPinch: { delta, focal in
                             applyPinch(delta, focal: focal,
                                        pageSize: note.pageSize, fit: fit, viewport: geo.size)
                         },
                         onPan: { delta in
                             applyPan(delta.scaled(by: fit * zoom),
                                      contentSize: CGSize(width: contentWidth, height: contentHeight),
                                      viewport: geo.size)
                         },
                         onDoubleTap: { focal in
                             toggleZoom(focal: focal, pageSize: note.pageSize, fit: fit, viewport: geo.size)
                         },
                         onPencilDoubleTap: {
                             tools.togglePencilEraser()
                         },
                         shapeRecognition: tools.shapeRecognition,
                         onPenMove: { point in
                             followPen(point, pageSize: note.pageSize, fit: fit, viewport: geo.size)
                         },
                         onUndoTap: { gestureUndo(currentPageID(note)) },
                         onRedoTap: { gestureRedo(currentPageID(note)) },
                         onFingerPan: { delta in
                             handleFingerPan(delta.scaled(by: fit * zoom),
                                             contentSize: CGSize(width: contentWidth, height: contentHeight),
                                             viewport: geo.size,
                                             pageCount: note.pages.count)
                         },
                         onFingerPanEnd: { swipeAccum = .zero })
                .frame(width: pageWidth, height: pageHeight)
                .scaleEffect(fit * zoom, anchor: .center)
                .frame(width: contentWidth, height: contentHeight)
                // 页面投影单独垫一层，别让 .shadow 套在整页上：阴影会把整棵子树
                // 拉进离屏合成，而 PencilKit 的实时笔迹层不参与离屏快照，
                // 真机上可能出现「写的时候看不到这一笔」。
                .background {
                    if !immersive {
                        Rectangle()
                            .fill(Color.white)
                            .shadow(color: Color.black.opacity(0.18), radius: 22, x: 0, y: 10)
                    }
                }
                .offset(clampedPan(contentSize: CGSize(width: contentWidth, height: contentHeight),
                                   viewport: geo.size))
                .frame(width: geo.size.width, height: geo.size.height)
                .clipped()
                .overlay {
                    // UI 测试专用：页面中央放一个不吃触摸的无障碍锚点。
                    // XCUITest 的 twoFingerTap 会按元素尺寸把两指放到上下边缘，
                    // 直接对 App 调用会把手指放到屏幕外（y=37 与 1371），
                    // 手势根本落不到画布上。锚点允许测试把两指稳定放进页面中心。
                    if InkProbe.enabled {
                        Color.clear
                            .frame(width: 80, height: 80)
                            .allowsHitTesting(false)
                            .accessibilityElement(children: .ignore)
                            .accessibilityLabel("两指手势锚点")
                            .accessibilityIdentifier("undoTapTarget")
                    }
                }
                .overlay(alignment: .bottomTrailing) {
                    zoomBadge
                        .padding(.trailing, 18)
                        .padding(.bottom, immersive ? 74 : 18)
                }
                .onChange(of: pageIndex) { _, _ in
                    resetZoom()
                }
        }
    }

    private func currentPageID(_ note: Note) -> UUID {
        if let page = note.pages[safe: pageIndex] { return page.id }
        return note.pages.first?.id ?? note.id
    }

    // MARK: - 连续滚动（衔接滚动）

    /// 多页纵向连续滚动：所有页在一个纵向 ScrollView 里无缝排布。
    /// 手指上下滑动连续翻页（看 PDF 的体验），Pencil 照常在各页画布上书写。
    /// 每页一个独立的撤销栈（CanvasControllerPool 已按页隔离）。
    ///
    /// 缩放作用在「整个滚动画布」上：用单一的双向 ScrollView（[.horizontal, .vertical]），
    /// 每页 flowPage 用真实布局尺寸随 zoom 放大（宽高 × zoom、面积 × zoom²），
    /// 横向 / 纵向滚动范围都由内容尺寸天然决定，放大后画布跟着变大，不会出现
    /// 「画布没放大、内容被固定视口裁剪」的问题。每页只是列表里的一个 item，无遮罩。
    private func continuousArea(_ note: Note) -> some View {
        ContinuousInkCanvas(
            pageSize: note.pageSize,
            pageCount: note.pages.count,
            globalDrawing: sharedInk,
            drawingRevision: sharedInkRevision,
            tool: tools.pkTool,
            toolKey: tools.toolKey,
            isDrawingEnabled: !tools.isHandTool && inkLoaded,
            fingerDrawing: tools.fingerCanDraw,
            // 拖动 / 文字工具要把触摸整体交给背景；选笔时画布自己接手，
            // 不能再靠触摸类型猜 Pencil（猜错就是「选了笔写不出也拖不动」）
            passesFingersThrough: tools.activeTool == .hand || tools.activeTool == .text,
            shapeRecognition: tools.shapeRecognition,
            isSourceEligibleForSnap: tools.activeTool.supportsShapeSnap && !tools.activeTool.isDashed,
            zoom: $zoom,
            currentPage: $pageIndex,
            onDrawingChange: { applySharedInk($0, note: note) },
            onUndoTap: { gestureUndo(currentPageID(note)) },
            onRedoTap: { gestureRedo(currentPageID(note)) },
            undoHandle: continuousUndo,
            background: pageStack(note),
            backgroundKey: backgroundKey(note)
        )
        .overlay {
            // UI 测试专用：与单页模式同一个锚点，让两指稳定落在画布中央
            if InkProbe.enabled {
                Color.clear
                    .frame(width: 80, height: 80)
                    .allowsHitTesting(false)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("两指手势锚点")
                    .accessibilityIdentifier("undoTapTarget")
            }
        }
        .onAppear { loadSharedInk(note) }
        .onChange(of: note.pages.count) { _, _ in loadSharedInk(note) }
        .onDisappear { flushSharedInk(note) }
    }

    /// 连续滚动模式的背景层：所有页无缝隙拼成一整条，只负责纸张 / PDF / 图片 / 文字框。
    /// 墨迹统一由上层的共享画布绘制，所以笔可以从页底一直画到下一页，中间没有断点。
    ///
    /// 注意这里**不做 scaleEffect**：缩放由 UIScrollView 统一承担，
    /// 背景和墨迹在同一个 contentView 里一起被放大，天然对齐。
    private func pageStack(_ note: Note) -> some View {
        let size = note.pageSize
        return VStack(spacing: 0) {
            ForEach(Array(note.pages.enumerated()), id: \.element.id) { index, page in
                NotePageView(note: note,
                             pageIndex: index,
                             tools: tools,
                             controller: controllers.controller(for: page.id),
                             visiblePage: visiblePage,
                             showsInk: false)
                    .frame(width: size.width, height: size.height)
            }
        }
        .frame(width: size.width, alignment: .top)
    }

    // MARK: - 共享画布的墨迹读写

    /// 把整本笔记的墨迹合成一条全局 drawing（第 i 页原点在 y = i * pageHeight）。
    ///
    /// 读盘解码与合并都放到后台：长笔记整本几十页，同步跑会让编辑页第一帧卡住。
    /// 加载期间 `inkLoaded == false`，画布不接受书写，避免合并结果回填时覆盖新笔画。
    /// 必须 `@MainActor`：内部会写 `@State`（sharedInk / inkLoaded 等），
    /// 非隔离方法里的 `Task {}` 会跑在全局执行器上，后台线程改 @State 会让刷新丢失。
    @MainActor
    private func loadSharedInk(_ note: Note) {
        inkLoadToken &+= 1
        let token = inkLoadToken
        let noteID = note.id
        let pageIDs = note.pages.map(\.id)
        let pageHeight = note.pageSize.height

        inkLoaded = false
        // 不在这里清空画布：插页 / 删页会触发重载，清空会让整本墨迹闪一下。
        // 等待期间书写已被 inkLoaded 挡住，旧墨迹只是暂时显示，
        // 合并结果回填时用版本号整体替换。

        Task {
            let drawings = await store.loadPageDrawings(noteID: noteID, pageIDs: pageIDs)
            guard token == inkLoadToken else { return }
            let merged = await Task.detached(priority: .userInitiated) {
                InkComposer.merge(pageDrawings: drawings, pageHeight: pageHeight)
            }.value
            guard token == inkLoadToken else { return }
            sharedInk = merged
            sharedInkRevision &+= 1
            inkLoaded = true
        }
    }

    /// 背景层的版本：只包含会影响背景的笔记字段（页内容 / 纸张 / PDF）与工具。
    /// 刻意不含 updatedAt —— 书写落盘会周期性 bump 它，带上就会把整条背景反复重建。
    private func backgroundKey(_ note: Note) -> Int {
        var hasher = Hasher()
        hasher.combine(note.id)
        hasher.combine(note.pages)
        hasher.combine(note.paperTemplate)
        hasher.combine(note.paperTint)
        hasher.combine(note.pageWidth)
        hasher.combine(note.pageHeight)
        hasher.combine(note.pdfFileName)
        hasher.combine(note.pdfPageCount)
        hasher.combine(tools.toolKey)
        return hasher.finalize()
    }

    private func applySharedInk(_ global: PKDrawing, note: Note) {
        // 连续滚动模式由整本共享画布落墨，不经过单页 DrawingCanvas 的落盘路径，
        // 这里补一次探针更新，UI 测试两种模式下读到的都是真实墨迹
        InkProbe.shared.update(global)
        sharedInk = global
        writeBackSharedInk(global, note: note)
    }

    /// 按页边界切开，只把真正变了的页写回存储
    private func writeBackSharedInk(_ global: PKDrawing, note: Note) {
        // 墨迹还没加载完就切分，等于把其余页都当成空页写回
        guard inkLoaded else { return }
        let split = InkComposer.split(global: global,
                                      pageHeight: note.pageSize.height,
                                      pageCount: note.pages.count)
        for (index, page) in note.pages.enumerated() {
            guard let drawing = split[index] else { continue }
            let current = store.drawing(noteID: note.id, pageID: page.id)
            // 笔画数和包围盒都一致时才算一模一样，避免每抬一次笔就把整本重写一遍
            if current.strokes.count == drawing.strokes.count,
               current.bounds == drawing.bounds,
               current.dataRepresentation() == drawing.dataRepresentation() {
                continue
            }
            store.saveDrawing(drawing, noteID: note.id, pageID: page.id)
        }
    }

    private func flushSharedInk(_ note: Note) {
        guard inkLoaded else { return }
        writeBackSharedInk(sharedInk, note: note)
    }

    // MARK: - 缩放平移

    /// 缩放倍率对应的 PDF 渲染倍率：按档位取，避免每一帧都重新生成图片
    private func pdfRenderScale(for pageSize: CGSize) -> CGFloat {
        let base: CGFloat = zoom < 1.35 ? 3 : (zoom < 2.2 ? 4.5 : 6)
        // 按像素总量设上限（约 1200 万像素 / 48 MB），防止大倍率下内存暴涨
        let area = max(pageSize.width * pageSize.height, 1)
        let density = sqrt(12_000_000 / area)
        return min(base, max(2, density))
    }

    private var zoomBadge: some View {
        Group {
            if zoom > 1.02 {
                HStack(spacing: 8) {
                    Text(String(format: "%.1f×", zoom))
                        .font(.system(.footnote, design: .rounded).weight(.semibold))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)

                    Button {
                        withAnimation(.easeOut(duration: 0.22)) { resetZoom() }
                    } label: {
                        Image(systemName: "arrow.up.left.and.arrow.down.right")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(Theme.accent)
                            .frame(width: 26, height: 26)
                            .background(Circle().fill(Theme.accent.opacity(0.12)))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("恢复整页")
                }
                .padding(.leading, 10)
                .padding(.trailing, 4)
                .frame(height: 32)
                .qianNoteGlassCapsule()
                .transition(.opacity.combined(with: .scale(scale: 0.92)))
            }
        }
    }

    private func applyPinch(_ delta: CGFloat, focal: CGPoint,
                            pageSize: CGSize, fit: CGFloat, viewport: CGSize) {
        let old = zoom
        let new = min(max(old * delta, 1), 6)
        guard abs(new - old) > 0.0005 else { return }

        // 保持捏合中心点在屏幕上不动
        let contentW = pageSize.width * fit * old
        let contentH = pageSize.height * fit * old
        let k = new / old
        pan.width += contentW * (k - 1) * (0.5 - focal.x)
        pan.height += contentH * (k - 1) * (0.5 - focal.y)

        zoom = new
        if new <= 1.001 {
            pan = .zero
        }
        pan = clampedPan(contentSize: CGSize(width: pageSize.width * fit * new,
                                             height: pageSize.height * fit * new),
                         viewport: viewport)
    }

    private func applyPan(_ delta: CGSize, contentSize: CGSize, viewport: CGSize) {
        guard zoom > 1.001 else { return }
        pan.width += delta.width
        pan.height += delta.height
        pan = clampedPan(contentSize: contentSize, viewport: viewport)
    }

    /// 手指=拖动：放大时平移页面，1× 时上下拖动翻页
    private func handleFingerPan(_ delta: CGSize, contentSize: CGSize,
                                 viewport: CGSize, pageCount: Int) {
        if zoom > 1.001 {
            applyPan(delta, contentSize: contentSize, viewport: viewport)
            return
        }

        swipeAccum += delta.height
        guard abs(swipeAccum) > 84, pageCount > 1 else { return }

        let target = swipeAccum < 0 ? pageIndex + 1 : pageIndex - 1
        swipeAccum = 0
        guard target >= 0, target < pageCount else { return }

        withAnimation(.easeInOut(duration: 0.18)) { pageIndex = target }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }

    private func toggleZoom(focal: CGPoint, pageSize: CGSize, fit: CGFloat, viewport: CGSize) {
        if zoom > 1.05 {
            withAnimation(.easeOut(duration: 0.24)) { resetZoom() }
            return
        }

        let target: CGFloat = 2.2
        let contentW = pageSize.width * fit
        let contentH = pageSize.height * fit
        var newPan = CGSize(width: pan.width + contentW * (target - 1) * (0.5 - focal.x),
                            height: pan.height + contentH * (target - 1) * (0.5 - focal.y))
        let targetSize = CGSize(width: pageSize.width * fit * target,
                                height: pageSize.height * fit * target)
        let maxX = max(0, (targetSize.width - viewport.width) / 2)
        let maxY = max(0, (targetSize.height - viewport.height) / 2)
        newPan.width = min(max(newPan.width, -maxX), maxX)
        newPan.height = min(max(newPan.height, -maxY), maxY)

        withAnimation(.easeOut(duration: 0.24)) {
            zoom = target
            pan = newPan
        }
    }

    private func resetZoom() {
        zoom = 1
        pan = .zero
    }

    /// 内容比视口大时限制平移范围，避免页面被拖出屏幕
    private func clampedPan(contentSize: CGSize, viewport: CGSize) -> CGSize {
        clampedPan(pan, contentSize: contentSize, viewport: viewport)
    }

    private func clampedPan(_ value: CGSize, contentSize: CGSize, viewport: CGSize) -> CGSize {
        let maxX = max(0, (contentSize.width - viewport.width) / 2)
        let maxY = max(0, (contentSize.height - viewport.height) / 2)
        return CGSize(width: min(max(value.width, -maxX), maxX),
                      height: min(max(value.height, -maxY), maxY))
    }

    /// 放大书写时让页面跟着笔尖走：写到可见区域边缘就把纸往前推
    private func followPen(_ normalized: CGPoint, pageSize: CGSize, fit: CGFloat, viewport: CGSize) {
        guard zoom > 1.05, viewport.width > 1, viewport.height > 1 else { return }

        let scale = fit * zoom
        let visibleWidth = viewport.width / scale
        let visibleHeight = viewport.height / scale
        let pageCenter = CGPoint(x: pageSize.width / 2, y: pageSize.height / 2)

        // 当前可见区域在页面坐标系中的范围
        let offsetX = -pan.width / scale
        let offsetY = -pan.height / scale
        let minX = pageCenter.x + offsetX - visibleWidth / 2
        let maxX = pageCenter.x + offsetX + visibleWidth / 2
        let minY = pageCenter.y + offsetY - visibleHeight / 2
        let maxY = pageCenter.y + offsetY + visibleHeight / 2

        let point = CGPoint(x: normalized.x * pageSize.width, y: normalized.y * pageSize.height)
        let margin = 110 / scale

        var updated = pan
        if point.y > maxY - margin { updated.height -= (point.y - (maxY - margin)) * scale }
        if point.y < minY + margin { updated.height += ((minY + margin) - point.y) * scale }
        if point.x > maxX - margin { updated.width -= (point.x - (maxX - margin)) * scale }
        if point.x < minX + margin { updated.width += ((minX + margin) - point.x) * scale }

        guard updated != pan else { return }
        pan = clampedPan(updated,
                         contentSize: CGSize(width: pageSize.width * scale, height: pageSize.height * scale),
                         viewport: viewport)
    }

    // MARK: - 全屏控件

    private func immersiveControls(_ note: Note) -> some View {
        ZStack(alignment: .leading) {
            VStack(spacing: 0) {
                HStack {
                    Spacer()
                    Button {
                        withAnimation(.easeInOut(duration: 0.24)) { immersive = false }
                    } label: {
                        Image(systemName: "arrow.down.right.and.arrow.up.left")
                            .font(.system(size: 14, weight: .bold))
                            .foregroundStyle(Color.primary.opacity(0.75))
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                            // 退出按钮必须用明确的背景材质：iOS 26 的 interactive glass
                            // 叠在全屏 ScrollView 上时 hit-test 可能失效，导致「收不回去」。
                            .background(.ultraThinMaterial, in: Circle())
                            .overlay(Circle().strokeBorder(Color.primary.opacity(0.08), lineWidth: 1))
                            .shadow(color: Color.black.opacity(0.10), radius: 10, x: 0, y: 4)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("退出全屏")
                }
                .padding(.horizontal, 16)
                .padding(.top, 12)

                Spacer(minLength: 0)

                HStack(spacing: 10) {
                    Button {
                        pageIndex = max(0, pageIndex - 1)
                    } label: {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 12, weight: .bold))
                            .frame(width: 28, height: 28)
                    }
                    .buttonStyle(.plain)
                    .disabled(pageIndex == 0)
                    .opacity(pageIndex == 0 ? 0.3 : 0.8)

                    Text("\(pageIndex + 1) / \(note.pages.count)")
                        .font(.system(.subheadline, design: .rounded).weight(.semibold))
                        .monospacedDigit()
                        .frame(minWidth: 56)

                    Button {
                        pageIndex = min(note.pages.count - 1, pageIndex + 1)
                    } label: {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 12, weight: .bold))
                            .frame(width: 28, height: 28)
                    }
                    .buttonStyle(.plain)
                    .disabled(pageIndex >= note.pages.count - 1)
                    .opacity(pageIndex >= note.pages.count - 1 ? 0.3 : 0.8)

                    Divider().frame(height: 18)

                    Button {
                        withAnimation(.easeInOut(duration: 0.2)) { fitToWidth.toggle() }
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: fitToWidth ? "arrow.left.and.right" : "arrow.up.and.down")
                                .font(.system(size: 11, weight: .bold))
                            Text(fitToWidth ? "适应宽度" : "整页")
                                .font(.footnote.weight(.medium))
                        }
                        .padding(.horizontal, 8)
                        .frame(height: 28)
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
                .qianNoteGlassCapsule()
                .padding(.bottom, 14)
            }
        }
    }

    // MARK: - 顶栏

    private var topBar: some View {
        HStack(spacing: compact ? 6 : 10) {
            Button {
                dismiss()
            } label: {
                // 手机上不写「笔记」两个字，省下来的宽度留给标题
                if compact {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 15, weight: .bold))
                        .frame(width: 32, height: 32)
                        .background(Circle().fill(Color.primary.opacity(0.05)))
                        .foregroundStyle(Theme.accent)
                } else {
                    HStack(spacing: 3) {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 13, weight: .bold))
                        Text("笔记")
                            .font(.subheadline.weight(.medium))
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(Capsule().fill(Color.primary.opacity(0.05)))
                    .foregroundStyle(Theme.accent)
                }
            }
            .buttonStyle(.plain)
            .accessibilityLabel("返回笔记列表")

            Button {
                renameText = note?.title ?? ""
                showRename = true
            } label: {
                HStack(spacing: 5) {
                    Text(note?.title ?? "")
                        .font(compact ? .subheadline.weight(.semibold) : .headline)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Image(systemName: "pencil")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 6)
                .padding(.horizontal, compact ? 4 : 8)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Spacer(minLength: compact ? 2 : 8)

            HStack(spacing: 2) {
                IconButton(systemName: "arrow.uturn.backward",
                           isActive: false,
                           size: compact ? 32 : 36,
                           label: "撤销") { undoCurrentPage() }
                    .opacity(inkCanUndo ? 1 : 0.35)
                    .disabled(!inkCanUndo)

                IconButton(systemName: "arrow.uturn.forward",
                           isActive: false,
                           size: compact ? 32 : 36,
                           label: "重做") { redoCurrentPage() }
                    .opacity(inkCanRedo ? 1 : 0.35)
                    .disabled(!inkCanRedo)
            }
            .padding(.horizontal, 4)
            .padding(.vertical, 2)
            .background(Capsule().fill(Color.primary.opacity(0.05)))

            if !compact {
                IconButton(systemName: "sidebar.right",
                           isActive: showPagePanel,
                           label: "页面缩略图") {
                    withAnimation(.easeInOut(duration: 0.2)) { showPagePanel.toggle() }
                }

                IconButton(systemName: "arrow.up.left.and.arrow.down.right",
                           isActive: false,
                           label: "全屏阅读") {
                    withAnimation(.easeInOut(duration: 0.24)) { immersive = true }
                }
            }

            Menu {
                Toggle(isOn: $tools.fingerDrawing) {
                    Label("手指书写", systemImage: tools.fingerDrawing ? "hand.draw.fill" : "hand.draw")
                }

                Divider()

                Button {
                    showPhotoPicker = true
                } label: {
                    Label("插入图片", systemImage: "photo.on.rectangle")
                }

                Button {
                    if let url = store.exportPageImage(noteID: noteID, pageIndex: pageIndex) {
                        sheet = .share(url)
                    }
                } label: {
                    Label("导出本页图片", systemImage: "photo.badge.arrow.down")
                }

                Button {
                    sheet = .paper
                } label: {
                    Label("纸张样式", systemImage: "square.grid.2x2")
                }
                Button {
                    store.addPage(noteID: noteID, after: pageIndex)
                    pageIndex += 1
                } label: {
                    Label("插入新页面", systemImage: "plus.square")
                }
                Button {
                    let pageID = note?.pages[safe: pageIndex]?.id ?? UUID()
                    if let note {
                        // clearCanvas 会通过回调把画布真正清空并落盘；
                        // store.clearPage 兜底确保 drawingCache 与磁盘也是空图。
                        controllers.controller(for: currentPageID(note)).clearCanvas()
                    }
                    store.clearPage(noteID: noteID, pageID: pageID)
                } label: {
                    Label("清空当前页", systemImage: "eraser.line.dashed")
                }
                if compact {
                    Button {
                        sheet = .pages
                    } label: {
                        Label("页面列表", systemImage: "rectangle.on.rectangle")
                    }
                    Button {
                        withAnimation(.easeInOut(duration: 0.24)) { immersive = true }
                    } label: {
                        Label("全屏阅读", systemImage: "arrow.up.left.and.arrow.down.right")
                    }
                }
                Divider()
                if note?.pages.count ?? 0 > 1 {
                    Toggle(isOn: $continuous) {
                        Label("连续滚动", systemImage: "rectangle.stack")
                    }
                    // 菜单里的 Toggle 会被 SwiftUI 压成 Button，默认的 value 读不出来；
                    // 显式给出标识与状态，VoiceOver 和自动化都能正确判断开关当前值
                    .accessibilityIdentifier("toggle-continuous")
                    .accessibilityValue(continuous ? "1" : "0")
                }
                Button {
                    exportPDF()
                } label: {
                    Label("导出 PDF", systemImage: "square.and.arrow.up")
                }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 15, weight: .bold))
                    .frame(width: compact ? 32 : 36, height: compact ? 32 : 36)
                    .background(Circle().fill(Color.primary.opacity(0.05)))
                    .foregroundStyle(Color.primary.opacity(0.75))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("更多")
        }
        .padding(.horizontal, compact ? 10 : 14)
        .padding(.vertical, compact ? 6 : 8)
        .qianNoteGlassPanel(cornerRadius: 18, interactive: true)
        .padding(.horizontal, compact ? 8 : 14)
        .padding(.top, compact ? 6 : 8)
    }

    // MARK: - 底栏

    private var bottomBar: some View {
        Group {
            // 手机上底栏就是工具栏：手形 / 一排笔 / 页码
            if compact, let note {
                CompactToolBar(tools: tools,
                               showPalette: $showPalette,
                               pageIndex: pageIndex,
                               pageCount: note.pages.count) {
                    sheet = .pages
                }
                .padding(.horizontal, 8)
                .padding(.bottom, 6)
            } else if let note {
                pageIndicator(note)
                    .padding(.bottom, 10)
            }
        }
    }

    private func pageIndicator(_ note: Note) -> some View {
        HStack(spacing: 6) {
            Button {
                pageIndex = max(0, pageIndex - 1)
            } label: {
                Image(systemName: "chevron.left")
                    .font(.system(size: 12, weight: .bold))
                    .frame(width: 26, height: 26)
            }
            .buttonStyle(.plain)
            .disabled(pageIndex == 0)
            .opacity(pageIndex == 0 ? 0.3 : 0.8)
            .accessibilityLabel("上一页")
            .accessibilityIdentifier("prevPage")

            Text("\(pageIndex + 1) / \(note.pages.count)")
                .font(.system(.subheadline, design: .rounded).weight(.semibold))
                .monospacedDigit()
                .frame(minWidth: 54)
                // 稳定的可访问性标识：界面上不止一处「N / M」样式的文本，
                // 自动化测试要靠它精确读到这一处
                .accessibilityIdentifier("pageIndicator")

            Button {
                pageIndex = min(note.pages.count - 1, pageIndex + 1)
            } label: {
                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .bold))
                    .frame(width: 26, height: 26)
            }
            .buttonStyle(.plain)
            .disabled(pageIndex >= note.pages.count - 1)
            .opacity(pageIndex >= note.pages.count - 1 ? 0.3 : 0.8)
            .accessibilityLabel("下一页")
            .accessibilityIdentifier("nextPage")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .qianNoteGlassCapsule()
    }

    // MARK: - 纸张选择

    private var paperSheet: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    if note?.hasPDF == true {
                        Text("这是 PDF 笔记：纸张样式只在新增的空白页上生效。")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }

                    VStack(alignment: .leading, spacing: 10) {
                        Text("模板")
                            .font(.subheadline.weight(.semibold))
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 100), spacing: 12)], spacing: 12) {
                            ForEach(PaperTemplate.allCases) { template in
                                Button {
                                    applyPaper(template: template, tint: note?.paperTint ?? .white)
                                } label: {
                                    VStack(spacing: 6) {
                                        ZStack {
                                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                                .fill(Color.white)
                                            PaperBackgroundView(template: template, tint: note?.paperTint ?? .white)
                                                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                                        }
                                        .frame(height: 110)
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                                .strokeBorder(note?.paperTemplate == template ? Theme.accent : Color.primary.opacity(0.12),
                                                              lineWidth: note?.paperTemplate == template ? 2 : 1)
                                        )

                                        Text(template.title)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }

                    VStack(alignment: .leading, spacing: 10) {
                        Text("纸张底色")
                            .font(.subheadline.weight(.semibold))
                        HStack(spacing: 10) {
                            ForEach(PaperTint.allCases) { tint in
                                Button {
                                    applyPaper(template: note?.paperTemplate ?? .ruled, tint: tint)
                                } label: {
                                    HStack(spacing: 6) {
                                        Circle()
                                            .fill(tint.surface)
                                            .frame(width: 20, height: 20)
                                            .overlay(Circle().strokeBorder(Color.primary.opacity(0.15)))
                                        Text(tint.title).font(.caption)
                                    }
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 8)
                                    .background(
                                        Capsule().fill(note?.paperTint == tint ? Theme.accent.opacity(0.14) : Color.primary.opacity(0.05))
                                    )
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }

                    VStack(alignment: .leading, spacing: 9) {
                        Text("手势")
                            .font(.subheadline.weight(.semibold))
                        Text("不拿笔也能操作")
                            .font(.caption)
                            .foregroundStyle(.secondary)

                        gestureRow("两指点击", "撤销")
                        gestureRow("三指点击", "重做")
                        gestureRow("单指拖动", "平移 / 翻页（手指始终如此；选「拖动」工具时 Pencil 也如此）")
                        gestureRow("双指捏合 / 拖动", "缩放 / 平移")
                        gestureRow("双击（指写模式除外）", "整页 ↔ 2.2×")
                    }
                    .padding(.top, 10)
                }
                .padding(20)
            }
            .navigationTitle("页面设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { sheet = nil }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    /// 设置页里的一行手势说明
    private func gestureRow(_ gesture: String, _ action: String) -> some View {
        HStack(spacing: 8) {
            Text(gesture)
                .font(.footnote)
                .foregroundStyle(Color.primary.opacity(0.8))
            Image(systemName: "arrow.right")
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(.tertiary)
            Text(action)
                .font(.footnote.weight(.medium))
            Spacer(minLength: 0)
        }
    }

    private func applyPaper(template: PaperTemplate, tint: PaperTint) {
        store.setPaper(noteID: noteID, template: template, tint: tint)
        for page in note?.pages ?? [] {
            store.invalidateThumbnail(noteID: noteID, pageID: page.id)
        }
    }

    // MARK: - 插入图片

    private func insertImage(_ data: Data) {
        guard let ui = UIImage(data: data) else {
            errorMessage = "这张图片无法读取"
            return
        }
        insertImage(ui)
    }

    private func insertImage(_ ui: UIImage) {
        guard let note, note.pages.indices.contains(pageIndex) else { return }
        guard let data = ui.jpegData(compressionQuality: 0.92) ?? ui.pngData() else {
            errorMessage = "这张图片无法编码"
            return
        }

        do {
            let fileName = try store.saveImage(data, noteID: noteID)
            let pageID = note.pages[pageIndex].id
            let maxWidth = min(note.pageSize.width * 0.62, 520)
            let ratio = ui.size.height / max(ui.size.width, 1)
            let width = maxWidth
            let height = min(maxWidth * ratio, note.pageSize.height * 0.82)

            let item = ImageItem(fileName: fileName,
                                 x: (note.pageSize.width - width) / 2,
                                 y: (note.pageSize.height - height) / 2,
                                 width: width,
                                 height: height)
            store.updatePage(noteID: noteID, pageID: pageID) { page in
                page.images.append(item)
            }
            // 切到套索，方便立刻拖动 / 缩放 / 裁剪刚插入的图片
            tools.activeTool = .lasso
        } catch {
            errorMessage = "插入图片失败：\(error.localizedDescription)"
        }
    }

    // MARK: - 导出

    private func exportPDF() {
        guard let url = store.exportPDF(noteID: noteID) else { return }
        sheet = .share(url)
    }

    // MARK: - 手势撤销 / 重做

    private func undoCurrentPage() {
        if isContinuousCanvas {
            continuousUndo.undo()
        } else if let note {
            controllers.undo(pageID: currentPageID(note))
        } else {
            controllers.undo()
        }
    }

    private func redoCurrentPage() {
        if isContinuousCanvas {
            continuousUndo.redo()
        } else if let note {
            controllers.redo(pageID: currentPageID(note))
        } else {
            controllers.redo()
        }
    }

    /// 两指点击 → 撤销
    private func gestureUndo(_ pageID: UUID) {
        let performed = isContinuousCanvas
            ? continuousUndo.undo()
            : controllers.undo(pageID: pageID)
        if performed {
            UIImpactFeedbackGenerator(style: .rigid).impactOccurred()
            showToast("已撤销")
        } else {
            UINotificationFeedbackGenerator().notificationOccurred(.warning)
            showToast("没有可撤销的操作")
        }
    }

    /// 三指点击 → 重做
    private func gestureRedo(_ pageID: UUID) {
        let performed = isContinuousCanvas
            ? continuousUndo.redo()
            : controllers.redo(pageID: pageID)
        if performed {
            UIImpactFeedbackGenerator(style: .rigid).impactOccurred()
            showToast("已重做")
        } else {
            UINotificationFeedbackGenerator().notificationOccurred(.warning)
            showToast("没有可重做的操作")
        }
    }

    /// 手指：书写 ↔ 拖动。放在顶栏单独一个按钮，不用展开颜色面板去翻
    private func showToast(_ text: String) {
        toastTask?.cancel()
        withAnimation(.easeOut(duration: 0.16)) { toast = text }
        toastTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_100_000_000)
            guard !Task.isCancelled else { return }
            withAnimation(.easeIn(duration: 0.2)) { toast = nil }
        }
    }

    private func toastBadge(_ text: String) -> some View {
        HStack(spacing: 7) {
            Image(systemName: text.hasPrefix("没有") ? "exclamationmark.circle" : "checkmark.circle")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(text.hasPrefix("没有") ? Color.orange : Theme.accent)
            Text(text)
                .font(.footnote.weight(.medium))
                .foregroundStyle(Color.primary.opacity(0.8))
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .qianNoteGlassCapsule()
        .allowsHitTesting(false)
    }
}
