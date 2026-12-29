import AppKit
import CommandAPI
import ImageAccess
import XCTest

@testable import Annotation
@testable import Capture
@testable import Clipboard

final class ImageTests: XCTestCase {
    private let black: [UInt8] = [0, 0, 0, 255]

    /// 左半分が白、右半分が赤
    private func makePhoto() throws -> Frame {
        let bitmap = try makeBitmap()
        bitmap.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
        bitmap.fill(CGRect(x: 0, y: 0, width: 300, height: 400))
        bitmap.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1))
        bitmap.fill(CGRect(x: 300, y: 0, width: 300, height: 400))
        return Frame(try XCTUnwrap(bitmap.makeImage()), scale: 2)
    }

    private func mark(_ tool: Tool, _ path: CGPoint...) -> Mark? { .drawn(tool, path, ink: .blue, weight: .medium) }

    func testFrame() throws {
        let bitmap = try makeBitmap()
        let frame = Frame(try XCTUnwrap(bitmap.makeImage()), scale: 2)
        XCTAssertEqual(frame.preview.size, CGSize(width: 300, height: 200))
        let png = try XCTUnwrap(NSBitmapImageRep(data: try frame.pngData()))
        XCTAssertEqual(png.pixelsWide, 600)
        XCTAssertEqual(png.size.width, 300, accuracy: 1)
    }

    @MainActor func testAnnotation() async throws {
        let photo = try makePhoto()
        let renderer = Renderer(scale: 2)
        let original = try pixels(photo.pixels)
        // 右下から左上へ、画像の外から引く
        let hidden = try XCTUnwrap(mark(.blackOut, CGPoint(x: 650.5, y: 300.5), CGPoint(x: 500.5, y: 200.5)))
        let censored = try renderer.flatten([hidden], on: photo)
        XCTAssertEqual(CGSize(width: censored.pixels.width, height: censored.pixels.height), CGSize(width: 600, height: 400))
        XCTAssertEqual(censored.pointSize, photo.pointSize)
        let covered = try pixels(censored.pixels)
        XCTAssertTrue((200...300).allSatisfy { y in (500..<600).allSatisfy { covered($0, y) == black } })
        for (x, y) in [(499, 250), (550, 199), (550, 301)] { XCTAssertEqual(covered(x, y), original(x, y)) }
        // 黒塗りの下の色はモザイクを重ねても現れない
        let coarse = try XCTUnwrap(mark(.mosaic, CGPoint(x: 510, y: 210), CGPoint(x: 590, y: 290)))
        let both = try pixels(renderer.flatten([hidden, coarse], on: photo).pixels)
        XCTAssertTrue((210..<290).allSatisfy { y in (510..<590).allSatisfy { both($0, y) == black } })
        let edge = try XCTUnwrap(mark(.mosaic, CGPoint(x: 280, y: 0), CGPoint(x: 330, y: 40)))
        let mixed = try pixels(renderer.flatten([edge], on: photo).pixels)
        for y in 0..<32 { for x in 280..<312 { XCTAssertEqual(mixed(x, y), mixed(280, 0)) } }
        XCTAssertEqual(Int(mixed(280, 0)[1]), 255 * 20 / 32, accuracy: 2)  // 白 20 列と赤 12 列の平均
        XCTAssertEqual(mixed(329, 39), original(329, 39))
        let sliver = Frame(try XCTUnwrap(photo.pixels.cropping(to: CGRect(x: 298, y: 0, width: 3, height: 1))), scale: 2)
        let whole = Mark(shape: .mosaic(CGRect(x: 0, y: 0, width: 3, height: 1)), ink: .red, weight: .small)
        let blended = try pixels(renderer.flatten([whole], on: sliver).pixels)
        XCTAssertEqual(blended(0, 0), blended(2, 0))
        let dot = try pixels(renderer.flatten([XCTUnwrap(mark(.pen, CGPoint(x: 100, y: 50)))], on: photo).pixels)
        XCTAssertNotEqual(dot(100, 50), original(100, 50))
        XCTAssertEqual(dot(100, 350), original(100, 350))  // 上下が反転しない
        let point = CGPoint(x: 100, y: 50)
        for tool in [Tool.arrow, .rectangle, .text, .mosaic, .blackOut] { XCTAssertNil(mark(tool, point), "\(tool)") }

        var history = MarkHistory()
        func note(_ text: String) -> Mark { Mark(shape: .text(text, at: point), ink: .red, weight: .large) }
        history.setText(note(" \n"), replacing: nil)
        XCTAssertFalse(history.canUndo)
        history.setText(note("確認"), replacing: nil)
        history.setText(note("確認"), replacing: 0)
        history.setText(note("確認済み"), replacing: 0)
        history.undo()
        XCTAssertEqual(history.marks, [note("確認")])
        history.setText(note(""), replacing: 0)
        XCTAssertEqual(history.marks, [])
        XCTAssertFalse(history.canRedo)
        history.undo()
        XCTAssertEqual(history.marks, [note("確認")])
        history.redo()
        XCTAssertEqual(history.marks, [])
        history.undo()
        history.add(hidden)
        XCTAssertFalse(history.canRedo)
        XCTAssertEqual(history.marks, [note("確認"), hidden])
        let inside = CGPoint(x: 110, y: 60)
        let frameAround = try XCTUnwrap(mark(.rectangle, CGPoint(x: 80, y: 30), CGPoint(x: 400, y: 200)))
        let cover = try XCTUnwrap(mark(.blackOut, CGPoint(x: 80, y: 30), CGPoint(x: 400, y: 200)))
        XCTAssertEqual(renderer.text(at: inside, in: [note("確認"), frameAround]), 0)
        XCTAssertNil(renderer.text(at: inside, in: [note("確認"), cover]))
        XCTAssertNil(renderer.text(at: CGPoint(x: 90, y: 60), in: [note("確認")]))

        XCTAssertEqual(
            fittedRect(photo.pointSize, in: CGSize(width: 1000, height: 1000)), CGRect(x: 350, y: 400, width: 300, height: 200))
        XCTAssertEqual(
            fittedRect(CGSize(width: 2000, height: 1000), in: CGSize(width: 1000, height: 1000)),
            CGRect(x: 0, y: 250, width: 1000, height: 500))
        let session = AnnotationSession(photo)
        session.change { $0.add(hidden) }
        XCTAssertEqual(try pixels(session.composite)(550, 250), black)
        // 確定前の文字も出力に入り、失敗しても編集内容は残る
        session.commitUnfinished = { session.change { $0.setText(note("確認"), replacing: nil) } }
        let refused = try await session.finish { _ in
            XCTAssertTrue(session.busy)
            return false
        }
        XCTAssertNil(refused)
        XCTAssertFalse(session.busy)
        XCTAssertEqual(session.history.marks, [hidden, note("確認")])
        session.commitUnfinished = {}
        var sent: Frame?
        let finished = try await session.finish { sent = $0; return true }
        XCTAssertTrue(try XCTUnwrap(finished) === sent)
        XCTAssertEqual(try pixels(XCTUnwrap(finished).pixels)(550, 250), black)
        session.change { $0.undo() }
        session.change { $0.undo() }
        let untouched = try await session.finish(nil)
        XCTAssertEqual(try pixels(XCTUnwrap(untouched).pixels)(550, 250), original(550, 250))
        // ドラッグの途中で終えても、画面で隠した範囲は出力でも隠れる
        let canvas = AnnotationCanvas(session)
        canvas.frame = CGRect(x: 0, y: 0, width: 332, height: 232)  // 余白 16 pt、等倍
        func mouse(_ type: NSEvent.EventType, _ x: CGFloat, _ y: CGFloat) throws -> NSEvent {
            try XCTUnwrap(
                .mouseEvent(
                    with: type, location: canvas.convert(CGPoint(x: x + 16, y: y + 16), to: nil), modifierFlags: [],
                    timestamp: 0, windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        }
        session.tool = .blackOut
        canvas.mouseDown(with: try mouse(.leftMouseDown, 250, 100))
        canvas.mouseDragged(with: try mouse(.leftMouseDragged, 290, 140))
        XCTAssertTrue(canvas.hasUnfinishedMark)
        let early = try await session.finish(nil)
        canvas.mouseUp(with: try mouse(.leftMouseUp, 290, 140))
        XCTAssertEqual(try pixels(XCTUnwrap(early).pixels)(550, 250), black)
        XCTAssertEqual(session.history.marks.count, 1)
        // 入力中の取り消しは、描いたものに触れない
        session.tool = .text
        canvas.mouseDown(with: try mouse(.leftMouseDown, 20, 50))
        canvas.undo()
        XCTAssertNotNil(canvas.textView)
        XCTAssertEqual(session.history.marks.count, 1)
    }

    @MainActor func testAreaMarkup() async throws {
        // 範囲を選んだ後に、その場で描いたり撮り方を選んだりできる。描く前なら範囲を引き直せる
        let photo = try makePhoto()
        func picker(draws: Bool) -> (SelectionView, () -> [Selection]) {
            let panel = SelectionPanel(
                contentRect: CGRect(x: 0, y: 0, width: 800, height: 600), styleMask: .borderless,
                backing: .buffered, defer: true)
            let view = SelectionView(frame: CGRect(x: 0, y: 0, width: 800, height: 600))
            if draws { view.makeMarkup = { AreaMarkup(Frame(try copied(photo.pixels, CGRect(origin: .zero, size: $0.size)))) } }
            panel.contentView = view
            var results: [Selection] = []
            panel.finish = { if case .success(let selection) = $0 { results.append(selection) } }
            // 窓は view から弱く参照されるだけなので、結果と一緒に保持する
            return (view, { withExtendedLifetime(panel) { results } })
        }
        func drag(_ view: SelectionView, from start: CGPoint, to end: CGPoint) throws {
            func event(_ type: NSEvent.EventType, _ point: CGPoint) throws -> NSEvent {
                try XCTUnwrap(
                    .mouseEvent(
                        with: type, location: view.convert(point, to: nil), modifierFlags: [], timestamp: 0,
                        windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
            }
            view.mouseDown(with: try event(.leftMouseDown, start))
            view.mouseUp(with: try event(.leftMouseUp, end))
        }
        func press(_ view: SelectionView, _ key: UInt16) throws {
            view.keyDown(
                with: try XCTUnwrap(
                    .keyEvent(
                        with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0,
                        context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false,
                        keyCode: key)))
        }
        let first = CGRect(x: 100, y: 100, width: 300, height: 200)
        let (plain, taken) = picker(draws: false)
        try drag(plain, from: CGPoint(x: 100, y: 100), to: CGPoint(x: 400, y: 300))
        XCTAssertEqual(taken(), [Selection(rect: first, mode: .still)])

        let (asking, chosen) = picker(draws: true)
        try press(asking, 36)
        try drag(asking, from: CGPoint(x: 500, y: 450), to: CGPoint(x: 560, y: 500))
        XCTAssertEqual(asking.subviews.count, 2)
        try drag(asking, from: CGPoint(x: 100, y: 100), to: CGPoint(x: 400, y: 300))
        XCTAssertEqual(asking.subviews.count, 2)
        // メニューの余白を押しても、範囲は変わらない
        let edge = try XCTUnwrap(asking.subviews.last).frame
        try drag(asking, from: CGPoint(x: edge.minX + 1, y: edge.midY), to: CGPoint(x: edge.minX + 9, y: edge.maxY))
        XCTAssertEqual(asking.subviews.count, 2)
        XCTAssertEqual(chosen(), [])
        // Return は普通のスクリーンショット
        try press(asking, 36)
        XCTAssertEqual(chosen(), [Selection(rect: first, mode: .still)])

        for mode in [Selection.Mode.copy, .save, .scroll] {
            let (view, results) = picker(draws: true)
            try drag(view, from: CGPoint(x: 100, y: 100), to: CGPoint(x: 400, y: 300))
            view.choose(mode)
            XCTAssertEqual(results(), [Selection(rect: first, mode: mode)])
        }

        let (drawing, drawn) = picker(draws: true)
        try drag(drawing, from: CGPoint(x: 100, y: 100), to: CGPoint(x: 400, y: 300))
        let markup = try XCTUnwrap(drawing.markup as? AreaMarkup)
        let middle = CGPoint(x: 250, y: 200)
        func hit(_ point: CGPoint) -> NSView? { drawing.hitTest(drawing.convert(point, to: drawing.superview)) }
        // 道具を選ぶまでは、範囲の中のドラッグも引き直しになる
        XCTAssertTrue(hit(middle) === drawing)
        XCTAssertNil(markup.styles)
        markup.choose(.blackOut)
        XCTAssertNil(markup.styles)
        markup.choose(.arrow)
        XCTAssertNotNil(markup.styles)
        // ボタンの説明は画面の中に出て、次のボタンに移った後の「離れた」通知では消えない
        let bar = try XCTUnwrap(drawing.subviews.last)
        let shown = drawing.subviews.count
        drawing.showHint("Pen", for: bar)
        drawing.showHint("Arrow", for: bar)
        drawing.showHint("Pen", for: nil)
        XCTAssertEqual(drawing.subviews.count, shown + 1)
        XCTAssertTrue(drawing.bounds.contains(try XCTUnwrap(drawing.subviews.last).frame))
        drawing.showHint("Arrow", for: nil)
        XCTAssertEqual(drawing.subviews.count, shown)
        let label = CGSize(width: 90, height: 24)
        let display = CGRect(x: 0, y: 0, width: 800, height: 600)
        XCTAssertEqual(
            hintFrame(label, for: CGRect(x: 770, y: 560, width: 28, height: 26), in: display),
            CGRect(x: 706, y: 528, width: 90, height: 24))
        markup.choose(.blackOut)
        let canvas = try XCTUnwrap(hit(middle) as? AnnotationCanvas)
        for (type, point) in [
            (NSEvent.EventType.leftMouseDown, CGPoint(x: 150, y: 150)), (.leftMouseDragged, middle), (.leftMouseUp, middle),
        ] {
            let event = try XCTUnwrap(
                NSEvent.mouseEvent(
                    with: type, location: drawing.convert(point, to: nil), modifierFlags: [], timestamp: 0,
                    windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
            switch type {
            case .leftMouseDown: canvas.mouseDown(with: event)
            case .leftMouseDragged: canvas.mouseDragged(with: event)
            default: canvas.mouseUp(with: event)
            }
        }
        XCTAssertTrue(markup.hasMarks)
        // 描いた後は、範囲の引き直しでもスクロール撮影でも描いたものを失わない
        try drag(drawing, from: CGPoint(x: 500, y: 450), to: CGPoint(x: 560, y: 500))
        drawing.choose(.scroll)
        XCTAssertEqual(drawn(), [])
        XCTAssertTrue(drawing.markup === markup)
        let output = try await markup.finish().pixels
        XCTAssertEqual([output.width, output.height], [300, 200])
        let plainArea = try pixels(copied(photo.pixels, CGRect(origin: .zero, size: first.size)))
        let (blacked, untouchedArea) = (try pixels(output)(100, 75), try pixels(output)(20, 20))
        XCTAssertEqual(blacked, black)
        XCTAssertEqual(untouchedArea, plainArea(20, 20))
        markup.undo()
        XCTAssertFalse(markup.hasMarks)
        // 入力中の文字も、描いたものとしてすぐに伝わる
        markup.choose(.text)
        canvas.mouseDown(
            with: try XCTUnwrap(
                .mouseEvent(
                    with: .leftMouseDown, location: drawing.convert(middle, to: nil), modifierFlags: [], timestamp: 0,
                    windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)))
        let typing = try XCTUnwrap(canvas.textView)
        try await Task.sleep(for: .milliseconds(20))
        var changes = [Bool]()
        markup.changed = { changes.append(markup.hasMarks) }
        typing.insertText("あ", replacementRange: NSRange(location: 0, length: 0))
        try await Task.sleep(for: .milliseconds(20))
        XCTAssertEqual(changes.last, true)
        XCTAssertTrue(canvas.textView(typing, doCommandBy: #selector(NSResponder.cancelOperation(_:))))
        try await Task.sleep(for: .milliseconds(20))
        XCTAssertEqual(changes.last, false)
        drawing.choose(.scroll)
        XCTAssertEqual(drawn(), [Selection(rect: first, mode: .scroll)])
    }

    @MainActor func testTallImageInEditor() async throws {
        // 普通の画像は全体を収め、縦長の画像だけを幅に合わせる。拡大はしない
        let room = CGSize(width: 720, height: 400)
        XCTAssertEqual(canvasSize(CGSize(width: 300, height: 200), in: room), room)
        XCTAssertEqual(canvasSize(CGSize(width: 600, height: 700), in: room), room)
        XCTAssertEqual(canvasSize(CGSize(width: 1376, height: 8000), in: room), CGSize(width: 720, height: 4032))
        XCTAssertEqual(canvasSize(CGSize(width: 400, height: 5000), in: room), CGSize(width: 720, height: 5032))
        let sheet = try XCTUnwrap(
            CGContext(
                data: nil, width: 400, height: 5000, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        sheet.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
        sheet.fill(CGRect(x: 0, y: 0, width: 400, height: 5000))
        let tall = AnnotationSession(Frame(try XCTUnwrap(sheet.makeImage())))
        let canvas = AnnotationCanvas(tall)
        let scroller = CanvasScroller(canvas, image: tall.frame.pointSize)
        scroller.frame = CGRect(origin: .zero, size: room)
        scroller.layoutSubtreeIfNeeded()
        XCTAssertEqual(scroller.contentView.bounds.minY, 0)
        canvas.scroll(CGPoint(x: 0, y: 4632))
        // 窓の大きさを変えても、見ていた場所が残る
        scroller.frame.size.height = 300
        scroller.layoutSubtreeIfNeeded()
        XCTAssertEqual(scroller.contentView.bounds.minY, 4632)
        // 下のほうに引いた黒塗りが、出力の同じ位置に入る
        func drag(_ type: NSEvent.EventType, _ x: CGFloat, _ y: CGFloat) throws -> NSEvent {
            let left = (canvas.bounds.width - 400) / 2
            return try XCTUnwrap(
                .mouseEvent(
                    with: type, location: canvas.convert(CGPoint(x: x + left, y: y + 16), to: nil),
                    modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, eventNumber: 0,
                    clickCount: 1, pressure: 1))
        }
        tall.tool = .blackOut
        canvas.mouseDown(with: try drag(.leftMouseDown, 50, 4900))
        canvas.mouseDragged(with: try drag(.leftMouseDragged, 150, 4950))
        canvas.mouseUp(with: try drag(.leftMouseUp, 150, 4950))
        let output = try await tall.finish(nil)
        let result = try pixels(XCTUnwrap(output).pixels)
        XCTAssertEqual(result(100, 4925), black)
        XCTAssertEqual(result(100, 4800), [255, 255, 255, 255])
    }

    func testStitching() throws {
        // 40 px ごとに違う帯を描いた、縦長のページ
        func page(same: Bool = false, blank: Range<Int> = 0..<0) throws -> CGImage {
            let sheet = try XCTUnwrap(
                CGContext(
                    data: nil, width: 400, height: 3000, bitsPerComponent: 8, bytesPerRow: 0,
                    space: XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB)),
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            sheet.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
            sheet.fill(CGRect(x: 0, y: 0, width: 400, height: 3000))
            sheet.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 1))
            for row in 0..<75 {
                for bar in 0..<5 {
                    let width = 8 + (same ? 20 : (row * row * 31 + row * (bar * 17 + 7)) % 53)
                    sheet.fill(CGRect(x: 10 + bar * 70, y: 3000 - row * 40 - 32, width: width, height: 24))
                }
            }
            sheet.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
            sheet.fill(CGRect(x: 0, y: 3000 - blank.upperBound, width: 400, height: blank.count))
            return try XCTUnwrap(sheet.makeImage())
        }
        func shot(_ page: CGImage, _ offset: Int, cover: CGRect = .zero) throws -> CGImage {
            let view = try XCTUnwrap(
                CGContext(
                    data: nil, width: 400, height: 600, bitsPerComponent: 8, bytesPerRow: 0,
                    space: XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB)),
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            view.draw(
                try XCTUnwrap(page.cropping(to: CGRect(x: 0, y: offset, width: 400, height: 600))),
                in: CGRect(x: 0, y: 0, width: 400, height: 600))
            view.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 1, alpha: 1))
            view.fill(cover)
            return try XCTUnwrap(view.makeImage())
        }
        func same(_ image: CGImage, _ page: CGImage, from top: Int = 0) throws -> Bool {
            let (a, b) = (try pixels(image), try pixels(page))
            return (top..<image.height).allSatisfy { y in (0..<400).allSatisfy { a($0, y) == b($0, y) } }
        }
        let long = try page()
        var stitcher = Stitcher(ignoring: 40, limit: 1500)
        XCTAssertEqual(try stitcher.add(shot(long, 0)), .added)
        XCTAssertEqual(try stitcher.add(shot(long, 0)), .unchanged)
        XCTAssertEqual(try stitcher.add(shot(long, 130)), .added)
        XCTAssertEqual(stitcher.height, 730)
        // 上に戻しても重複しない
        XCTAssertEqual(try stitcher.add(shot(long, 50)), .unchanged)
        // 飛ばすと止まり、戻ると続きから再開する
        XCTAssertEqual(try stitcher.add(shot(long, 1200)), .lost)
        XCTAssertEqual(stitcher.height, 730)
        XCTAssertEqual(try stitcher.add(shot(long, 400)), .added)
        XCTAssertEqual(stitcher.height, 1000)
        // 大きさが変わったものは受け付けない
        XCTAssertThrowsError(try stitcher.add(long)) { XCTAssertEqual($0 as? Failure, .invalid) }
        XCTAssertEqual(try stitcher.add(shot(long, 800)), .added)
        // 上限ちょうどまで残す
        XCTAssertEqual(try stitcher.add(shot(long, 1100)), .full)
        XCTAssertEqual(stitcher.height, 1500)
        let stitched = try stitcher.image()
        XCTAssertEqual(stitched.height, 1500)
        XCTAssertTrue(try same(stitched, long))

        // プレビューは縦横比を保って縮め、拡大はしない
        let small = try stitcher.preview(fitting: CGSize(width: 200, height: 300))
        XCTAssertEqual(CGSize(width: small.width, height: small.height), CGSize(width: 80, height: 300))
        XCTAssertEqual(try stitcher.preview(fitting: CGSize(width: 900, height: 9000)).width, 400)

        // 固定ヘッダーは最初の一回だけ残る
        let header = CGRect(x: 0, y: 540, width: 400, height: 60)
        var headed = Stitcher(ignoring: 40)
        for offset in [0, 130, 400] {
            XCTAssertEqual(try headed.add(shot(long, offset, cover: header)), .added)
        }
        XCTAssertEqual(headed.height, 1000)
        XCTAssertEqual(try pixels(headed.image())(200, 59), [0, 0, 255, 255])
        XCTAssertTrue(try same(headed.image(), long, from: 60))

        // 背の高い固定ヘッダーも、大きく動いた後の本文に重ならない
        var tall = Stitcher(ignoring: 40)
        for offset in [0, 360] {
            let bar = CGRect(x: 0, y: 480, width: 400, height: 120)
            XCTAssertEqual(try tall.add(shot(long, offset, cover: bar)), .added)
        }
        XCTAssertTrue(try same(tall.image(), long, from: 120))

        // 開始位置より1画面以上戻っても、下がれば再開する
        var above = Stitcher(ignoring: 40)
        for offset in [900, 500, 100, 500, 900] { _ = try above.add(shot(long, offset)) }
        XCTAssertEqual(above.height, 600)
        XCTAssertEqual(try above.add(shot(long, 1000)), .added)
        XCTAssertEqual(above.height, 700)

        // 固定のサイドバー、ヘッダー、下の入力欄があってもつながり、本文に入力欄が残らない
        func framed(_ offset: Int) throws -> CGImage {
            let view = try XCTUnwrap(
                CGContext(
                    data: nil, width: 400, height: 600, bitsPerComponent: 8, bytesPerRow: 0,
                    space: XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB)),
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            view.draw(try shot(long, offset, cover: header), in: CGRect(x: 0, y: 0, width: 400, height: 600))
            view.setFillColor(CGColor(srgbRed: 0, green: 0.4, blue: 0, alpha: 1))
            view.fill(CGRect(x: 90, y: 20, width: 260, height: 50))
            for row in 0..<20 {
                view.fill(CGRect(x: 0, y: row * 30, width: 20 + row * 13 % 50, height: 15))
            }
            return try XCTUnwrap(view.makeImage())
        }
        var fixed = Stitcher(ignoring: 40)
        for (offset, height) in [(0, 600), (30, 630), (160, 760), (420, 1020), (640, 1240)] {
            XCTAssertEqual(try fixed.add(framed(offset)), .added, "\(offset)")
            XCTAssertEqual(fixed.height, height)
        }
        XCTAssertEqual(try fixed.add(framed(500)), .unchanged)
        let (joined, source) = (try pixels(fixed.image()), try pixels(long))
        // 最後の入力欄より上の本文は、元のページと同じ
        XCTAssertTrue((60..<1165).allSatisfy { y in (90..<350).allSatisfy { joined($0, y) == source($0, y) } })

        // 点滅するカーソルのような小さな変化では、位置を失わない
        var still = Stitcher(ignoring: 40)
        XCTAssertEqual(try still.add(shot(long, 0)), .added)
        XCTAssertEqual(
            try still.add(shot(long, 0, cover: CGRect(x: 100, y: 300, width: 40, height: 16))), .unchanged)

        // スクロール中だけ右端に出るスクロールバーは、つなぎ方に影響しない
        var barred = Stitcher(ignoring: 40)
        XCTAssertEqual(try barred.add(shot(long, 0)), .added)
        XCTAssertEqual(
            try barred.add(shot(long, 130, cover: CGRect(x: 360, y: 200, width: 40, height: 200))), .added)
        XCTAssertEqual(barred.height, 730)
        XCTAssertTrue(try same(barred.image(), long))

        // 後から読み込まれた画像で止まっても、少し戻れば再開し、読み込み後の内容が残る
        let loading = try page(blank: 680..<800)
        var late = Stitcher(ignoring: 40)
        XCTAssertEqual(try late.add(shot(loading, 200)), .added)
        XCTAssertEqual(try late.add(shot(long, 200)), .lost)
        XCTAssertEqual(try late.add(shot(long, 60)), .unchanged)
        XCTAssertEqual(try late.add(shot(long, 260)), .added)
        XCTAssertEqual(late.height, 660)
        let below = try XCTUnwrap(long.cropping(to: CGRect(x: 0, y: 200, width: 400, height: 660)))
        XCTAssertTrue(try same(late.image(), below))

        // 終端を超えて弾んだ分の空白は、戻ったときに消える
        let ended = try page(blank: 1000..<3000)
        var bounced = Stitcher(ignoring: 40)
        for offset in [300, 400, 500] { XCTAssertEqual(try bounced.add(shot(ended, offset)), .added) }
        XCTAssertEqual(try bounced.add(shot(ended, 400)), .unchanged)
        XCTAssertEqual(bounced.height, 700)

        // どこでも重なる内容は、推測でつながない
        let repeated = try page(same: true)
        var unsure = Stitcher(ignoring: 40)
        XCTAssertEqual(try unsure.add(shot(repeated, 0)), .added)
        XCTAssertEqual(try unsure.add(shot(repeated, 40)), .unchanged)
        XCTAssertEqual(try unsure.add(shot(repeated, 130)), .lost)
        XCTAssertEqual(unsure.height, 600)
    }
}
