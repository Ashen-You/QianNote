import XCTest

/// 第五轮混乱用例：长笔记 / 滑动窗口 / 深滚动。
///
/// 前四轮最多只用到 5 页，压不到 v2.1.5 修复的核心区域：
/// 整本 12 页时共享画布高 12288pt，超出 Metal 纹理上限，必须改成
/// 「画布只覆盖可视区域附近的滑动窗口」。这一轮专打窗口的边界：
/// 整本逐页写、滚到书底、书底点击 / 缩放 / 切全屏 / 切后台 / 插页，
/// 以及从书底到书顶的快速跳转。所有断言以 InkProbe 的全局墨迹为准。
final class ChaosRound5Tests: NoteUITestCase {

    /// 关掉形状识别：一笔就是一笔，长度读数不会因为「规整成直线」而跳变
    private let stableExtras = ["-tool.shapeRecognition", "NO"]

    // MARK: - 1. 12 页逐页写：窗口从书底滑到书顶，退出重进一笔不丢

    func test01_twelvePageBook_drawOnEveryPage_persists() {
        let app = launch(fingerDraws: true, extra: stableExtras)
        openNewNote(app)
        growBook(to: 12, in: app)         // 自动进入连续滚动，当前停在末页
        XCTAssertEqual(pageNumber(app), 12, "插页之后没有停在末页")

        var last = 0
        // 倒序写：先末页，再一路 prev 回首页。窗口的原点会被反复夹到
        // 「内容高度 - 窗口高度」，最容易暴露 frame / contentOffset 不同步。
        for page in stride(from: 12, through: 1, by: -1) {
            jumpToPage(page, in: app)
            XCTAssertEqual(pageNumber(app), page, "没有停在第 \(page) 页")

            let before = inkState(app).length
            let y = 0.30 + CGFloat(page % 3) * 0.10
            let gained = drawStroke(app, from: CGVector(dx: 0.30, dy: y),
                                    to: CGVector(dx: 0.72, dy: y + 0.06))
            XCTAssertGreaterThan(gained, 20, "第 \(page) 页写不出墨")
            let now = inkState(app).length
            XCTAssertGreaterThan(now, before, "第 \(page) 页写完之后全局墨迹没有增加")
            XCTAssertGreaterThanOrEqual(now, last,
                                        "第 \(page) 页写入后全局墨迹反而变少"
                                        + "（\(last) → \(now)）")
            last = now
            print("[CHAOS-R5-1] page \(page): \(inkState(app).summary)")
        }
        XCTAssertEqual(pageNumber(app), 1, "写完 12 页之后没有回到首页")

        // 退出重进：整本墨迹由 split / merge 落盘，回来必须对得上
        app.buttons["返回笔记列表"].tap()
        let card = noteCard(app)
        XCTAssertTrue(card.waitForExistence(timeout: 15), "回列表找不到笔记")
        card.tap()
        XCTAssertTrue(app.buttons["返回笔记列表"].waitForExistence(timeout: 15),
                      "没能重新进入笔记")
        XCTAssertTrue(waitForPageIndicator(app, timeout: 15), "重进之后页码没出现")
        usleep(2_000_000)
        setContinuousScroll(true, in: app)
        XCTAssertEqual(pageCount(app), 12, "重进之后页数变了")
        let kept = waitForInk(app, timeout: 12) { $0.length >= last - 30 }
        XCTAssertGreaterThanOrEqual(kept.length, last - 30,
                                    "12 页的墨迹重进之后丢了（\(last) → \(kept.length)）")
    }

    // MARK: - 2. 书底附近来回滚动，每次滚完补一笔

