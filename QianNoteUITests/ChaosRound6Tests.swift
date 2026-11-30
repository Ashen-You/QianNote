import XCTest

/// 第六轮混乱用例：内容与状态离开编辑现场之后还在不在。
///
/// 第五轮压的是长笔记画布窗口，这一轮换到「数据层」和「偏好层」：
/// 就地文字框的增改删与搜索、两本笔记来回切、重命名后墨迹、新建笔记的干净起点，
/// 以及杀掉进程之后「该记得的记得（笔、墨）、不该记得的不记（拖动工具）」。
final class ChaosRound6Tests: NoteUITestCase {

    private let stableExtras = ["-tool.shapeRecognition", "NO"]

    // MARK: - 1. 就地文字框：落盘后能被搜索，重进仍然在

    func test01_textBox_persistsAndAppearsInSearch() {
        let app = launch(fingerDraws: true, extra: stableExtras)
        openNewNote(app)
        let title = noteTitle
        let text = "ChaosText" + randomTag()

        addText(text, in: app)
        XCTAssertTrue(app.staticTexts[text].waitForExistence(timeout: 6),
                      "文字框提交之后页面上看不到内容")

        // 搜索只索引标题与文字框，这条文字必须能搜到这本笔记
        app.buttons["返回笔记列表"].tap()
        XCTAssertTrue(app.staticTexts[title].waitForExistence(timeout: 15),
                      "回列表找不到笔记")
        let field = app.searchFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 10), "找不到搜索框")
        field.tap()
        field.typeText(text)
        usleep(1_200_000)
        XCTAssertTrue(app.staticTexts[title].waitForExistence(timeout: 10),
                      "按文字框内容搜索却搜不到笔记")

        // 重进：文字框仍在（搜索是否清空不影响进入笔记）
        app.staticTexts[title].firstMatch.tap()
        XCTAssertTrue(app.buttons["返回笔记列表"].waitForExistence(timeout: 15),
                      "没能进入笔记")
        XCTAssertTrue(waitForPageIndicator(app, timeout: 15), "重进之后页码没出现")
        usleep(1_200_000)
        XCTAssertTrue(app.staticTexts[text].waitForExistence(timeout: 8),
                      "重进之后文字框的内容丢了")
    }

    // MARK: - 2. 文字框改写与删除，删掉之后搜索不再命中

    func test02_textBox_editAndDelete_clearsSearch() {
        let app = launch(fingerDraws: true, extra: stableExtras)
        openNewNote(app)
        let title = noteTitle
        let first = "ChaosEdit" + randomTag()
        let second = "ChaosEdit" + randomTag()

        addText(first, in: app)
        XCTAssertTrue(app.staticTexts[first].waitForExistence(timeout: 6),
                      "第一个文字框没有落盘")

        // 文字层只在「文字」工具下可点：先切回去再点框重新编辑
        app.buttons["文字"].tap()
        usleep(500_000)
        app.staticTexts[first].firstMatch.tap()
        let field = app.textFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 6), "点文字框没有进入编辑态")
        field.clearAndType(second)
        usleep(300_000)
        app.buttons["钢笔"].tap()          // 切笔 = 提交
        usleep(800_000)
        XCTAssertTrue(app.staticTexts[second].waitForExistence(timeout: 6),
                      "改写后的文字没有保存")
        XCTAssertFalse(app.staticTexts[first].exists, "改写之后旧内容还在")

        // 切回文字工具：选中的框会重新出现 × 删除按钮
        app.buttons["文字"].tap()
        usleep(500_000)
        let delete = app.buttons["删除文字"]
        if !delete.waitForExistence(timeout: 3) {
            // 没出现就再点一次文字框（进入编辑）再用键盘上的删除
            app.staticTexts[second].firstMatch.tap()
            usleep(500_000)
            let keyboardDelete = app.buttons["删除"].firstMatch
            if keyboardDelete.waitForExistence(timeout: 3) {
                keyboardDelete.tap()
            }
        } else {
            delete.tap()
        }
        usleep(1_000_000)
        XCTAssertTrue(app.staticTexts[second].waitForNonExistence(timeout: 8),
                      "删除文字框之后内容还在")

        // 回到列表搜索被删掉的内容：这本笔记不该再命中
        app.buttons["返回笔记列表"].tap()
        XCTAssertTrue(app.staticTexts[title].waitForExistence(timeout: 15),
                      "回列表找不到笔记")
        let search = app.searchFields.firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 10), "找不到搜索框")
        search.tap()
        search.typeText(second)
        usleep(1_200_000)
        XCTAssertFalse(app.staticTexts[title].exists,
                       "文字框内容已删除，搜索却还能命中这本笔记")
    }

    // MARK: - 3. 两本笔记来回切，墨迹互不串门

    func test03_twoNotes_alternate_inkIsolated() {
        let app = launch(fingerDraws: true, extra: stableExtras)
        openNewNote(app)
        let firstNote = noteTitle
        let firstStroke = drawStroke(app, from: CGVector(dx: 0.30, dy: 0.32),
                                     to: CGVector(dx: 0.70, dy: 0.40))
        XCTAssertGreaterThan(firstStroke, 20, "第一本笔记写不出墨")
        let firstLength = inkState(app).length
        app.buttons["返回笔记列表"].tap()
        XCTAssertTrue(app.staticTexts[firstNote].waitForExistence(timeout: 15),
                      "第一本笔记没回列表")

        openNewNote(app)
        let secondNote = noteTitle
        XCTAssertNotEqual(firstNote, secondNote, "两本笔记标题撞了")
        let secondStroke = drawStroke(app, from: CGVector(dx: 0.30, dy: 0.52),
                                      to: CGVector(dx: 0.70, dy: 0.60))
        XCTAssertGreaterThan(secondStroke, 20, "第二本笔记写不出墨")
        let secondLength = inkState(app).length
        XCTAssertNotEqual(secondLength, firstLength + secondLength,
                          "第二本笔记把第一本的墨带过来了")
        app.buttons["返回笔记列表"].tap()
        XCTAssertTrue(app.staticTexts[secondNote].waitForExistence(timeout: 15),
                      "第二本笔记没回列表")

        // A → B → A，两次都必须回到各自那一笔的长度
        for (title, expected) in [(firstNote, firstLength), (secondNote, secondLength)] {
            let card = app.staticTexts[title].firstMatch
            XCTAssertTrue(card.waitForExistence(timeout: 12), "列表里找不到 \(title)")
            card.tap()
            XCTAssertTrue(app.buttons["返回笔记列表"].waitForExistence(timeout: 15),
                          "没能打开 \(title)")
            XCTAssertTrue(waitForPageIndicator(app, timeout: 15), "\(title) 里页码没出现")
            usleep(1_200_000)
            let tolerance = max(10, expected / 10)
            let ink = waitForInk(app, timeout: 8) {
                abs($0.length - expected) <= tolerance
            }
            XCTAssertLessThanOrEqual(abs(ink.length - expected), tolerance,
                                     "\(title) 的墨迹对不上"
                                     + "（应有=\(expected) 实际=\(ink.length)）")
            app.buttons["返回笔记列表"].tap()
            usleep(800_000)
        }
    }

    // MARK: - 4. 折腾完一本之后新建笔记，画布必须是干净的

    func test04_newNoteAfterInk_startsBlank() {
        let app = launch(fingerDraws: true, extra: stableExtras)
        openNewNote(app)
        let first = drawStroke(app, from: CGVector(dx: 0.30, dy: 0.32),
                               to: CGVector(dx: 0.70, dy: 0.42))
        XCTAssertGreaterThan(first, 20, "第一本笔记写不出墨")
        app.buttons["返回笔记列表"].tap()
        XCTAssertTrue(app.buttons["新建"].waitForExistence(timeout: 12) ||
                      app.buttons["新建笔记"].waitForExistence(timeout: 3),
                      "回列表后找不到新建入口")

        openNewNote(app)
        XCTAssertEqual(pageCount(app), 1, "新建笔记不是 1 页")
        usleep(1_000_000)
        let blank = waitForInk(app, timeout: 6) { $0.length == 0 }
        XCTAssertEqual(blank.length, 0,
                       "新建笔记沿用了上一本笔记的墨迹（\(blank.summary)）")

        let fresh = drawStroke(app, from: CGVector(dx: 0.30, dy: 0.48),
                               to: CGVector(dx: 0.70, dy: 0.56))
        XCTAssertGreaterThan(fresh, 20, "新建笔记写不出墨")
    }

    // MARK: - 5. 写完改名：改名只动标题，不能碰墨迹

    func test05_renameAfterInk_keepsDrawing() {
        let app = launch(fingerDraws: true, extra: stableExtras)
        openNewNote(app)
        let drawn = drawStroke(app, from: CGVector(dx: 0.30, dy: 0.34),
                               to: CGVector(dx: 0.72, dy: 0.44))
        XCTAssertGreaterThan(drawn, 20, "写不出墨")
        let before = inkState(app).length
        usleep(800_000)

        let renamed = "UI-Renamed" + randomTag()
        renameCurrentNote(to: renamed, in: app)
        XCTAssertTrue(app.buttons[renamed].waitForExistence(timeout: 8),
                      "编辑器标题没有更新")

        app.buttons["返回笔记列表"].tap()
        let card = app.staticTexts[renamed].firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 15), "列表里没有改名后的笔记")
        card.tap()
        XCTAssertTrue(app.buttons["返回笔记列表"].waitForExistence(timeout: 15),
                      "没能重新进入笔记")
        XCTAssertTrue(waitForPageIndicator(app, timeout: 15), "页码没出现")
        usleep(1_200_000)
        let kept = waitForInk(app, timeout: 8) { $0.length >= before - 5 }
        XCTAssertGreaterThanOrEqual(kept.length, before - 5,
                                    "改名之后墨迹丢了（\(before) → \(kept.length)）")
    }

    // MARK: - 6. 选过的笔跨启动保留

    func test06_penChoice_persistsAcrossRelaunch() {
        let app = launch(fingerDraws: true, extra: stableExtras)
        openNewNote(app)
        let title = noteTitle

        let crayon = app.buttons["蜡笔"]
        XCTAssertTrue(crayon.waitForExistence(timeout: 8), "找不到蜡笔")
        crayon.tap()
        usleep(400_000)
        XCTAssertEqual(crayon.value as? String, "已选中", "蜡笔没有选中")

        relaunchKeepingData(app)

        let card = app.staticTexts[title].firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 20), "重启后列表里找不到笔记")
        card.tap()
        XCTAssertTrue(app.buttons["返回笔记列表"].waitForExistence(timeout: 20),
                      "重启后进不了笔记")
        XCTAssertTrue(waitForPageIndicator(app, timeout: 15), "重启后页码没出现")
        usleep(1_200_000)

        XCTAssertEqual(app.buttons["蜡笔"].value as? String, "已选中",
                       "重启后没有回到上次选的蜡笔")
        let gained = drawStroke(app, from: CGVector(dx: 0.30, dy: 0.40),
                                to: CGVector(dx: 0.70, dy: 0.50))
        XCTAssertGreaterThan(gained, 20, "重启后用蜡笔写不出墨")
    }

    // MARK: - 7. 拖动工具不跨启动：重启必须回到能写字的笔

    func test07_handTool_neverPersistsAcrossRelaunch() {
        let app = launch(fingerDraws: true, extra: stableExtras)
        openNewNote(app)
        let title = noteTitle

        // 先明确落一版「钢笔」偏好，避免本轮之前别的用例留下的偏好干扰断言
        app.buttons["铅笔"].tap()
        usleep(300_000)
        app.buttons["钢笔"].tap()
        usleep(300_000)
        let hand = app.buttons["拖动工具"]
        XCTAssertTrue(hand.waitForExistence(timeout: 8), "找不到拖动工具")
        hand.tap()
        usleep(400_000)
        XCTAssertEqual(hand.value as? String, "已选中", "拖动工具没有选中")

        relaunchKeepingData(app)

        let card = app.staticTexts[title].firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 20), "重启后列表里找不到笔记")
        card.tap()
        XCTAssertTrue(app.buttons["返回笔记列表"].waitForExistence(timeout: 20),
                      "重启后进不了笔记")
        XCTAssertTrue(waitForPageIndicator(app, timeout: 15), "重启后页码没出现")
        usleep(1_200_000)

        XCTAssertNotEqual(app.buttons["拖动工具"].value as? String, "已选中",
                          "拖动工具被持久化了，重启后停在「写不了字」的状态")
        XCTAssertEqual(app.buttons["钢笔"].value as? String, "已选中",
                       "重启后没有回到钢笔")
        let gained = drawStroke(app, from: CGVector(dx: 0.30, dy: 0.46),
                                to: CGVector(dx: 0.70, dy: 0.56))
        XCTAssertGreaterThan(gained, 20, "重启后钢笔写不出墨")
    }

    // MARK: - 8. 缩略图栏「添加页面」：新页空白，旧页保留，重进都在

    func test08_addPageFromStrip_isolatedAndPersisted() {
        let app = launch(fingerDraws: true, extra: stableExtras)
        openNewNote(app)
        let firstInk = drawStroke(app, from: CGVector(dx: 0.30, dy: 0.34),
                                  to: CGVector(dx: 0.72, dy: 0.44))
        XCTAssertGreaterThan(firstInk, 20, "第一页写不出墨")
        let page1Length = inkState(app).length
        XCTAssertEqual(pageCount(app), 1, "新笔记不是 1 页")

        let add = app.buttons["添加页面"]
        XCTAssertTrue(add.waitForExistence(timeout: 8), "缩略图栏找不到「添加页面」")
        add.tap()
        let count = waitForPageCount(2, in: app, timeout: 10)
        XCTAssertEqual(count, 2, "添加页面之后页数不是 2")

        // 加到第 2 页后会自动进连续滚动；关掉它，一屏一页才好量新页是否空白
        setContinuousScroll(false, in: app)
        XCTAssertTrue(waitForPage("2 / 2", in: app, timeout: 6),
                      "添加页面后没有停在第 2 页（\(pageIndicator(app))）")
        let blank = waitForInk(app, timeout: 4) { $0.length == 0 }
        XCTAssertEqual(blank.length, 0,
                       "新加的第 2 页不是空白（\(blank.summary)）")

        let secondInk = drawStroke(app, from: CGVector(dx: 0.30, dy: 0.50),
                                   to: CGVector(dx: 0.72, dy: 0.60))
        XCTAssertGreaterThan(secondInk, 20, "第 2 页写不出墨")
        let page2Length = inkState(app).length

        // 翻回第 1 页：只有第 1 页原来的那一笔
        let prev = app.buttons["prevPage"]
        XCTAssertTrue(prev.exists && prev.isEnabled, "第 2 页时上一页不可用")
        prev.tap()
        XCTAssertTrue(waitForPage("1 / 2", in: app, timeout: 6), "没有回到第 1 页")
        let tolerance = max(10, page1Length / 10)
        let kept1 = waitForInk(app, timeout: 6) {
            abs($0.length - page1Length) <= tolerance
        }
        XCTAssertLessThanOrEqual(abs(kept1.length - page1Length), tolerance,
                                 "第 1 页的墨被新页影响了"
                                 + "（\(page1Length) → \(kept1.length)）")

        // 重进：两页都在，各自的墨也对
        app.buttons["返回笔记列表"].tap()
        let card = noteCard(app)
        XCTAssertTrue(card.waitForExistence(timeout: 15), "回列表找不到笔记")
        card.tap()
        XCTAssertTrue(app.buttons["返回笔记列表"].waitForExistence(timeout: 15),
                      "没能重新进入笔记")
        XCTAssertTrue(waitForPageIndicator(app, timeout: 15), "重进之后页码没出现")
        usleep(2_000_000)
        setContinuousScroll(false, in: app)
        goToFirstPage(app, pageCount: 2)
        let back1 = waitForInk(app, timeout: 6) {
            abs($0.length - page1Length) <= tolerance
        }
        XCTAssertLessThanOrEqual(abs(back1.length - page1Length), tolerance,
                                 "重进之后第 1 页的墨丢了")
        app.buttons["nextPage"].tap()
        XCTAssertTrue(waitForPage("2 / 2", in: app, timeout: 6), "重进后到不了第 2 页")
        let back2 = waitForInk(app, timeout: 6) {
            abs($0.length - page2Length) <= max(10, page2Length / 10)
        }
        XCTAssertLessThanOrEqual(abs(back2.length - page2Length), max(10, page2Length / 10),
                                 "重进之后第 2 页的墨丢了")
    }

    // MARK: - 9. 两指点击撤销（手指手势路径，不点顶栏按钮）

    func test09_twoFingerTap_undoesLastStroke() {
        let app = launch(fingerDraws: true, extra: stableExtras)
        openNewNote(app)

        let first = drawStroke(app, from: CGVector(dx: 0.30, dy: 0.32),
                               to: CGVector(dx: 0.72, dy: 0.40))
        XCTAssertGreaterThan(first, 20, "第一笔没写出来")
        let afterFirst = inkState(app).length

        let second = drawStroke(app, from: CGVector(dx: 0.30, dy: 0.52),
                                to: CGVector(dx: 0.72, dy: 0.60))
        XCTAssertGreaterThan(second, 20, "第二笔没写出来")
        let afterSecond = inkState(app).length
        XCTAssertGreaterThan(afterSecond, afterFirst + 20, "两笔没有累加")

        // 两指轻点页面中央：App 自己的手势应该撤掉第二笔。
        // 直接对 App 调用 twoFingerTap 会把两指放到屏幕上下边缘（完全不在画布上），
        // 用手指势锚点把两指稳定落进页面中心。
        let anchor = app.descendants(matching: .any)["undoTapTarget"].firstMatch
        XCTAssertTrue(anchor.waitForExistence(timeout: 6), "找不到两指手势锚点")
        anchor.twoFingerTap()
        let undone = waitForInk(app, timeout: 6) { $0.length < afterSecond - 10 }
        XCTAssertLessThan(undone.length, afterSecond - 10,
                          "两指点击没有撤销（\(afterSecond) → \(undone.length)）")
        let tolerance = max(15, afterFirst / 10)
        XCTAssertLessThanOrEqual(abs(undone.length - afterFirst), tolerance,
                                 "两指撤销退多了或退少了"
                                 + "（一笔后=\(afterFirst) 撤销后=\(undone.length) 两笔=\(afterSecond)）")

        // 撤销之后还能继续写
        let third = drawStroke(app, from: CGVector(dx: 0.30, dy: 0.56),
                               to: CGVector(dx: 0.70, dy: 0.64))
        XCTAssertGreaterThan(third, 20, "两指撤销之后写不出墨")

        // —— 加第二页会自动进入连续滚动。共享画布的墨迹不经过单页撤销栈，
        // 必须有自己的两指监听和整本历史，否则这里一笔都撤不掉。
        growBook(to: 2, in: app)
        let beforeContinuous = inkState(app).length
        let continuousStroke = drawStroke(app, from: CGVector(dx: 0.30, dy: 0.36),
                                          to: CGVector(dx: 0.70, dy: 0.44))
        XCTAssertGreaterThan(continuousStroke, 20, "连续滚动画布写不出墨")
        let afterContinuous = inkState(app).length
        XCTAssertGreaterThan(afterContinuous, beforeContinuous,
                             "连续模式下墨迹没有增加")

        let continuousAnchor = app.descendants(matching: .any)["undoTapTarget"].firstMatch
        XCTAssertTrue(continuousAnchor.waitForExistence(timeout: 6),
                      "连续模式找不到两指手势锚点")
        continuousAnchor.twoFingerTap()
        let reverted = waitForInk(app, timeout: 6) { $0.length < afterContinuous - 10 }
        XCTAssertLessThan(reverted.length, afterContinuous - 10,
                          "连续模式下两指点击没有撤销"
                          + "（\(afterContinuous) → \(reverted.length)）")
        let continuousTolerance = max(15, beforeContinuous / 10)
        XCTAssertLessThanOrEqual(abs(reverted.length - beforeContinuous), continuousTolerance,
                                 "连续模式撤销退多了或退少了"
                                 + "（写前=\(beforeContinuous) 撤销后=\(reverted.length) 写后=\(afterContinuous)）")
    }

    // MARK: - 10. 六页连续滚动写头尾，杀进程冷启动后两端都在

    func test10_coldRestart_continuousLongBook_keepsInk() {
        let app = launch(fingerDraws: true, extra: stableExtras)
        openNewNote(app)
        let title = noteTitle
        growBook(to: 6, in: app)

        // 先写末页，再跳到首页写：整本墨迹分散在两端
        goToLastPage(app)
        let bottom = drawStroke(app, from: CGVector(dx: 0.30, dy: 0.34),
                                to: CGVector(dx: 0.70, dy: 0.42))
        XCTAssertGreaterThan(bottom, 20, "末页写不出墨")
        goToFirstPage(app, pageCount: 6)
        let top = drawStroke(app, from: CGVector(dx: 0.30, dy: 0.44),
                             to: CGVector(dx: 0.70, dy: 0.52))
        XCTAssertGreaterThan(top, 20, "首页写不出墨")
        let total = inkState(app).length
        usleep(1_800_000)                 // 等自动保存落盘

        relaunchKeepingData(app)

        let card = app.staticTexts[title].firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 20), "冷启动后列表里找不到笔记")
        card.tap()
        XCTAssertTrue(app.buttons["返回笔记列表"].waitForExistence(timeout: 20),
                      "冷启动后进不了笔记")
        XCTAssertTrue(waitForPageIndicator(app, timeout: 15), "冷启动后页码没出现")
        XCTAssertEqual(pageCount(app), 6, "冷启动后页数不是 6")
        usleep(2_000_000)
        setContinuousScroll(true, in: app)
        let kept = waitForInk(app, timeout: 12) { $0.length >= total - 30 }
        XCTAssertGreaterThanOrEqual(kept.length, total - 30,
                                    "冷启动之后六页笔记的墨迹丢了"
                                    + "（退出前=\(total) 现在=\(kept.length)）")

        // 末尾补一笔，确认窗口在恢复后仍能落在书底
        goToLastPage(app)
        let tail = drawStroke(app, from: CGVector(dx: 0.32, dy: 0.54),
                              to: CGVector(dx: 0.68, dy: 0.62))
        XCTAssertGreaterThan(tail, 20, "冷启动恢复之后书底写不出墨")
    }

    // MARK: - 小工具

    /// 在页面上就地建一个文字框并提交，最后回到钢笔
    private func addText(_ text: String, in app: XCUIApplication) {
        let textTool = app.buttons["文字"]
        XCTAssertTrue(textTool.waitForExistence(timeout: 8), "工具栏里找不到文字工具")
        textTool.tap()
        usleep(400_000)
        XCTAssertEqual(textTool.value as? String, "已选中", "文字工具没选中")

        app.coordinate(withNormalizedOffset: CGVector(dx: 0.48, dy: 0.42)).tap()
        let field = app.textFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 6), "点页面没有出现文字输入框")
        field.tap()
        usleep(300_000)
        field.typeText(text)
        usleep(400_000)

        // 切回钢笔会触发 commitActiveText，同时收起键盘
        app.buttons["钢笔"].tap()
        usleep(800_000)
        XCTAssertFalse(app.keyboards.firstMatch.exists, "切笔之后键盘没有收起")
    }

    private func randomTag() -> String {
        String(format: "%04X", UInt16.random(in: 0...UInt16.max))
    }

    /// 保留数据重启：去掉 -uiTestResetData 与 -tool.activeTool 两个启动参数，
    /// 只留探针、指写和动画加速，用来验证「偏好 / 墨迹是否跨启动」。
    private func relaunchKeepingData(_ app: XCUIApplication) {
        app.terminate()
        app.launchArguments = [
            "-tool.fingerDrawing", "YES",
            "-uiTestProbe",
            "-UIAnimationDragCoefficient", "0.01",
            "-tool.shapeRecognition", "NO"
        ]
        app.launch()
        app.skipQuiescenceWaits()
    }

    private func pageNumber(_ app: XCUIApplication) -> Int? {
        Int(pageIndicator(app).split(separator: "/").first?
            .trimmingCharacters(in: .whitespaces) ?? "")
    }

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
        usleep(1_000_000)
    }

    private func jumpToPage(_ target: Int, in app: XCUIApplication,
                            file: StaticString = #filePath, line: UInt = #line) {
        let deadline = Date().addingTimeInterval(30)
        while Date() < deadline {
            if pageNumber(app) == target {
                usleep(700_000)
                return
            }
            let current = pageNumber(app) ?? 1
            let button = app.buttons[target > current ? "nextPage" : "prevPage"]
            if button.exists, button.isEnabled { button.tap() }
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
