import AppKit
import XCTest
@testable import Aperture

final class LiveReplyTests: XCTestCase {
    @MainActor
    func testReasoningViewportKeepsSelectionAndHeightWhenStreamingTextAppends() {
        let viewport = ReasoningScrollView()
        let font = NSFont.systemFont(ofSize: 13)
        let color = NSColor.secondaryLabelColor
        let beginning = "思考过程 👩🏽‍💻"
        viewport.update(beginning, streamID: "live", font: font, color: color)
        let initialHeight = viewport.fittingHeight(width: 330)
        XCTAssertGreaterThan(initialHeight, 0)
        XCTAssertLessThan(initialHeight, 260)

        let long = beginning + String(repeating: "\nA longer line with 中文 to scroll.", count: 250)
        viewport.update(long, streamID: "live", font: font, color: color)
        XCTAssertEqual(viewport.fittingHeight(width: 330), 260)
        let selection = NSRange(location: 0, length: 4)
        viewport.textView.setSelectedRange(selection)

        let finished = long + "\n末尾 e\u{301}"
        viewport.update(finished, streamID: nil, font: font, color: color)
        XCTAssertEqual(viewport.textView.string, finished)
        XCTAssertEqual(viewport.textView.selectedRange(), selection)
        XCTAssertEqual(viewport.fittingHeight(width: 330), 260)
    }

    @MainActor
    func testBurstPublishesInFullAndCompletionIncorporatesQueuedText() {
        let reply = LiveReply(model: "model")
        let burst = "👩🏽‍💻" + String(repeating: "中文 e\u{301} 🌿\r\n", count: 50)
        let tail = "最后一段"

        reply.append(event(.text, burst))
        XCTAssertEqual(reply.content, burst)
        XCTAssertTrue(reply.hasContent)
        reply.append(event(.text, tail))
        XCTAssertEqual(Array(reply.finish(status: .complete, error: nil).content.utf8), Array((burst + tail).utf8))
    }

    @MainActor
    func testInterruptedReplySavesBothBufferedChannelsAndUsage() {
        let reply = LiveReply(model: "model")
        let thought = String(repeating: "推理", count: 50)
        let response = String(repeating: "正文", count: 50)
        let usage = TokenUsage(inputTokens: 3, outputTokens: 5, totalTokens: 8)

        reply.append(event(.reasoning, thought))
        reply.setVisible(false)
        reply.append(event(.text, response))
        reply.append(.init(id: "reply", type: .usage, value: nil, models: nil, usage: usage))
        XCTAssertTrue(reply.hasReasoning)
        XCTAssertFalse(reply.hasContent)

        let saved = reply.finish(status: .stopped, error: nil)
        XCTAssertEqual(saved.content, response)
        XCTAssertEqual(saved.reasoning, thought)
        XCTAssertEqual(saved.status, .stopped)
        XCTAssertEqual(reply.usage, usage)
    }

    @MainActor
    func testReplyElapsedFreezesAtCompletion() async throws {
        let reply = LiveReply(model: "model", startedAt: ContinuousClock.now.advanced(by: .seconds(-3)))
        XCTAssertGreaterThanOrEqual(reply.elapsed, 3)
        let answer = reply.finish(status: .complete, error: nil)
        let elapsed = try XCTUnwrap(answer.replyElapsed)
        try await Task.sleep(for: .milliseconds(10))
        XCTAssertEqual(reply.elapsed, elapsed)
    }

    @MainActor
    func testBackgroundTextPublishesOnlyWhenVisible() async {
        let reply = LiveReply(model: "model")
        var snapshots = reply.textUpdates().makeAsyncIterator()
        reply.setVisible(false)
        reply.append(event(.text, "后台"))
        reply.append(event(.text, "回复"))
        reply.append(event(.reasoning, "推理"))
        XCTAssertFalse(reply.hasContent)
        XCTAssertFalse(reply.hasReasoning)

        reply.setVisible(true)
        let visibleText = await snapshots.next()
        XCTAssertEqual(visibleText, "后台回复")
        XCTAssertEqual(reply.reasoning, "推理")
        XCTAssertTrue(reply.hasContent)
    }

    func testMarkdownPreviewReusesSettledBlocksAcrossUnicodeAndRichText() {
        var source = "# Stream\n\n已经显示的 **段落** 👩🏽‍💻\n\n| A | B |\n"
        var prefix: MarkdownDocument.PreviewPrefix?
        for delta in ["| --- | --- |\n| 一 | 二 |\n\n草稿", " continues.", "\n\n```swift\n",
                      "let greeting = \"你好\"\n```\n\n", "See [the reference][ref].\n\n",
                      "$$\nx+y\n$$\n\n[ref]: https://example.com\n"] {
            source += delta
            let (preview, settled) = MarkdownDocument.preview(source, after: prefix)
            XCTAssertEqual(preview, MarkdownDocument.parse(source))
            prefix = settled
        }
        XCTAssertGreaterThan(prefix?.bytes ?? 0, 0)
    }

    func testMarkdownPreviewKeepsUnresolvedReferencesInTheGrowingDocument() {
        let source = "Visit [the reference][ref].\n\nOther text.\n\n# Heading\n\nGrowing"
        let (preview, prefix) = MarkdownDocument.preview(source, after: nil)
        XCTAssertNil(prefix)
        XCTAssertEqual(preview, MarkdownDocument.parse(source))

        let completed = source + "\n\n[ref]: https://example.com\n"
        XCTAssertEqual(MarkdownDocument.preview(completed, after: prefix).0, MarkdownDocument.parse(completed))
    }