    func test02_scrollAroundBottom_keepsInk() {
        let app = launch(fingerDraws: true, extra: stableExtras)
        openNewNote(app)
        growBook(to: 6, in: app)
        goToLastPage(app)
        XCTAssertEqual(pageCount(app), 6, "页数不是 6")

        var total = 0
        for round in 1...4 {
            // 用拖动工具滚：手指书写开着时，笔模式下手指会落墨
            let hand = app.buttons["拖动工具"]
            XCTAssertTrue(hand.waitForExistence(timeout: 8), "找不到拖动工具")
            hand.tap()
            usleep(350_000)

            let scrollDown = round % 2 == 1
            stroke(app, from: CGVector(dx: 0.62, dy: scrollDown ? 0.72 : 0.30),
                   to: CGVector(dx: 0.62, dy: scrollDown ? 0.30 : 0.72), hold: 0.05)
            usleep(1_000_000)

            let page = pageNumber(app) ?? 0
            XCTAssertTrue((1...6).contains(page),
                          "第 \(round) 轮滚动后页码越界：\(pageIndicator(app))")
            XCTAssertEqual(pageCount(app), 6, "第 \(round) 轮滚动后页数变了")

            app.buttons["钢笔"].tap()
            usleep(350_000)
            let before = inkState(app).length
            let y = 0.30 + CGFloat(round % 3) * 0.10
            let gained = drawStroke(app, from: CGVector(dx: 0.30, dy: y),
                                    to: CGVector(dx: 0.70, dy: y + 0.05))
            XCTAssertGreaterThan(gained, 20, "第 \(round) 轮滚完写不出墨")
            let now = inkState(app).length
            XCTAssertGreaterThan(now, before, "第 \(round) 轮之后墨迹没有增加")
            XCTAssertGreaterThanOrEqual(now, total,
                                        "第 \(round) 轮之后墨迹反而减少"
                                        + "（\(total) → \(now)）")
            total = now
            print("[CHAOS-R5-2] round \(round): page=\(pageIndicator(app)) \(inkState(app).summary)")
        }

        XCTAssertTrue(app.buttons["返回笔记列表"].exists, "四轮之后编辑器不见了")
        XCTAssertGreaterThan(total, 0, "四轮之后墨迹归零")
    }

    // MARK: - 3. 书底点击右下角，不能把上面的墨「点没」

    func test03_tapAtBottom_neverErasesInk() {
        // 用户报过：在右下角点了一下（没画），上面的墨整块消失。
        // 这一条同时看探针长度和上半屏的像素：只查探针会漏掉「数据还在但没画出来」。
        let app = launch(fingerDraws: true, extra: stableExtras)
        openNewNote(app)
        growBook(to: 12, in: app)
        goToLastPage(app)
        XCTAssertEqual(pageNumber(app), 12, "没有停在末页")

        let drawn = drawStroke(app, from: CGVector(dx: 0.28, dy: 0.30),
                               to: CGVector(dx: 0.74, dy: 0.40))
        XCTAssertGreaterThan(drawn, 20, "书底写不出墨")
        let before = waitForInk(app, timeout: 4) { $0.length > 20 }
        let upper = CGRect(x: 0.24, y: 0.26, width: 0.54, height: 0.20)
        let pixelsBefore = inkPixels(region: upper)
        XCTAssertGreaterThan(pixelsBefore, 100, "书底的笔迹在屏幕上不可见")

        // 在右下角的纸面上轻点一下（光标在页内，不碰底部页码 / 右侧缩略图）
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.72, dy: 0.62)).tap()
        usleep(1_800_000)

        let after = inkState(app)
        XCTAssertGreaterThanOrEqual(after.length, before.length - 5,
                                    "点了一下书底，已画的墨从画布上消失了"
                                    + "（\(before.length) → \(after.length)）")
        let pixelsAfter = inkPixels(region: upper)
        XCTAssertGreaterThanOrEqual(pixelsAfter, pixelsBefore - 300,
                                    "点了一下右下角，上半屏的墨迹在屏幕上消失了"
                                    + "（\(pixelsBefore) → \(pixelsAfter)）")

        // 点完之后还能继续写
        let tail = drawStroke(app, from: CGVector(dx: 0.30, dy: 0.48),
                              to: CGVector(dx: 0.70, dy: 0.56))
        XCTAssertGreaterThan(tail, 20, "点击之后书底写不出墨")
    }

    // MARK: - 4. 书底捏合缩放，缩放前后都能写

    func test04_zoomAtBottom_stillDraws() {
        let app = launch(fingerDraws: true, extra: stableExtras)
        openNewNote(app)
        growBook(to: 8, in: app)
        goToLastPage(app)
        XCTAssertEqual(pageNumber(app), 8, "没有停在末页")

        let base = drawStroke(app, from: CGVector(dx: 0.30, dy: 0.34),
                              to: CGVector(dx: 0.68, dy: 0.42))
        XCTAssertGreaterThan(base, 20, "书底写不出墨")

        app.pinch(withScale: 2.0, velocity: 1.5)
        usleep(1_500_000)
        let zoomed = drawStroke(app, from: CGVector(dx: 0.32, dy: 0.38),
                                to: CGVector(dx: 0.70, dy: 0.46))
        XCTAssertGreaterThan(zoomed, 20, "书底放大之后写不出墨")

        app.pinch(withScale: 0.5, velocity: -1.5)
        usleep(1_500_000)
        let restored = drawStroke(app, from: CGVector(dx: 0.30, dy: 0.52),
                                  to: CGVector(dx: 0.70, dy: 0.60))
        XCTAssertGreaterThan(restored, 20, "书底缩回之后写不出墨")

        XCTAssertEqual(pageCount(app), 8, "缩放往返之后页数变了")
        XCTAssertTrue(app.buttons["返回笔记列表"].exists, "缩放往返之后编辑器不见了")
    }

    // MARK: - 5. 快速滑动（惯性滚动）之后马上补一笔

    func test05_flingThenDraw_landsAndSurvives() {
        let app = launch(fingerDraws: true, extra: stableExtras)
        openNewNote(app)
        growBook(to: 6, in: app)

        // 拖动工具 + 短促上滑，给一个明显的惯性滚动
        let hand = app.buttons["拖动工具"]
        XCTAssertTrue(hand.waitForExistence(timeout: 8), "找不到拖动工具")
        hand.tap()
        usleep(300_000)
        stroke(app, from: CGVector(dx: 0.62, dy: 0.72),
               to: CGVector(dx: 0.62, dy: 0.24), hold: 0.03)
        usleep(1_000_000)

        app.buttons["钢笔"].tap()
        usleep(300_000)
        let gained = drawStroke(app, from: CGVector(dx: 0.30, dy: 0.36),
                                to: CGVector(dx: 0.70, dy: 0.44))
        XCTAssertGreaterThan(gained, 20, "惯性滚动之后写不出墨")

        // 惯性停下、落盘之后墨还在
        usleep(1_500_000)
        let settled = inkState(app)
        XCTAssertGreaterThanOrEqual(settled.length, gained - 10,
                                    "惯性滚动结束后新写的墨丢了"
                                    + "（刚写完=\(gained)，停稳后=\(settled.length)）")
        XCTAssertEqual(pageCount(app), 6, "惯性滚动之后页数变了")
        XCTAssertFalse(pageIndicator(app).isEmpty, "惯性滚动之后页码读不到")
    }

    // MARK: - 6. 书底插页：页数变了，窗口跟着改，新页能写、旧墨还在

    func test06_insertPageAtBottom_writeAndPersist() {
        let app = launch(fingerDraws: true, extra: stableExtras)
        openNewNote(app)
        growBook(to: 5, in: app)
        goToLastPage(app)

        let first = drawStroke(app, from: CGVector(dx: 0.30, dy: 0.34),
                               to: CGVector(dx: 0.70, dy: 0.42))
        XCTAssertGreaterThan(first, 20, "书底写不出墨")

        tapMoreMenu("插入新页面", in: app)
        let grown = waitForPageCount(6, in: app, timeout: 10)
        XCTAssertEqual(grown, 6, "书底插页之后页数不是 6")
        jumpToPage(6, in: app)

        let onNewPage = drawStroke(app, from: CGVector(dx: 0.32, dy: 0.40),
                                   to: CGVector(dx: 0.68, dy: 0.48))
        XCTAssertGreaterThan(onNewPage, 20, "插出来的新页写不出墨")
        let total = inkState(app).length
        XCTAssertGreaterThan(total, onNewPage, "插页前后墨迹没有累计")

        app.buttons["返回笔记列表"].tap()
        let card = noteCard(app)
        XCTAssertTrue(card.waitForExistence(timeout: 15), "回列表找不到笔记")
        card.tap()
        XCTAssertTrue(app.buttons["返回笔记列表"].waitForExistence(timeout: 15),
                      "没能重新进入笔记")
        XCTAssertTrue(waitForPageIndicator(app, timeout: 15), "重进之后页码没出现")
        usleep(2_000_000)
        setContinuousScroll(true, in: app)
        XCTAssertEqual(pageCount(app), 6, "重进之后页数不是 6")
        let kept = waitForInk(app, timeout: 10) { $0.length >= total - 30 }
        XCTAssertGreaterThanOrEqual(kept.length, total - 30,
                                    "书底插页后重进，墨迹丢了（\(total) → \(kept.length)）")
    }

    // MARK: - 7. 停在末页切换连续滚动，两种模式里都能写

    func test07_toggleAtLastPage_keepsInk() {
        let app = launch(fingerDraws: true, extra: stableExtras)
        openNewNote(app)
        growBook(to: 4, in: app)
        goToLastPage(app)
        XCTAssertEqual(pageNumber(app), 4, "没有停在末页")

        let continuousStroke = drawStroke(app, from: CGVector(dx: 0.30, dy: 0.34),
                                          to: CGVector(dx: 0.70, dy: 0.42))
        XCTAssertGreaterThan(continuousStroke, 20, "连续滚动下书底写不出墨")

        // 切到单页模式：当前页仍是第 4 页，之前那笔必须还在
        setContinuousScroll(false, in: app)
        XCTAssertTrue(waitForPage("4 / 4", in: app, timeout: 6),
                      "切到单页后没有停在第 4 页（\(pageIndicator(app))）")
        let singleBefore = waitForInk(app, timeout: 6) { $0.length > 20 }

        let singleStroke = drawStroke(app, from: CGVector(dx: 0.30, dy: 0.52),
                                      to: CGVector(dx: 0.70, dy: 0.60))
        XCTAssertGreaterThan(singleStroke, 20, "单页模式下书底写不出墨")
        let singleAfter = inkState(app).length
        XCTAssertGreaterThan(singleAfter, singleBefore.length,
                             "单页模式下墨迹没有增加")

        // 切回连续滚动：单页里补的那一笔要并进整本
        setContinuousScroll(true, in: app)
        let merged = waitForInk(app, timeout: 8) { $0.length >= singleAfter - 10 }
        XCTAssertGreaterThanOrEqual(merged.length, singleAfter - 10,
                                    "切回连续滚动后单页里补的笔没并进来"
                                    + "（单页=\(singleAfter) 连续=\(merged.length)）")
        XCTAssertEqual(pageCount(app), 4, "模式往返之后页数变了")
    }

    // MARK: - 8. 书底切后台再回来，窗口和墨都在

    func test08_backgroundAtBottom_keepsInk() {
        let app = launch(fingerDraws: true, extra: stableExtras)
        openNewNote(app)
        growBook(to: 6, in: app)
        goToLastPage(app)

        let drawn = drawStroke(app, from: CGVector(dx: 0.30, dy: 0.34),
                               to: CGVector(dx: 0.72, dy: 0.44))
        XCTAssertGreaterThan(drawn, 20, "切后台之前书底写不出墨")
        let before = inkState(app).length

        XCUIDevice.shared.press(.home)
        usleep(2_500_000)
        app.activate()

        XCTAssertTrue(app.buttons["返回笔记列表"].waitForExistence(timeout: 15),
                      "回到前台之后编辑器没了")
        XCTAssertTrue(waitForPageIndicator(app, timeout: 10), "回到前台之后页码不见了")
        let resumed = waitForInk(app, timeout: 10) { $0.length >= before - 20 }
        XCTAssertGreaterThanOrEqual(resumed.length, before - 20,
                                    "书底切后台再回来墨迹少了"
                                    + "（\(before) → \(resumed.length)）")
        XCTAssertEqual(pageCount(app), 6, "回到前台之后页数变了")

        let added = drawStroke(app, from: CGVector(dx: 0.30, dy: 0.54),
                               to: CGVector(dx: 0.70, dy: 0.62))
        XCTAssertGreaterThan(added, 20, "回到前台之后书底写不出墨")
    }

    // MARK: - 9. 书底进全屏阅读，画完退出仍保留

    func test09_fullScreenAtBottom_drawsAndKeepsInk() {
        let app = launch(fingerDraws: true, extra: stableExtras)
        openNewNote(app)
        growBook(to: 6, in: app)
        goToLastPage(app)

        let before = drawStroke(app, from: CGVector(dx: 0.30, dy: 0.34),
                                to: CGVector(dx: 0.70, dy: 0.42))
        XCTAssertGreaterThan(before, 20, "进全屏之前书底写不出墨")
        let totalBefore = inkState(app).length

        let enter = app.buttons["全屏阅读"]
        XCTAssertTrue(enter.waitForExistence(timeout: 8), "找不到全屏阅读")
        enter.tap()
        let exit = app.buttons["退出全屏"]
        XCTAssertTrue(exit.waitForExistence(timeout: 8), "进入全屏后没有退出入口")
        usleep(1_000_000)

        // 全屏下工具栏隐藏，当前工具仍是钢笔；只验「还能落到画布上」
        let inFullScreen = drawStroke(app, from: CGVector(dx: 0.34, dy: 0.40),
                                      to: CGVector(dx: 0.70, dy: 0.50))
        XCTAssertGreaterThan(inFullScreen, 20, "全屏阅读里写不出墨")
        let totalInFullScreen = inkState(app).length
        XCTAssertGreaterThan(totalInFullScreen, totalBefore, "全屏里的笔迹没有累加")

        exit.tap()
        XCTAssertTrue(app.buttons["返回笔记列表"].waitForExistence(timeout: 8),
                      "退出全屏后没有回到编辑器")
        XCTAssertTrue(waitForPageIndicator(app, timeout: 10), "退出全屏后页码不见了")
        XCTAssertEqual(pageCount(app), 6, "退出全屏后页数变了")
        let kept = waitForInk(app, timeout: 8) { $0.length >= totalInFullScreen - 30 }
        XCTAssertGreaterThanOrEqual(kept.length, totalInFullScreen - 30,
                                    "退出全屏后墨迹少了"
                                    + "（全屏=\(totalInFullScreen) 现在=\(kept.length)）")
    }

    // MARK: - 10. 书底 → 书顶 → 书底快速跳转，窗口反复重排后仍能写、能存

    func test10_rapidExtremeJumps_keepInk() {
        let app = launch(fingerDraws: true, extra: stableExtras)
        openNewNote(app)
        growBook(to: 12, in: app)
        goToLastPage(app)
        XCTAssertEqual(pageNumber(app), 12, "没有停在末页")

        let bottom = drawStroke(app, from: CGVector(dx: 0.30, dy: 0.34),
                                to: CGVector(dx: 0.70, dy: 0.42))
        XCTAssertGreaterThan(bottom, 20, "书底写不出墨")
        let afterBottom = inkState(app).length

        goToFirstPage(app, pageCount: 12)
        XCTAssertEqual(pageNumber(app), 1, "没有回到首页")
        let top = drawStroke(app, from: CGVector(dx: 0.30, dy: 0.44),
                             to: CGVector(dx: 0.70, dy: 0.52))
        XCTAssertGreaterThan(top, 20, "书顶写不出墨")
        let afterTop = inkState(app).length
        XCTAssertGreaterThan(afterTop, afterBottom, "从书底跳回书顶后墨迹没有增加")

        goToLastPage(app)
        XCTAssertEqual(pageNumber(app), 12, "第二次没有跳到末页")
        let secondBottom = drawStroke(app, from: CGVector(dx: 0.32, dy: 0.56),
                                      to: CGVector(dx: 0.68, dy: 0.64))
        XCTAssertGreaterThan(secondBottom, 20, "第二次回到书底写不出墨")
        let total = inkState(app).length
        XCTAssertGreaterThan(total, afterTop, "第二次回书底后墨迹没有增加")

        app.buttons["返回笔记列表"].tap()
        let card = noteCard(app)
        XCTAssertTrue(card.waitForExistence(timeout: 15), "回列表找不到笔记")
        card.tap()
        XCTAssertTrue(app.buttons["返回笔记列表"].waitForExistence(timeout: 15),
                      "没能重新进入笔记")
        XCTAssertTrue(waitForPageIndicator(app, timeout: 15), "重进之后页码没出现")
        usleep(2_000_000)
        setContinuousScroll(true, in: app)
        XCTAssertEqual(pageCount(app), 12, "重进之后页数变了")
        let kept = waitForInk(app, timeout: 12) { $0.length >= total - 30 }
        XCTAssertGreaterThanOrEqual(kept.length, total - 30,
                                    "书底 / 书顶往返之后墨迹丢了"
                                    + "（\(total) → \(kept.length)）")
    }

    // MARK: - 小工具

    /// 底栏页码里的当前页号
    private func pageNumber(_ app: XCUIApplication) -> Int? {
        Int(pageIndicator(app).split(separator: "/").first?
            .trimmingCharacters(in: .whitespaces) ?? "")
    }

    /// 通过「更多 → 插入新页面」把笔记涨到 total 页（条件驱动，点击被吞会自动补）
    private func growBook(to total: Int, in app: XCUIApplication,
                          file: StaticString = #filePath, line: UInt = #line) {
        var attempts = 0
        while (pageCount(app) ?? 1) < total, attempts < total + 10 {
            attempts += 1
            let before = pageCount(app) ?? 1
            tapMoreMenu("插入新页面", in: app)
            let deadline = Date().addingTimeInterval(6)
            while Date() < deadline, (pageCount(app) ?? before) <= before {
                usleep(200_000)
            }
            usleep(350_000)
        }
        XCTAssertEqual(pageCount(app), total, "插页之后页数不对", file: file, line: line)
        usleep(1_000_000)     // 等连续画布按新页数重建
    }

    /// 逐页点到目标页（下一页 / 上一页被吞时自动补点）
    private func jumpToPage(_ target: Int, in app: XCUIApplication,
                            file: StaticString = #filePath, line: UInt = #line) {
        let deadline = Date().addingTimeInterval(30)
        while Date() < deadline {
            if pageNumber(app) == target {
                usleep(700_000)       // 等页面停稳再落笔
                return
            }
            let current = pageNumber(app) ?? 1
            let button = app.buttons[target > current ? "nextPage" : "prevPage"]
            if button.exists, button.isEnabled {
                button.tap()
            }
            usleep(500_000)
        }
        XCTFail("跳不到第 \(target) 页（当前 \(pageIndicator(app))）", file: file, line: line)
    }

    private func waitForPage(_ expected: String, in app: XCUIApplication,
                             timeout: TimeInterval) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if pageIndicator(app) == expected { return true }
            usleep(80_000)
        }
        return pageIndicator(app) == expected
    }

    private func waitForPageCount(_ expected: Int, in app: XCUIApplication,
                                  timeout: TimeInterval) -> Int {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if pageCount(app) == expected { return expected }
            usleep(120_000)
        }
        return pageCount(app) ?? -1
    }
}