    func testClosedInlineLinkSettlesBeforeLaterDefinitionsAndFootnotes() {
        var source = "看看[中文链接](https://example.com/guide).\n\n" +
            String(repeating: "独立段落 👩🏽‍💻。\n\n", count: 120)
        var (preview, prefix) = MarkdownDocument.preview(source, after: nil)
        XCTAssertEqual(preview, MarkdownDocument.parse(source))
        XCTAssertGreaterThan(prefix?.bytes ?? 0, source.utf8.count / 2)
        for fragment in ["[引用][ref] 与脚注[^1]。\n\n", "# 尾部\n\n", "[ref]: https://example.com/ref\n",
                         "[^1]: 脚注正文\n", "\n最后一段"] {
            source += fragment
            (preview, prefix) = MarkdownDocument.preview(source, after: prefix)
            XCTAssertEqual(preview, MarkdownDocument.parse(source))
        }
    }

    func testTablePreviewMatchesFullParseForPartialRowsAndMarkdownFollowingTable() {
        var source = "## 表格\n\n| 标题 | B | C | D |\n| :--- | ---: | :---: | --- |\n"
        var prefix = MarkdownDocument.preview(source, after: nil).1
        XCTAssertNotNil(prefix)
        for fragment in ["|", " 前 👩🏽‍💻 |", " 987 ", "| 城市 |", " 北京 |\n",
                         "| Shanghai | 3 | 上海 | 中文 |\n", "|  |  5 |  | 结束 |\n",
                         "| **粗体** | 7 | [引用][ref] | a\\|b |\n", "\n[ref]: https://example.com\n",
                         "\n新的段落 $x^2$\n"] {
            source += fragment
            let (preview, next) = MarkdownDocument.preview(source, after: prefix)
            XCTAssertEqual(preview, MarkdownDocument.parse(source), "After appending \(fragment.debugDescription)")
            prefix = next
        }
    }

    func testMarkdownPreviewMatchesLiteralTextAndMarkdownSyntax() {
        for source in ["中文：带  空格和表情👩🏽‍💻", "Hello, world!", "  Leading and trailing  ",
                       "\u{FEFF}BOM", "1.", "Visit www.example.com", "Mixed **bold** and $x^2$"] {
            XCTAssertEqual(MarkdownDocument.preview(source, after: nil).0, MarkdownDocument.parse(source), source)
        }
    }

    func testSavedMarkdownKeepsHeadingsListsAndTablesInOneSelection() throws {
        let markdown = """
        ## 标题

        1. **第一项**正文
        2. 第二项正文
           - 子项目正文
           - [x] 完成项目

        ---

        > 引用正文

        | 测试 | 结果 |
        | --- | ---: |
        | 样本 | 56 ms |

        ## 另一节

        正文
        """
        let document = MarkdownDocument.parse(markdown)
        let sections = MarkdownLayout(document).readingSections
        XCTAssertEqual(sections.count, 1)
        guard case .prose(let blocks) = try XCTUnwrap(sections.first) else {
            return XCTFail("Text blocks should share the same selection")
        }
        XCTAssertEqual(blocks, document.blocks)
    }

    func testMarkdownPreviewSettlesMultilineMathBeforeOpenCode() throws {
        var source = """
            \\[
            \\frac{你}{x}
            \\]

            ## Code

            ````swift

            """
        var prefix: MarkdownDocument.PreviewPrefix?
        for delta in ["let word = \"你好\"\n", "  ```\n", "👩🏽‍💻\t👋\n", "  ````", " not a close\n",
                      "more\r\n", "`````\n\n", "Then $x^2$.\n\n", "Done."] {
            source += delta
            let (preview, settled) = MarkdownDocument.preview(source, after: prefix)
            XCTAssertEqual(preview, MarkdownDocument.parse(source), "After appending \(delta.debugDescription)")
            prefix = settled
            XCTAssertGreaterThan(try XCTUnwrap(prefix).bytes, 0)
        }
    }

    func testMarkdownPreviewPreservesDefinitionsAndUnclosedDisplayMathAcrossAppends() {
        for fragments in [
            ["Intro\n\n", "Visit [the docs][id].\n\n", "## More\n\n", "[id]: https://example.com\n"],
            ["Intro\n\n", "$$x+y\n\n", "# Markdown until the formula closes\n\n", "z$$\n\n", "Finished"],
            ["# Intro\n\n", "~~~\n", "text\n", "~~~", " still code\n", "~~~\t\n", "Done"],
            ["```swift\n", "let cash = \"$x$\"\n", "```~\n", "$keep$\n", "```\t\n\n", "Then $x^2$"]
        ] {
            var source = ""
            var prefix: MarkdownDocument.PreviewPrefix?
            for fragment in fragments {
                source += fragment
                let (preview, updated) = MarkdownDocument.preview(source, after: prefix)
                XCTAssertEqual(preview, MarkdownDocument.parse(source), source)
                prefix = updated
            }
        }
    }

    private func event(_ type: AIWorker.Event.Kind, _ value: String) -> AIWorker.Event {
        .init(id: "reply", type: type, value: value, models: nil, usage: nil)
    }
}
